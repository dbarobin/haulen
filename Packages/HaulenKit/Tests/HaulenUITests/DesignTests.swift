import AppKit
import Foundation
import HaulenCore
import HaulenEngine
import Testing
@testable import HaulenUI

private let root = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../../..").standardizedFileURL

/// Red, crimson, coral, pink and magenta. Grays have no hue worth judging.
private func isRed(_ red: Double, _ green: Double, _ blue: Double) -> Bool {
    let high = max(red, green, blue), low = min(red, green, blue), delta = high - low
    guard high > 0.15, delta / high > 0.2 else { return false }
    let hue = high == red ? 60 * (green - blue) / delta : high == green ? 120 + 60 * (blue - red) / delta : 240 + 60 * (red - green) / delta
    let angle = (hue + 360).truncatingRemainder(dividingBy: 360)
    return angle < 20 || angle > 285
}

private func parts(_ hex: UInt32) -> (Double, Double, Double) { (Double(hex >> 16 & 0xFF) / 255, Double(hex >> 8 & 0xFF) / 255, Double(hex & 0xFF) / 255) }

private func files(_ extensions: Set<String>) -> [URL] {
    ["App", "Packages/HaulenKit/Sources", "assets", "browser-extension"].flatMap { folder in
        (FileManager.default.enumerator(at: root.appending(path: folder), includingPropertiesForKeys: nil)?.compactMap { $0 as? URL } ?? []).filter { extensions.contains($0.pathExtension) }
    }
}

