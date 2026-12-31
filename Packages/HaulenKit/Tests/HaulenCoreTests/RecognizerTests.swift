import Foundation
import Testing
@testable import HaulenCore

private let hash = "dd8255ecdc7ca55fb0bbf81323d87062db1f6d1c"

struct RecognizerTests {
    private func kinds(_ text: String) -> [RecognizedLink.Kind] {
        if case .links(let links) = InputRecognizer.recognize(text) { links.map(\.kind) } else { [] }
    }

    @Test(arguments: [
        ("https://example.com/a/file.zip", RecognizedLink.Kind.file),
        ("https://example.com/file.zip?token=1", .file),
        ("example.com/file.dmg", .file),
        ("ftp://example.com/pub/readme", .file),
        ("https://www.youtube.com/watch?v=aqz-KE-bpKQ", .media),
        ("https://m.bilibili.com/video/BV1xx", .media),
        ("https://example.com/live/index.m3u8", .media),
        ("https://example.com/article", .page),
        ("www.example.com", .page),
        ("https://example.com/release-1.2", .page),
        ("magnet:?xt=urn:btih:\(hash)&dn=Big+Buck+Bunny", .magnet),
        (hash, .magnet),
        ("/tmp/some folder/a.torrent", .torrentFile),
        ("file:///tmp/some%20folder/a.torrent", .torrentFile),
    ]) func singleLink(text: String, kind: RecognizedLink.Kind) {
        #expect(kinds(text) == [kind])
    }

    @Test(arguments: ["big buck bunny", "node.js", "1.5", "swift 6.0", "ubuntu 26.04", "magnet:?xt=urn:btmh:1220abcd", "javascript:alert(1)", "file:///etc/passwd", "什么是 BT 种子"])
    func search(text: String) {
        #expect(InputRecognizer.recognize(text) == .search(text))
    }

    @Test func emptyInput() { #expect(InputRecognizer.recognize(" \n ") == .empty) }

    @Test func severalLinesWithoutDuplicates() {
        let text = "https://a.com/1.zip\n\n  https://a.com/2.zip \nhttps://a.com/1.zip\nmagnet:?xt=urn:btih:\(hash)"
        #expect(kinds(text) == [.file, .file, .magnet])
    }

    @Test func linksInsideText() {
        guard case .links(let links) = InputRecognizer.recognize("下载看这里：https://a.com/1.zip，还有 (https://b.com/2.zip).") else { Issue.record("no links"); return }
        #expect(links.map(\.address) == ["https://a.com/1.zip", "https://b.com/2.zip"])
    }

    @Test func magnets() throws {
        let magnet = try #require(Magnet("magnet:?xt=urn:btih:\(hash.uppercased())&dn=Big+Buck+Bunny&tr=udp%3A%2F%2Ftracker.example%3A80"))
        #expect(magnet.infoHash == hash)
        #expect(magnet.name == "Big Buck Bunny")
        #expect(magnet.trackers == ["udp://tracker.example:80"])
        #expect(Magnet.normalizedHash("AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA") == String(repeating: "0", count: 40))
        #expect(Magnet.normalizedHash("77777777777777777777777777777777") == String(repeating: "f", count: 40))
        #expect(Magnet.normalizedHash("not a hash") == nil)
    }

    @Test func browserAddresses() throws {
        let url = try #require(URL(string: "haulen://add?url=https%3A%2F%2Fa.com%2F1.zip%3Fx%3D1%26y%3D2&url=file%3A%2F%2F%2Fetc%2Fpasswd&url=%2Ftmp%2Fa.torrent&url=https%3A%2F%2Fa.com%2F1.zip%3Fx%3D1%26y%3D2"))
        #expect(HaulenURL.links(in: url).map(\.address) == ["https://a.com/1.zip?x=1&y=2"])
        #expect(HaulenURL.links(in: URL(string: "haulen://remove?url=https://a.com/1.zip")!).isEmpty)
        #expect(HaulenURL.links(in: URL(string: "https://add?url=https://a.com/1.zip")!).isEmpty)
    }

    @Test func fileNames() {
        #expect("../../etc/passwd".safeFileName == "_.._etc_passwd")
        #expect(RecognizedLink(kind: .file, address: "https://a.com/%E6%96%87%E4%BB%B6.zip").suggestedName == "文件.zip")
        #expect(RecognizedLink(kind: .page, address: "https://a.com/").suggestedName == "a.com")
    }

    @Test func torrentFiles() throws {
        let info = "d5:filesld6:lengthi5e4:pathl1:a5:b.txteed6:lengthi7e4:pathl5:c.mp4eee4:name4:Demo12:piece lengthi16384e6:pieces20:aaaaaaaaaaaaaaaaaaaae"
        let torrent = try #require(TorrentInfo(data: Data("d8:announce10:udp://a:804:info\(info)e".utf8)))
        #expect(torrent.name == "Demo")
        #expect(torrent.files.map(\.path) == ["a/b.txt", "c.mp4"])
        #expect(torrent.files.map(\.index) == [1, 2])
        #expect(torrent.totalBytes == 12)
        #expect(torrent.infoHash.count == 40)
    }

    @Test(arguments: ["", "d", "d4:info", "i99999999999999999999e", "99999999999:a", "d4:infod4:name1:ae", String(repeating: "l", count: 5000)])
    func damagedTorrentFiles(text: String) { #expect(TorrentInfo(data: Data(text.utf8)) == nil) }
}
