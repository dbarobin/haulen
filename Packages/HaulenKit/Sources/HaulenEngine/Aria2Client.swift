import Foundation
import HaulenCore

public enum RPCValue: Encodable, Sendable, Equatable, ExpressibleByStringLiteral, ExpressibleByIntegerLiteral {
    case string(String), integer(Int), array([RPCValue]), object([String: RPCValue])
    public init(stringLiteral value: String) { self = .string(value) }
    public init(integerLiteral value: Int) { self = .integer(value) }
    public static func options(_ values: [String: String]) -> RPCValue { .object(values.mapValues(RPCValue.string)) }
    public static func strings(_ values: [String]) -> RPCValue { .array(values.map(RPCValue.string)) }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .string(let value): try container.encode(value)
        case .integer(let value): try container.encode(value)
        case .array(let value): try container.encode(value)
        case .object(let value): try container.encode(value)
        }
    }
}

/// aria2 sends every number as a string.
public struct Aria2Status: Decodable, Sendable {
    public struct File: Decodable, Sendable { public let index, path, length, completedLength, selected: String }
    public struct Torrent: Decodable, Sendable {
        public struct Info: Decodable, Sendable { public let name: String? }
        public let info: Info?
    }
    public let gid: String
    public let status: String
    public let totalLength, completedLength, uploadLength, downloadSpeed, uploadSpeed, connections: String?
    public let numSeeders, seeder, infoHash, errorCode, errorMessage, dir, bitfield, numPieces, verifyIntegrityPending: String?
    public let followedBy: [String]?
    public let following: String?
    public let files: [File]?
    public let bittorrent: Torrent?

    static let keys = ["gid", "status", "totalLength", "completedLength", "uploadLength", "downloadSpeed", "uploadSpeed", "connections",
                       "numSeeders", "seeder", "infoHash", "errorCode", "errorMessage", "dir", "followedBy", "following", "files", "bittorrent"]

    public var torrentFiles: [TorrentFile] {
        (files ?? []).compactMap { file in
            guard let index = Int(file.index) else { return nil }
            let prefix = (dir ?? "") + "/"
            return TorrentFile(index: index, path: file.path.hasPrefix(prefix) ? String(file.path.dropFirst(prefix.count)) : file.path,
                               length: Int64(file.length) ?? 0, completed: Int64(file.completedLength) ?? 0, selected: file.selected == "true")
        }
    }
}

public struct Aria2Peer: Decodable, Sendable, Identifiable, Equatable {
    public let peerId, ip, port, downloadSpeed, uploadSpeed, seeder: String
    public var id: String { ip + ":" + port }
}

public struct Aria2Pieces: Sendable, Equatable {
    /// The completed fraction of each of a number of equal parts.
    public let parts: [Double]

    public init?(bitfield: String, pieces: Int, count: Int = 96) {
        guard pieces > 0, count > 0 else { return nil }
        let bits = bitfield.flatMap { character -> [Bool] in
            let value = character.hexDigitValue ?? 0
            return [value & 8 != 0, value & 4 != 0, value & 2 != 0, value & 1 != 0]
        }
        guard bits.count >= pieces else { return nil }
        let count = min(count, pieces)
        parts = (0..<count).map { part in
            let range = (part * pieces / count)..<max(part * pieces / count + 1, (part + 1) * pieces / count)
            return Double(range.filter { bits[$0] }.count) / Double(range.count)
        }
    }
}

public struct Aria2Error: Error, Decodable, Sendable, Equatable {
    public let code: Int
    public let message: String
}

/// JSON-RPC over HTTP to the aria2c that Haulen started.
public struct Aria2Client: Sendable {
    private let url: URL
    private let secret: String
    private let session: URLSession

    public init(port: Int, secret: String) {
        url = URL(string: "http://127.0.0.1:\(port)/jsonrpc")!
        self.secret = secret
        let configuration = URLSessionConfiguration.ephemeral
        // The system's proxy must not get to see this.
        configuration.connectionProxyDictionary = [:]
        configuration.timeoutIntervalForRequest = 15
        session = URLSession(configuration: configuration)
    }

    private struct Request: Encodable { let jsonrpc = "2.0", id = "haulen", method: String, params: [RPCValue] }
    private struct Response<Value: Decodable>: Decodable { let result: Value?, error: Aria2Error? }

    public func call<Value: Decodable & Sendable>(_ method: String, _ parameters: [RPCValue] = [], as type: Value.Type = String.self) async throws -> Value {
        try await send("aria2." + method, [.string("token:" + secret)] + parameters)
    }

    private func send<Value: Decodable & Sendable>(_ method: String, _ parameters: [RPCValue]) async throws -> Value {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(Request(method: method, params: parameters))
        let (data, _) = try await session.data(for: request)
        let response = try JSONDecoder().decode(Response<Value>.self, from: data)
        if let error = response.error { throw error }
        guard let result = response.result else { throw Aria2Error(code: 0, message: "empty response") }
        return result
    }

    public func addURI(_ uri: String, _ options: [String: String]) async throws -> String { try await call("addUri", [.strings([uri]), .options(options)]) }
    public func addTorrent(_ data: Data, _ options: [String: String]) async throws -> String {
        try await call("addTorrent", [.string(data.base64EncodedString()), .array([]), .options(options)])
    }

    /// Nil when aria2 does not know the download.
    public func status(_ gid: String) async throws -> Aria2Status? {
        do { return try await call("tellStatus", [.string(gid), .strings(Aria2Status.keys)], as: Aria2Status.self) }
        catch let error as Aria2Error where error.message.contains("not found") { return nil }
    }

    public func pieces(_ gid: String) async throws -> Aria2Pieces? {
        let status = try await call("tellStatus", [.string(gid), .strings(["gid", "status", "bitfield", "numPieces"])], as: Aria2Status.self)
        guard let bitfield = status.bitfield, let pieces = status.numPieces.flatMap({ Int($0) }) else { return nil }
        return Aria2Pieces(bitfield: bitfield, pieces: pieces)
    }

    public func peers(_ gid: String) async throws -> [Aria2Peer] { try await call("getPeers", [.string(gid)], as: [Aria2Peer].self) }

    public func all() async throws -> [Aria2Status] {
        let keys = RPCValue.strings(Aria2Status.keys)
        async let active = call("tellActive", [keys], as: [Aria2Status].self)
        async let waiting = call("tellWaiting", [0, 1000, keys], as: [Aria2Status].self)
        async let stopped = call("tellStopped", [0, 1000, keys], as: [Aria2Status].self)
        return try await active + waiting + stopped
    }

    public func pause(_ gid: String) async throws { _ = try await call("forcePause", [.string(gid)]) }
    public func resume(_ gid: String) async throws { _ = try await call("unpause", [.string(gid)]) }

    /// Stops a download if it runs, and makes aria2 forget it. Files stay.
    public func forget(_ gid: String) async {
        _ = try? await call("forceRemove", [.string(gid)])
        // The result can only be removed once the download has stopped.
        for _ in 0..<20 {
            if (try? await call("removeDownloadResult", [.string(gid)])) != nil { return }
            guard let status = try? await status(gid), status.status != "error" else { return }
            try? await Task.sleep(for: .milliseconds(100))
        }
    }

    public func setGlobal(_ options: [String: String]) async throws { _ = try await call("changeGlobalOption", [.options(options)]) }
    public func set(_ options: [String: String], for gid: String) async throws { _ = try await call("changeOption", [.string(gid), .options(options)]) }
}