struct DesignTests {
    @Test func theDetectorKnowsRed() {
        for hex: UInt32 in [0xFF3B30, 0xEF4444, 0xE11D48, 0xFF7F50, 0xFF69B4, 0xFF00FF, 0x8B0000] { let c = parts(hex); #expect(isRed(c.0, c.1, c.2)) }
    }

    @Test func noTokenIsRed() {
        for (name, token) in Theme.Tokens.all { for hex in [token.light, token.dark] { let c = parts(hex); #expect(!isRed(c.0, c.1, c.2), "\(name)") } }
    }

    @Test func noRedInSources() throws {
        #expect(files(["swift"]).count > 30)
        for file in files(["swift", "svg", "html", "css", "js"]) {
            let text = try String(contentsOf: file, encoding: .utf8)
            for match in text.matches(of: /(?:0x|#)([0-9A-Fa-f]{6})\b/) { let c = parts(UInt32(match.1, radix: 16)!); #expect(!isRed(c.0, c.1, c.2), "\(file.lastPathComponent) \(match.0)") }
            #expect(!text.contains(/\.(red|pink|systemRed|systemPink|magenta)\b/), "\(file.lastPathComponent)")
            #expect(!text.contains(/role: \.destructive|badgeLabel/), "\(file.lastPathComponent) uses a control that macOS draws in red")
        }
    }

    @Test func noRedPixels() throws {
        let images = files(["png"])
        #expect(images.count >= 10)
        for file in images {
            let bitmap = try #require(NSBitmapImageRep(data: Data(contentsOf: file)))
            let step = max(1, bitmap.pixelsWide / 128)
            for x in stride(from: 0, to: bitmap.pixelsWide, by: step) {
                for y in stride(from: 0, to: bitmap.pixelsHigh, by: step) {
                    guard let color = bitmap.colorAt(x: x, y: y), color.alphaComponent > 0.2 else { continue }
                    if isRed(color.redComponent, color.greenComponent, color.blueComponent) { Issue.record("\(file.lastPathComponent) at \(x), \(y)"); return }
                }
            }
        }
    }

    /// WCAG AA for text: 4.5 to 1.
    @Test func textIsReadable() {
        func luminance(_ hex: UInt32) -> Double {
            func linear(_ v: Double) -> Double { v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
            let c = parts(hex)
            return 0.2126 * linear(c.0) + 0.7152 * linear(c.1) + 0.0722 * linear(c.2)
        }
        func ratio(_ a: UInt32, _ b: UInt32) -> Double { let x = luminance(a), y = luminance(b); return (max(x, y) + 0.05) / (min(x, y) + 0.05) }
        typealias T = Theme.Tokens
        let texts = [("ink", T.ink), ("secondary", T.secondary), ("brand", T.brand), ("download", T.download), ("active", T.active), ("seeding", T.seeding), ("amber", T.amber), ("bronze", T.bronze), ("lilac", T.lilac)]
        var pairs = texts.flatMap { text in [("background", T.background), ("surface", T.surface)].map { (text.0 + " on " + $0.0, text.1, $0.1) } }
        pairs += [("amber on wash", T.amber, T.amberWash), ("bronze on wash", T.bronze, T.bronzeWash), ("button", T.onBrand, T.brand), ("secondary on raised", T.secondary, T.raised)]
        for (name, text, back) in pairs {
            #expect(ratio(text.light, back.light) >= 4.5, "\(name), light: \(ratio(text.light, back.light))")
            #expect(ratio(text.dark, back.dark) >= 4.5, "\(name), dark: \(ratio(text.dark, back.dark))")
        }
    }
}

struct StringTests {
    private struct Catalog: Decodable {
        struct Unit: Decodable { let value: String }
        struct Form: Decodable { let stringUnit: Unit }
        struct Variations: Decodable { let plural: [String: Form] }
        struct Localization: Decodable {
            let stringUnit: Unit?
            let variations: Variations?
            var values: [String] { stringUnit.map { [$0.value] } ?? variations?.plural.values.map(\.stringUnit.value) ?? [] }
        }
        struct Entry: Decodable { let localizations: [String: Localization] }
        let strings: [String: Entry]
    }

    private func catalog() throws -> [String: Catalog.Entry] {
        try JSONDecoder().decode(Catalog.self, from: Data(contentsOf: root.appending(path: "App/Resources/Localizable.xcstrings"))).strings
    }

    @Test func bothLanguagesAreComplete() throws {
        for (key, entry) in try catalog() {
            #expect(Set(entry.localizations.keys) == ["en", "zh-Hans"], "\(key)")
            let formats = entry.localizations.values.flatMap(\.values).map { value in value.matches(of: /%(?:\d\$)?(?:lld|@)/).map { String($0.0) }.sorted() }
            #expect(Set(formats).count == 1, "\(key) has different placeholders")
            #expect(!entry.localizations.values.flatMap(\.values).contains(""), "\(key) is empty")
        }
    }

    @Test func everyKeyInTheCodeExists() throws {
        let known = Set(try catalog().keys)
        for file in files(["swift"]) where file.path.contains("/HaulenUI/") {
            let text = try String(contentsOf: file, encoding: .utf8)
            for match in text.matches(of: /\b(?:tr|own|system)\("([a-zA-Z][\w.]*)"/) { #expect(known.contains(String(match.1)), "\(file.lastPathComponent): \(match.1)") }
            // Keys chosen with a condition inside tr().
            for call in text.matches(of: /\btr\(([^"\n]*"[^)\n]*)\)/) {
                for match in call.1.matches(of: /"([a-zA-Z]+\.[\w.]+)"/) where !match.1.hasPrefix("arrow.") { #expect(known.contains(String(match.1)), "\(file.lastPathComponent): \(match.1)") }
            }
        }
    }

    /// Keys put together from the names of cases.
    @Test func everyCaseHasAName() throws {
        let known = Set(try catalog().keys)
        var keys: [String] = []
        func add<T: CaseIterable & RawRepresentable>(_ prefix: String, _: T.Type, suffix: String = "") where T.RawValue == String { keys += T.allCases.map { prefix + $0.rawValue + suffix } }
        add("issue.", TransferIssue.Code.self); add("issue.", TransferIssue.Code.self, suffix: ".hint")
        add("fix.", TransferIssue.Fix.self); add("filter.", TaskFilter.self); add("sort.", TaskSort.self); add("status.", TaskStatus.self)
        add("settings.", SettingsPage.self); add("mode.", SpeedMode.self); add("mode.", SpeedMode.self, suffix: ".hint")
        add("match.", SmartSpeedSettings.AppMatch.self); add("finished.", CompletionAction.self); add("stop.", StopAction.self); add("agent.", UserAgent.self)
        add("color.", TagColor.self); add("field.", TagCondition.Field.self); add("prompt.", TagCondition.Field.self); add("rule.", TagRulePredicate.Match.self)
        add("operation.", TagCondition.Operation.self); add("engine.", EngineKind.self, suffix: ".role"); add("afterAdding.", HaulenCore.Settings.Torrents.AfterAdding.self)
        keys += ScheduleState.allCases.map { "schedule.\($0)" }
        keys += SettingsPage.groups.map(\.0) + DownloadTag.builtInNames.map { "tag.\($0)" }
        keys += ["checking", "idle", "taken", "local", "mapped", "open"].flatMap { ["port.\($0)", "port.\($0).hint"] }
        keys += ["custom", "managed", "bundled", "homebrew", "system"].map { "source.\($0)" } + ["torznab", "json", "media"].map { "sources.kind.\($0)" }
        // The proxy, the Keychain and the field for a file's kind have no typed prompt.
        for key in keys where key != "prompt.kind" { #expect(known.contains(key), "\(key)") }
    }
}
