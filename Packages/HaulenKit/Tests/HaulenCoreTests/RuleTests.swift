import Foundation
import Testing
@testable import HaulenCore

private func condition(_ field: TagCondition.Field, _ operation: TagCondition.Operation, _ value: String) -> TagRulePredicate.Node {
    .condition(TagCondition(field, operation, value))
}

struct RuleTests {
    private let movie = TagSubject(name: "Big.Buck.Bunny.2008.MKV", address: "https://cdn.example.com/v/bunny?x=1", kind: .movie)

    @Test func matchModes() {
        let yes = condition(.kind, .equals, "movie"), no = condition(.kind, .equals, "music")
        #expect(TagRulePredicate(.all, [yes, yes]).evaluate(movie))
        #expect(!TagRulePredicate(.all, [yes, no]).evaluate(movie))
        #expect(TagRulePredicate(.any, [no, yes]).evaluate(movie))
        #expect(!TagRulePredicate(.any, [no, no]).evaluate(movie))
        #expect(TagRulePredicate(.none, [no, no]).evaluate(movie))
        #expect(!TagRulePredicate(.none, [no, yes]).evaluate(movie))
        for match in TagRulePredicate.Match.allCases { #expect(!TagRulePredicate(match).evaluate(movie)) }
    }

    @Test func nestedGroups() {
        let inner = TagRulePredicate(.any, [condition(.fileExtension, .equals, "mp4"), condition(.fileExtension, .equals, ".mkv")])
        #expect(TagRulePredicate(.all, [condition(.domain, .endsWith, "example.com"), .group(inner)]).evaluate(movie))
        #expect(!TagRulePredicate(.none, [.group(inner)]).evaluate(movie))
    }

    @Test(arguments: [
        (TagCondition(.name, .contains, "buck"), true), (TagCondition(.name, .notContains, "buck"), false),
        (TagCondition(.name, .beginsWith, "big"), true), (TagCondition(.name, .endsWith, ".mkv"), true),
        (TagCondition(.name, .matches, #"\b(19|20)\d{2}\b"#), true), (TagCondition(.name, .matches, "([unclosed"), false),
        (TagCondition(.fileExtension, .equals, "mkv"), true), (TagCondition(.fileExtension, .notEquals, "mp4"), true),
        (TagCondition(.domain, .equals, "cdn.example.com"), true), (TagCondition(.domain, .equals, "example.com"), false),
        (TagCondition(.address, .contains, "/v/"), true), (TagCondition(.name, .notEquals, "  "), false),
    ]) func operations(condition: TagCondition, expected: Bool) { #expect(condition.evaluate(movie) == expected) }

    @Test func defaultTags() {
        func names(_ file: String) -> [String] {
            let ids = DownloadTag.defaults.matching(TagSubject(name: file, address: "", kind: FileKind(fileName: file)))
            return DownloadTag.defaults.filter { ids.contains($0.id) }.map(\.name)
        }
        #expect(names("a.dmg") == ["application"])
        #expect(names("a.mp4") == ["movie"])
        #expect(names("a.flac") == ["music"])
        #expect(names("a.heic") == ["picture"])
        #expect(names("a.pdf") == ["other"])
        #expect(DownloadTag.defaults.map(\.name) == DownloadTag.builtInNames)
    }

    @Test func rulesSurviveStorage() throws {
        let tag = DownloadTag(name: "x", color: .pine, rule: .init(.all, [condition(.name, .contains, "a"), .group(.init(.none, [condition(.domain, .equals, "b")]))]))
        #expect(try JSONDecoder().decode(DownloadTag.self, from: JSONEncoder().encode(tag)) == tag)
    }

    @Test func contentDecidesTheKindOfATorrent() {
        var task = DownloadTask(kind: .torrent, source: "magnet:", name: "Bunny", folder: "/")
        #expect(task.fileKind == .torrent)
        task.files = [TorrentFile(index: 1, path: "a.txt", length: 1), TorrentFile(index: 2, path: "b.mkv", length: 9)]
        #expect(task.fileKind == .movie)
    }
}
