import CFNetwork
import Foundation
import HaulenCore
import Network

public struct ProxyEndpoint: Sendable, Equatable {
    public let host: String
    public let port: Int
    public var user = ""
    public var password = ""

    func url(scheme: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
        func escape(_ text: String) -> String { text.addingPercentEncoding(withAllowedCharacters: allowed) ?? "" }
        let login = user.isEmpty ? "" : escape(user) + (password.isEmpty ? "" : ":" + escape(password)) + "@"
        return "\(scheme)://\(login)\(host.contains(":") ? "[\(host)]" : host):\(port)"
    }
}

/// The proxies in effect, from Haulen's settings or the system's.
public struct ResolvedProxy: Sendable, Equatable {
    public var http: ProxyEndpoint?
    public var https: ProxyEndpoint?
    public var socks: ProxyEndpoint?
    public var bypass = ProxyBypass("")

    public init(http: ProxyEndpoint? = nil, https: ProxyEndpoint? = nil, socks: ProxyEndpoint? = nil, bypass: ProxyBypass = ProxyBypass("")) {
        self.http = http
        self.https = https
        self.socks = socks
        self.bypass = bypass
    }

    public var isDirect: Bool { (http == nil && https == nil && socks == nil) || bypass.entries.contains("*") }

    public static func resolve(_ settings: ProxySettings, secrets: any SecretStoring) -> ResolvedProxy {
        if settings.followsSystem {
            guard let values = CFNetworkCopySystemProxySettings()?.takeRetainedValue() as? [String: Any] else { return ResolvedProxy() }
            return system(values, extra: settings.exceptions)
        }
        func endpoint(_ kind: ProxyKind) -> ProxyEndpoint? {
            let server = settings[kind]
            guard server.isUsable else { return nil }
            return ProxyEndpoint(host: server.host.trimmingCharacters(in: .whitespaces), port: server.port, user: server.user,
                                 password: server.user.isEmpty ? "" : secrets.secret(for: kind.secretAccount) ?? "")
        }
        return ResolvedProxy(http: endpoint(.http), https: endpoint(.https), socks: endpoint(.socks), bypass: ProxyBypass(settings.exceptions))
    }

    static func system(_ values: [String: Any], extra: String) -> ResolvedProxy {
        func endpoint(_ name: String) -> ProxyEndpoint? {
            guard (values[name + "Enable"] as? Int) == 1, let host = values[name + "Proxy"] as? String, let port = values[name + "Port"] as? Int else { return nil }
            return ProxyEndpoint(host: host, port: port)
        }
        let exceptions = (values["ExceptionsList"] as? [String] ?? []).joined(separator: ",")
        return ResolvedProxy(http: endpoint("HTTP"), https: endpoint("HTTPS"), socks: endpoint("SOCKS"), bypass: ProxyBypass(exceptions + "," + extra))
    }

    /// The variables that yt-dlp reads. Unlike arguments, they are not visible to other users.
    public var environment: [String: String] {
        guard !isDirect else { return [:] }
        let socksURL = socks?.url(scheme: "socks5h")
        var result: [String: String] = [:]
        result["http_proxy"] = http?.url(scheme: "http") ?? socksURL
        result["https_proxy"] = https?.url(scheme: "http") ?? socksURL
        if !bypass.entries.isEmpty { result["no_proxy"] = bypass.environmentValue }
        return result
    }

