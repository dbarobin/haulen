import Darwin
import Foundation
import HaulenCore
import SystemConfiguration

public enum PortMapping: Sendable, Equatable {
    public enum Method: String, Sendable { case natPMP = "NAT-PMP", upnp = "UPnP" }
    case off
    case working
    case mapped(Method, externalAddress: String?)
    /// No router answered.
    case unsupported
    /// The router answered and said no.
    case refused(Method, String)
}

/// Opens the torrent port on the router. aria2 cannot do this, so Haulen talks to the router itself.
public actor PortMapper {
    public static let lifetime: UInt32 = 3600
    private var active: (method: PortMapping.Method, port: UInt16, control: UPnP.Control?)?

    public init() {}

    public func map(port: Int, natPMP: Bool, upnp: Bool) async -> PortMapping {
        guard let port = UInt16(exactly: port), natPMP || upnp else { await unmap(); return .off }
        if let active, active.port != port { await unmap() }
        var refusal: PortMapping?
        if natPMP, let gateway = Network.gateway() {
            switch await offMain({ NATPMP.map(gateway: gateway, port: port, lifetime: Self.lifetime) }) {
            case .success(let address):
                active = (.natPMP, port, nil)
                return .mapped(.natPMP, externalAddress: address)
            case .failure(.refused(let code)): refusal = .refused(.natPMP, "\(code)")
            case .failure(.noAnswer): break
            }
        }
        if upnp, let control = await UPnP.discover() {
            do {
                for name in ["TCP", "UDP"] { try await control.add(port: port, name: name, lifetime: Self.lifetime) }
                active = (.upnp, port, control)
                return .mapped(.upnp, externalAddress: await control.externalAddress())
            } catch let error as UPnP.Refusal { refusal = .refused(.upnp, error.code) } catch { refusal = refusal ?? .unsupported }
        }
        return refusal ?? .unsupported
    }

    public func unmap() async {
        guard let active else { return }
        self.active = nil
        switch active.method {
        case .natPMP: if let gateway = Network.gateway() { _ = await offMain { NATPMP.map(gateway: gateway, port: active.port, lifetime: 0) } }
        case .upnp: for name in ["TCP", "UDP"] { try? await active.control?.remove(port: active.port, name: name) }
        }
    }
}

enum Network {
    static func gateway() -> String? { value("Router") }

    private static func value(_ key: String) -> String? {
        guard let store = SCDynamicStoreCreate(nil, "Haulen" as CFString, nil, nil),
              let global = SCDynamicStoreCopyValue(store, "State:/Network/Global/IPv4" as CFString) as? [String: Any] else { return nil }
        return global[key] as? String
    }

    /// This Mac's address on the network of the router.
    static func localAddress() -> String? {
        guard let store = SCDynamicStoreCreate(nil, "Haulen" as CFString, nil, nil),
              let global = SCDynamicStoreCopyValue(store, "State:/Network/Global/IPv4" as CFString) as? [String: Any], let service = global["PrimaryService"] as? String,
              let ipv4 = SCDynamicStoreCopyValue(store, "State:/Network/Service/\(service)/IPv4" as CFString) as? [String: Any] else { return nil }
        return (ipv4["Addresses"] as? [String])?.first
    }

    static func isPrivate(_ address: String) -> Bool { ProxyBypass("10.0.0.0/8,172.16.0.0/12,192.168.0.0/16,100.64.0.0/10,169.254.0.0/16,127.0.0.0/8").contains(address) }

    /// Sends a datagram and collects the answers of the first `seconds`.
    static func exchange(_ data: Data, to host: String, port: UInt16, seconds: Double, until isEnough: (Data, String) -> Bool) {
        let descriptor = socket(AF_INET, SOCK_DGRAM, 0)
        guard descriptor >= 0 else { return }
        defer { close(descriptor) }
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        guard inet_pton(AF_INET, host, &address.sin_addr) == 1 else { return }
        var timeout = timeval(tv_sec: 0, tv_usec: 250_000)
        setsockopt(descriptor, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        let size = socklen_t(MemoryLayout<sockaddr_in>.size)
        func send() {
            _ = data.withUnsafeBytes { bytes in
                withUnsafePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { sendto(descriptor, bytes.baseAddress, bytes.count, 0, $0, size) } }
            }
        }
        let end = Date().addingTimeInterval(seconds)
        var nextSend = Date()
        while Date() < end {
            if Date() >= nextSend { send(); nextSend = Date().addingTimeInterval(0.7) }
            var buffer = [UInt8](repeating: 0, count: 4096), from = sockaddr_in(), length = size
            let count = withUnsafeMutablePointer(to: &from) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { recvfrom(descriptor, &buffer, buffer.count, 0, $0, &length) } }
            guard count > 0 else { continue }
            var text = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
            inet_ntop(AF_INET, &from.sin_addr, &text, socklen_t(INET_ADDRSTRLEN))
            if isEnough(Data(buffer[0..<count]), String(decoding: text.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)) { return }
        }
    }
}

