import CryptoKit
import Foundation
import HaulenCore
import Network
import Testing
@testable import HaulenEngine

/// A peer on this Mac. Without metadata it accepts connections and never says a word, as a VPN does for absent peers.
private final class Peer: Sendable {
    let listener: NWListener
    let metadata: Data?
    let hash: Data

    init(_ metadata: Data?, hash: Data) async throws {
        self.metadata = metadata
        self.hash = hash
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters)
        listener.newConnectionHandler = { [metadata, hash] connection in
            connection.start(queue: .global())
            guard let metadata else { return }
            Task { await Self.serve(connection, metadata, hash) }
        }
        listener.start(queue: .global())
        while listener.port?.rawValue ?? 0 == 0 { try await Task.sleep(for: .milliseconds(10)) }
    }

    var address: Data { let port = listener.port!.rawValue; return Data([127, 0, 0, 1, UInt8(port >> 8), UInt8(port & 0xFF)]) }

    private static func read(_ connection: NWConnection, _ count: Int) async -> Data? {
        await withCheckedContinuation { done in connection.receive(minimumIncompleteLength: count, maximumLength: count) { data, _, _, _ in done.resume(returning: data) } }
    }

    private static func serve(_ connection: NWConnection, _ metadata: Data, _ hash: Data) async {
        func send(_ code: UInt8, _ body: Data) {
            let length = UInt32(body.count + 2)
            connection.send(content: Data([UInt8(length >> 24), UInt8(length >> 16 & 0xFF), UInt8(length >> 8 & 0xFF), UInt8(length & 0xFF), 20, code]) + body, completion: .idempotent)
        }
        guard await read(connection, 68) != nil else { return }
        connection.send(content: Data([19]) + Data("BitTorrent protocol".utf8) + Data([0, 0, 0, 0, 0, 0x10, 0, 0]) + hash + Data(count: 20), completion: .idempotent)
        send(0, Data("d1:md11:ut_metadatai3ee13:metadata_sizei\(metadata.count)ee".utf8))
        while let head = await read(connection, 4), let body = await read(connection, Int(head[2]) << 8 | Int(head[3])) {
            guard body[1] == 3, let match = String(decoding: body[2...], as: UTF8.self).firstMatch(of: /piecei(\d+)e/), let piece = Int(match.1) else { continue }
            send(1, Data("d8:msg_typei1e5:piecei\(piece)e10:total_sizei\(metadata.count)ee".utf8) + metadata.dropFirst(piece * 16384).prefix(16384))
        }
    }
}

struct PeerTests {
    /// Two pieces long, so that putting them together is tested as well.
    private let info = Data("d6:lengthi5e4:name5:a.iso12:piece lengthi16384e6:pieces20000:".utf8) + Data(repeating: 7, count: 20000) + Data("e".utf8)
    private var hash: Data { Data(Insecure.SHA1.hash(data: info)) }
    private let me = Data(repeating: 1, count: 20)

    @Test func metadataComesFromAPeer() async throws {
        let peer = try await Peer(info, hash: hash)
        defer { peer.listener.cancel() }
        guard case .metadata(let data) = await PeerWire.ask(peer.address, infoHash: hash, peerID: me, wantsMetadata: true) else { Issue.record("no metadata"); return }
        #expect(data == info)
        let torrent = try #require(TorrentInfo(data: PeerWire.torrent(info: data, trackers: ["udp://a:1", "udp://b:2"])))
        #expect(torrent.infoHash == hash.map { String(format: "%02x", $0) }.joined())
        #expect(torrent.name == "a.iso" && torrent.trackers == ["udp://a:1", "udp://b:2"])
    }

    @Test func aConnectionAloneIsNoAnswer() async throws {
        let silent = try await Peer(nil, hash: hash)
        defer { silent.listener.cancel() }
        guard case .silent = await PeerWire.ask(silent.address, infoHash: hash, peerID: me, wantsMetadata: true, timeout: 0.5) else { Issue.record("counted as there"); return }
    }

    @Test func forgedMetadataIsRefused() async throws {
        let liar = try await Peer(info + Data([0]), hash: hash)
        defer { liar.listener.cancel() }
        guard case .alive = await PeerWire.ask(liar.address, infoHash: hash, peerID: me, wantsMetadata: true) else { Issue.record("accepted"); return }
    }
}