    /// aria2 has no SOCKS support, so `bridge` stands in for a SOCKS proxy. Empty values clear old ones.
    public func aria2Options(bridge: ProxyEndpoint?) -> [String: String] {
        var result: [String: String] = [:]
        for name in ["http", "https", "all"] { for suffix in ["", "-user", "-passwd"] { result["\(name)-proxy\(suffix)"] = "" } }
        result["no-proxy"] = ""
        result["proxy-method"] = "get"
        guard !isDirect else { return result }
        func set(_ name: String, _ endpoint: ProxyEndpoint?) {
            guard let endpoint else { return }
            result["\(name)-proxy"] = ProxyEndpoint(host: endpoint.host, port: endpoint.port).url(scheme: "http")
            result["\(name)-proxy-user"] = endpoint.user
            result["\(name)-proxy-passwd"] = endpoint.password
        }
        set("http", http)
        set("https", https)
        if socks != nil, http == nil || https == nil {
            set("all", bridge)
            result["proxy-method"] = "tunnel"
        }
        result["no-proxy"] = bypass.aria2Value
        return result
    }

    /// For Haulen's own requests: searches, link checks and engine downloads.
    public func sessionConfiguration() -> URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.connectionProxyDictionary = [:]
        guard !isDirect else { return configuration }
        func proxy(_ endpoint: ProxyEndpoint, socks: Bool) -> ProxyConfiguration? {
            guard let port = NWEndpoint.Port(rawValue: UInt16(clamping: endpoint.port)) else { return nil }
            let address = NWEndpoint.hostPort(host: .init(endpoint.host), port: port)
            var result = socks ? ProxyConfiguration(socksv5Proxy: address) : ProxyConfiguration(httpCONNECTProxy: address)
            if !endpoint.user.isEmpty { result.applyCredential(username: endpoint.user, password: endpoint.password) }
            result.excludedDomains = bypass.entries.map { $0.hasPrefix(".") ? String($0.dropFirst()) : $0 }
            result.allowFailover = false
            return result
        }
        if let endpoint = https ?? http, let value = proxy(endpoint, socks: false) { configuration.proxyConfigurations = [value] }
        else if let socks, let value = proxy(socks, socks: true) { configuration.proxyConfigurations = [value] }
        return configuration
    }
}

