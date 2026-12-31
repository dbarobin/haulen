import Foundation

public struct ProxyServer: Codable, Hashable, Sendable {
    public var isEnabled = false
    public var host = ""
    public var port = 0
    public var user = ""
    public init(isEnabled: Bool = false, host: String = "", port: Int = 0, user: String = "") {
        self.isEnabled = isEnabled
        self.host = host
        self.port = port
        self.user = user
    }
    public var isUsable: Bool { isEnabled && !host.isEmpty && (1...65535).contains(port) }
}

public enum ProxyKind: String, Codable, CaseIterable, Sendable {
    case http, https, socks
    /// The Keychain account that holds its password.
    public var secretAccount: String { "proxy.\(rawValue)" }
}

public struct ProxySettings: Codable, Hashable, Sendable {
    public var followsSystem = false
    public var http = ProxyServer(port: 8080)
    public var https = ProxyServer(port: 8080)
    public var socks = ProxyServer(port: 1080)
    public var exceptions = "localhost, 127.0.0.1"

    public init() {}

    public subscript(kind: ProxyKind) -> ProxyServer {
        get { switch kind { case .http: http; case .https: https; case .socks: socks } }
        set { switch kind { case .http: http = newValue; case .https: https = newValue; case .socks: socks = newValue } }
    }
}

/// The hosts that are reached directly.
public struct ProxyBypass: Sendable, Equatable {
    public let entries: [String]

    public init(_ text: String) {
        var seen = Set<String>()
        entries = text.split { ",;".contains($0) || $0.isWhitespace }
            .map { $0.lowercased() }
            .map { $0.hasPrefix("*.") ? String($0.dropFirst(1)) : $0 }
            .filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    /// `example.com` covers its subdomains too; `.example.com` covers only those.
    public func contains(_ host: String) -> Bool {
        let host = host.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        return entries.contains { entry in
            if entry == "*" { return true }
            if entry.contains("/") { return Self.address(host, isIn: entry) }
            return entry.hasPrefix(".") ? host.hasSuffix(entry) : host == entry || (host.hasSuffix("." + entry) && Self.ipv4(host) == nil)
        }
    }

    /// aria2 compares a name without a leading dot exactly, so both forms are listed.
    /// It has no wildcard for everything; the caller leaves the proxy out instead.
    public var aria2Value: String {
        entries.filter { $0 != "*" }.flatMap { entry in
            entry.hasPrefix(".") || entry.contains("/") || Self.ipv4(entry) != nil || !entry.contains(".") ? [entry] : [entry, "." + entry]
        }.joined(separator: ",")
    }

    /// The form of the NO_PROXY variable, which already includes subdomains.
    public var environmentValue: String { entries.joined(separator: ",") }

    static func ipv4(_ text: String) -> UInt32? {
        let parts = text.split(separator: ".", omittingEmptySubsequences: false).map { UInt8($0) }
        guard parts.count == 4, !parts.contains(nil) else { return nil }
        return parts.reduce(0) { $0 << 8 | UInt32($1!) }
    }

    private static func address(_ host: String, isIn network: String) -> Bool {
        let parts = network.split(separator: "/")
        guard parts.count == 2, let base = ipv4(String(parts[0])), let length = Int(parts[1]), (0...32).contains(length), let ip = ipv4(host) else { return false }
        let mask: UInt32 = length == 0 ? 0 : ~0 << (32 - UInt32(length))
        return base & mask == ip & mask
    }
}