/// RFC 6886.
enum NATPMP {
    enum Failure: Error, Equatable { case noAnswer, refused(UInt16) }

    static func request(port: UInt16, isTCP: Bool, lifetime: UInt32) -> Data {
        var data = Data([0, isTCP ? 2 : 1, 0, 0])
        for value in [port, lifetime == 0 ? 0 : port] { data.append(contentsOf: [UInt8(value >> 8), UInt8(value & 0xFF)]) }
        data.append(contentsOf: (0..<4).map { UInt8(truncatingIfNeeded: lifetime >> (24 - 8 * UInt32($0))) })
        return data
    }

    /// The result code of an answer, or nil if it is not one to this kind of request.
    static func resultCode(_ data: Data, operation: UInt8) -> UInt16? {
        let bytes = [UInt8](data)
        guard bytes.count >= 8, bytes[0] == 0, bytes[1] == 128 + operation else { return nil }
        return UInt16(bytes[2]) << 8 | UInt16(bytes[3])
    }

    static func map(gateway: String, port: UInt16, lifetime: UInt32) -> Result<String?, Failure> {
        for isTCP in [true, false] {
            var code: UInt16?
            Network.exchange(request(port: port, isTCP: isTCP, lifetime: lifetime), to: gateway, port: 5351, seconds: 2) { data, sender in
                guard sender == gateway, let result = resultCode(data, operation: isTCP ? 2 : 1) else { return false }
                // The router may only offer another port, which peers would not find.
                if result == 0, lifetime > 0, data.count >= 16, UInt16(data[10]) << 8 | UInt16(data[11]) != port { code = 2 } else { code = result }
                return true
            }
            guard let code else { return .failure(.noAnswer) }
            guard code == 0 else { return .failure(.refused(code)) }
        }
        var address: String?
        Network.exchange(Data([0, 0]), to: gateway, port: 5351, seconds: 1) { data, sender in
            guard sender == gateway, resultCode(data, operation: 0) == 0, data.count >= 12 else { return false }
            address = data[8..<12].map(String.init).joined(separator: ".")
            return true
        }
        return .success(address)
    }
}

enum UPnP {
    struct Refusal: Error { let code: String }

    struct Control: Sendable {
        let url: URL
        let service: String
        let localAddress: String

        private static let session: URLSession = {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.connectionProxyDictionary = [:]
            configuration.timeoutIntervalForRequest = 5
            return URLSession(configuration: configuration)
        }()

        static func load(_ url: URL) async -> Data? { try? await session.data(from: url).0 }

        private func call(_ action: String, _ arguments: [(String, String)]) async throws -> String {
            var request = URLRequest(url: url)
            request.httpMethod = "POST"
            request.setValue("text/xml; charset=\"utf-8\"", forHTTPHeaderField: "Content-Type")
            request.setValue("\"\(service)#\(action)\"", forHTTPHeaderField: "SOAPAction")
            let body = arguments.map { "<\($0.0)>\($0.1)</\($0.0)>" }.joined()
            request.httpBody = Data("""
            <?xml version="1.0"?><s:Envelope xmlns:s="http://schemas.xmlsoap.org/soap/envelope/" s:encodingStyle="http://schemas.xmlsoap.org/soap/encoding/"><s:Body><u:\(action) xmlns:u="\(service)">\(body)</u:\(action)></s:Body></s:Envelope>
            """.utf8)
            let (data, response) = try await Self.session.data(for: request)
            let text = String(decoding: data, as: UTF8.self)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw Refusal(code: value("errorCode", in: text) ?? "HTTP \((response as? HTTPURLResponse)?.statusCode ?? 0)") }
            return text
        }

        func add(port: UInt16, name: String, lifetime: UInt32) async throws {
            func arguments(_ duration: UInt32) -> [(String, String)] {
                [("NewRemoteHost", ""), ("NewExternalPort", "\(port)"), ("NewProtocol", name), ("NewInternalPort", "\(port)"), ("NewInternalClient", localAddress),
                 ("NewEnabled", "1"), ("NewPortMappingDescription", "Haulen"), ("NewLeaseDuration", "\(duration)")]
            }
            do { _ = try await call("AddPortMapping", arguments(lifetime)) }
            // 725: some routers only know mappings without an end.
            catch let error as Refusal where error.code == "725" { _ = try await call("AddPortMapping", arguments(0)) }
        }