/// An HTTP CONNECT proxy on this Mac that passes connections on to a SOCKS5 proxy, for aria2.
/// It asks for a random password, so other programs cannot use it.
public actor SocksBridge {
    private var listener: NWListener?
    private var current: (upstream: ProxyEndpoint, local: ProxyEndpoint)?
    private let queue = DispatchQueue(label: "haulen.socks")

    public init() {}

    public func endpoint(for upstream: ProxyEndpoint) async throws -> ProxyEndpoint {
        if let current, current.upstream == upstream, listener != nil { return current.local }
        stop()
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        let listener = try NWListener(using: parameters)
        let user = "haulen", password = RandomToken.make()
        let expected = "Basic " + Data("\(user):\(password)".utf8).base64EncodedString()
        let queue = queue
        listener.newConnectionHandler = { Self.serve($0, upstream: upstream, authorization: expected, queue: queue) }
        let port: UInt16 = try await withCheckedThrowingContinuation { continuation in
            let once = Once()
            listener.stateUpdateHandler = { [weak listener] state in
                switch state {
                case .ready: once.run { continuation.resume(returning: listener?.port?.rawValue ?? 0) }
                case .failed(let error): once.run { continuation.resume(throwing: error) }
                case .cancelled: once.run { continuation.resume(throwing: CancellationError()) }
                default: break
                }
            }
            listener.start(queue: queue)
        }
        self.listener = listener
        let local = ProxyEndpoint(host: "127.0.0.1", port: Int(port), user: user, password: password)
        current = (upstream, local)
        return local
    }

    public func stop() {
        listener?.cancel()
        listener = nil
        current = nil
    }

    private static func serve(_ client: NWConnection, upstream: ProxyEndpoint, authorization: String, queue: DispatchQueue) {
        client.start(queue: queue)
        readHead(client, Data()) { head, rest in
            @Sendable func refuse(_ status: String) {
                client.send(content: Data("HTTP/1.1 \(status)\r\nContent-Length: 0\r\n\r\n".utf8), completion: .contentProcessed { _ in client.cancel() })
            }
            guard let request = ConnectRequest(head) else { return refuse("400 Bad Request") }
            guard request.authorization == authorization else { return refuse("407 Proxy Authentication Required") }
            guard let proxyPort = NWEndpoint.Port(rawValue: UInt16(clamping: upstream.port)) else { return refuse("502 Bad Gateway") }

            var proxy = ProxyConfiguration(socksv5Proxy: .hostPort(host: .init(upstream.host), port: proxyPort))
            if !upstream.user.isEmpty { proxy.applyCredential(username: upstream.user, password: upstream.password) }
            proxy.allowFailover = false
            let context = NWParameters.PrivacyContext(description: "haulen")
            context.proxyConfigurations = [proxy]
            let parameters = NWParameters.tcp
            parameters.setPrivacyContext(context)
            let server = NWConnection(host: .init(request.host), port: .init(rawValue: request.port)!, using: parameters)
            let once = Once()
            server.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    once.run {
                        client.send(content: Data("HTTP/1.1 200 Connection established\r\n\r\n".utf8), completion: .idempotent)
                        if !rest.isEmpty { server.send(content: rest, completion: .idempotent) }
                        pump(from: client, to: server)
                        pump(from: server, to: client)
                    }
                case .failed, .waiting:
                    once.run { refuse("502 Bad Gateway"); server.cancel() }
                    if case .failed = state { client.cancel() }
                default: break
                }
            }
            server.start(queue: queue)
        }
    }

    private static func readHead(_ connection: NWConnection, _ data: Data, _ done: @escaping @Sendable (Data, Data) -> Void) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 8192) { chunk, _, finished, error in
            let data = data + (chunk ?? Data())
            if let end = data.range(of: Data("\r\n\r\n".utf8)) { return done(Data(data[..<end.lowerBound]), Data(data[end.upperBound...])) }
            guard !finished, error == nil, data.count < 32768 else { return connection.cancel() }
            readHead(connection, data, done)
        }
    }

    private static func pump(from source: NWConnection, to target: NWConnection) {
        source.receive(minimumIncompleteLength: 1, maximumLength: 1 << 17) { data, _, finished, error in
            if let data, !data.isEmpty {
                // Reading goes on once this has been sent, which passes the pressure back.
                target.send(content: data, completion: .contentProcessed { failure in
                    if failure != nil { source.cancel(); target.cancel() } else if !finished { pump(from: source, to: target) }
                })
            }
            if finished || error != nil { target.send(content: nil, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in if error != nil { source.cancel(); target.cancel() } }) }
        }
    }
}

struct ConnectRequest: Equatable {
    let host: String
    let port: UInt16
    let authorization: String?

    init?(_ head: Data) {
        let lines = String(decoding: head, as: UTF8.self).components(separatedBy: "\r\n")
        let parts = lines[0].split(separator: " ")
        guard parts.count == 3, parts[0] == "CONNECT", let colon = parts[1].lastIndex(of: ":"), let port = UInt16(parts[1][parts[1].index(after: colon)...]), port > 0 else { return nil }
        host = parts[1][..<colon].trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        guard !host.isEmpty else { return nil }
        self.port = port
        authorization = lines.dropFirst().first { $0.lowercased().hasPrefix("proxy-authorization:") }.map { $0.dropFirst(20).trimmingCharacters(in: .whitespaces) }
    }
}

final class Once: @unchecked Sendable {
    private let lock = NSLock()
    private var isDone = false
    func run(_ work: () -> Void) {
        let first = lock.withLock { () -> Bool in defer { isDone = true }; return !isDone }
        if first { work() }
    }
}

public enum RandomToken {
    /// 256 random bits as hexadecimal.
    public static func make() -> String {
        var generator = SystemRandomNumberGenerator()
        return (0..<32).map { _ in String(format: "%02x", UInt8.random(in: 0...255, using: &generator)) }.joined()
    }
    /// An aria2 download identifier.
    public static func gid() -> String { String(make().prefix(16)) }
}
