import Foundation
import Testing
@testable import HaulenEngine

struct TrackerTests {
    private let six = Data([0x24, 0x09, 0x40, 0xF0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 0x1A, 0xE1])
    private let four = Data([93, 158, 213, 92, 0x1A, 0xE1])

    /// aria2 made three peers such as 36.9.64.240 out of this one.
    @Test func ipv6PeersAreNotTakenForIPv4() {
        #expect(PeerList(compact: six).v6 == [six])
        #expect(PeerList(compact: six).v4.isEmpty)
    }

    @Test func ipv4PeersStayIPv4() {
        #expect(PeerList(compact: four).v4 == [four])
        // Three that happen to look like one IPv6 address.
        let odd = Data([42, 7, 252, 68, 1, 1, 9, 9, 9, 9, 1, 1, 8, 8, 8, 8, 1, 1])
        #expect(PeerList(compact: odd, isCertain: true).v4.count == 3)
    }

    @Test func impossiblePeersAreDropped() {
        for start: [UInt8] in [[0, 0, 1, 0], [127, 0, 0, 1], [254, 66, 125, 201], [198, 18, 0, 1]] { #expect(PeerList(compact: Data(start + [1, 1])).count == 0) }
        #expect(PeerList(compact: Data([93, 158, 213, 92, 0, 0])).count == 0)
        #expect(PeerList(compact: Data()).count == 0)
    }

    @Test func announceKeepsTheBytes() throws {
        let query = "info_hash=%08%AD%A5%A7%A6%18%3A%AE%1E%09%D81%DFgH%D5f%09Z%10&peer_id=A2-1-37-0-%19%FCx%E1zJTs%19%8C&uploaded=1&downloaded=2&left=3&key=0000000f&port=6881&event=started"
        let announce = try #require(Announce(query: query))
        #expect(announce.hash == "08ada5a7a6183aae1e09d831df6748d566095a10")
        #expect(announce.peerID.count == 20 && announce.left == 3 && announce.key == 15 && announce.port == 6881 && announce.event == "started")
        #expect(Announce(query: "info_hash=abc&peer_id=x&port=1") == nil)
    }

    @Test func answersSurviveTheRoundTrip() throws {
        var peers = PeerList()
        peers.v4 = [four]; peers.v6 = [six]
        let answer = try #require(TrackerRelay.parse(TrackerRelay.encode(peers, interval: 60, seeders: 5, leechers: 6)))
        #expect(answer == TrackerAnswer(peers: peers, interval: 60, seeders: 5, leechers: 6))
        #expect(TrackerRelay.parse(Data("d14:failure reason4:nopee".utf8)) == nil)
        #expect(TrackerRelay.parse(Data("d5:peersld2:ip13:93.158.213.924:porti6881eeee".utf8))?.peers.v4 == [four])
    }
}