        func remove(port: UInt16, name: String) async throws {
            _ = try await call("DeletePortMapping", [("NewRemoteHost", ""), ("NewExternalPort", "\(port)"), ("NewProtocol", name)])
        }

        func externalAddress() async -> String? {
            guard let text = try? await call("GetExternalIPAddress", []) else { return nil }
            return value("NewExternalIPAddress", in: text)
        }
    }

    static func value(_ tag: String, in text: String) -> String? {
        guard let start = text.range(of: "<\(tag)>"), let end = text.range(of: "</\(tag)>", range: start.upperBound..<text.endIndex) else { return nil }
        return String(text[start.upperBound..<end.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func discover() async -> Control? {
        guard let local = Network.localAddress() else { return nil }
        let locations = await offMain { () -> [URL] in
            var found: [URL] = []
            let message = "M-SEARCH * HTTP/1.1\r\nHOST: 239.255.255.250:1900\r\nMAN: \"ssdp:discover\"\r\nMX: 2\r\nST: urn:schemas-upnp-org:device:InternetGatewayDevice:1\r\n\r\n"
            Network.exchange(Data(message.utf8), to: "239.255.255.250", port: 1900, seconds: 2.5) { data, sender in
                // Any device can answer; it may only point to itself.
                if let url = location(String(decoding: data, as: UTF8.self)), url.host() == sender, Network.isPrivate(sender), !found.contains(url) { found.append(url) }
                return found.count >= 4
            }
            return found
        }
        for location in locations {
            guard let data = await Control.load(location), let (service, path) = service(in: String(decoding: data, as: UTF8.self)),
                  let url = URL(string: path, relativeTo: location)?.absoluteURL, url.host() == location.host() else { continue }
            return Control(url: url, service: service, localAddress: local)
        }
        return nil
    }

    static func location(_ answer: String) -> URL? {
        answer.split(whereSeparator: \.isNewline).first { $0.lowercased().hasPrefix("location:") }
            .flatMap { URL(string: $0.dropFirst(9).trimmingCharacters(in: .whitespaces)) }.flatMap { $0.scheme == "http" ? $0 : nil }
    }

    static func service(in description: String) -> (String, String)? {
        for part in description.components(separatedBy: "<service>").dropFirst() {
            guard let type = value("serviceType", in: part), type.contains(":WANIPConnection:") || type.contains(":WANPPPConnection:"),
                  let path = value("controlURL", in: part) else { continue }
            return (type, path)
        }
        return nil
    }
}

/// What can honestly be said about the port without asking a server on the internet.
public enum PortState: Sendable, Equatable {
    case checking
    /// No torrent is running, so aria2 has not opened it. It is available.
    case idle
    case usedByOther
    /// Open on this Mac. Whether the router lets connections in is not known.
    case local
    case mapped(PortMapping.Method)
    /// A connection to the public address came through.
    case open

    public static func check(port: Int, torrentsRunning: Bool, mapping: PortMapping) async -> PortState {
        guard torrentsRunning, !LocalPort.isFree(port) else { return LocalPort.isFree(port) ? .idle : .usedByOther }
        if case .mapped(let method, let address) = mapping {
            if let address, await connects(address, port) { return .open }
            return .mapped(method)
        }
        // A Mac with a public address of its own needs no router.
        if let local = Network.localAddress(), !Network.isPrivate(local) { return .open }
        return .local
    }

    private static func connects(_ host: String, _ port: Int) async -> Bool {
        await offMain {
            let descriptor = socket(AF_INET, SOCK_STREAM, 0)
            guard descriptor >= 0 else { return false }
            defer { close(descriptor) }
            var address = sockaddr_in()
            address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            address.sin_family = sa_family_t(AF_INET)
            address.sin_port = UInt16(clamping: port).bigEndian
            guard inet_pton(AF_INET, host, &address.sin_addr) == 1 else { return false }
            _ = fcntl(descriptor, F_SETFL, O_NONBLOCK)
            _ = withUnsafePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(descriptor, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
            var poller = pollfd(fd: descriptor, events: Int16(POLLOUT), revents: 0)
            guard poll(&poller, 1, 3000) == 1 else { return false }
            var error: Int32 = 0, length = socklen_t(MemoryLayout<Int32>.size)
            getsockopt(descriptor, SOL_SOCKET, SO_ERROR, &error, &length)
            return error == 0
        }
    }
}
