import CryptoKit
import Foundation
import HaulenCore
import Network

/// Talks to one torrent peer, only to learn whether it is there and what the torrent contains.
///
/// A VPN that works by name accepts every connection on behalf of the peer, so a connection says
/// nothing. Only an answer does.
enum PeerWire {
    enum Reply: Sendable { case silent, alive, metadata(Data) }

    static let maximumMetadata = 16 << 20
    private static let block = 16384

    /// - Parameter wantsMetadata: false only asks for a handshake.
    static func ask(_ peer: Data, infoHash: Data, peerID: Data, wantsMetadata: Bool, timeout: Double = 8) async -> Reply {
        guard peer.count == 6 || peer.count == 18, let port = NWEndpoint.Port(rawValue: UInt16(peer[peer.endIndex - 2]) << 8 | UInt16(peer[peer.endIndex - 1])) else { return .silent }
        let address = Data(peer.dropLast(2))
        guard let host: NWEndpoint.Host = address.count == 4 ? IPv4Address(address).map(NWEndpoint.Host.ipv4) : IPv6Address(address).map(NWEndpoint.Host.ipv6) else { return .silent }
        let parameters = NWParameters.tcp
        // As aria2 does, see the note on the proxy page.
        parameters.preferNoProxies = true
        let line = Line(NWConnection(host: host, port: port, using: parameters))
        guard !Task.isCancelled else { return .silent }
        let clock = Task { try? await Task.sleep(for: .seconds(timeout)); line.cancel() }
        defer { clock.cancel(); line.cancel() }

        return await withTaskCancellationHandler { await talk(line, infoHash, peerID, wantsMetadata) } onCancel: { line.cancel() }
    }

    private static func talk(_ line: Line, _ infoHash: Data, _ peerID: Data, _ wantsMetadata: Bool) async -> Reply {
        // The flag in the sixth reserved byte announces the extension protocol of BEP 10.
        line.send(Data([19]) + Data("BitTorrent protocol".utf8) + Data([0, 0, 0, 0, 0, 0x10, 0, 0]) + infoHash + peerID)
        guard let hello = await line.read(68), hello[0] == 19, hello[28..<48] == infoHash[...] else { return .silent }
        guard wantsMetadata, hello[25] & 0x10 != 0 else { return .alive }
        line.send(message(0, "d1:md11:ut_metadatai1eee"))

        var pieces: [Int: Data] = [:], size = 0
        while let head = await line.read(4) {
            let length = Int(head.reduce(UInt32(0)) { $0 << 8 | UInt32($1) })
            if length == 0 { continue }
            guard length < 4 << 20, let body = await line.read(length) else { break }
            guard body.count > 2, body[0] == 20 else { continue }
            var parser = Bencode(Data(body[2...]))
            guard case .dictionary(let fields)? = parser.value() else { continue }
            if body[1] == 0 {
                guard size == 0, case .dictionary(let names)? = fields["m"], case .integer(let code)? = names["ut_metadata"], let code = UInt8(exactly: code), code > 0,
                      case .integer(let total)? = fields["metadata_size"], total > 0, total <= maximumMetadata else { return .alive }
                size = Int(total)
                for piece in 0..<count(size) { line.send(message(code, "d8:msg_typei0e5:piecei\(piece)ee")) }
            } else if body[1] == 1, size > 0, case .integer(let type)? = fields["msg_type"], case .integer(let piece)? = fields["piece"] {
                // 2 is a refusal.
                guard type == 1 else { if type == 2 { return .alive } else { continue } }
                guard piece >= 0, piece < count(size) else { return .alive }
                pieces[Int(piece)] = parser.rest
                if pieces.count == count(size) {
                    let data = pieces.sorted { $0.key < $1.key }.reduce(into: Data()) { $0.append($1.value) }
                    return Data(Insecure.SHA1.hash(data: data)) == infoHash ? .metadata(data) : .alive
                }
            }
        }
        return .alive
    }

    private static func count(_ size: Int) -> Int { (size + block - 1) / block }

    private static func message(_ code: UInt8, _ text: String) -> Data {
        let length = UInt32(text.utf8.count + 2)
        return Data([UInt8(length >> 24), UInt8(length >> 16 & 0xFF), UInt8(length >> 8 & 0xFF), UInt8(length & 0xFF), 20, code]) + Data(text.utf8)
    }

    /// The .torrent file for metadata that came from a peer.
    static func torrent(info: Data, trackers: [String]) -> Data {
        func text(_ value: String) -> String { "\(value.utf8.count):\(value)" }
        var data = Data("d".utf8)
        if let first = trackers.first { data.append(Data(("8:announce" + text(first) + "13:announce-listl" + trackers.map { "l" + text($0) + "e" }.joined() + "e").utf8)) }
        return data + Data("4:info".utf8) + info + Data("e".utf8)
    }

    private final class Line: @unchecked Sendable {
        private static let queue = DispatchQueue(label: "haulen.peers", attributes: .concurrent)
        private let connection: NWConnection
        init(_ connection: NWConnection) {
            self.connection = connection
            // Without a route it would wait for one.
            connection.stateUpdateHandler = { [weak connection] state in if case .waiting = state { connection?.cancel() } }
            connection.start(queue: Self.queue)
        }
        func send(_ data: Data) { connection.send(content: data, completion: .idempotent) }
        func read(_ count: Int) async -> Data? {
            await withCheckedContinuation { continuation in
                connection.receive(minimumIncompleteLength: count, maximumLength: count) { data, _, _, _ in continuation.resume(returning: data.flatMap { $0.count == count ? Data($0) : nil }) }
            }
        }
        func cancel() { connection.cancel() }
    }
}
