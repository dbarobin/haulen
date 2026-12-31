import Foundation
import HaulenCore

public struct EngineInfo: Sendable, Equatable {
    public enum Source: String, Sendable { case custom, managed, bundled, homebrew, system }
    public let kind: EngineKind
    public let path: String
    public let source: Source
    /// Nil when the file exists but does not run.
    public let version: String?
    public init(kind: EngineKind, path: String, source: Source, version: String?) {
        self.kind = kind
        self.path = path
        self.source = source
        self.version = version
    }
    public var isHealthy: Bool { version != nil }
}

public struct SupportFolder: Sendable {
    public let url: URL
    public init(url: URL? = nil) {
        self.url = url ?? URL.applicationSupportDirectory.appending(path: "Haulen")
    }
    public var bin: URL { url.appending(path: "bin") }
    public var torrents: URL { url.appending(path: "torrents") }
    public var database: URL { url.appending(path: "tasks.sqlite") }
    public var session: URL { url.appending(path: "aria2.session") }
    public var marker: URL { url.appending(path: "aria2.pid.json") }
    public var dht: URL { url.appending(path: "dht.dat") }
    public var dht6: URL { url.appending(path: "dht6.dat") }

    public func create() throws {
        for folder in [url, bin, torrents] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        }
    }

    /// yt-dlp comes as a folder, which starts much faster than its single-file build.
    public func managedPath(_ kind: EngineKind) -> URL {
        kind == .ytDlp ? bin.appending(path: "yt-dlp/yt-dlp_macos") : bin.appending(path: kind.executable)
    }
}

/// Finds the engines: a path the user chose, then Haulen's own folder, the app bundle, and Homebrew.
public struct EngineLocator: Sendable {
    public let support: SupportFolder
    private let bundled: URL?
    private let homebrew: [String]

    public init(support: SupportFolder, bundled: URL? = Bundle.main.bundleURL.appending(path: "Contents/Helpers"),
                homebrew: [String] = ["/opt/homebrew/bin", "/usr/local/bin"]) {
        self.support = support
        self.bundled = bundled
        self.homebrew = homebrew
    }

    public func candidates(_ kind: EngineKind, custom: String?) -> [(String, EngineInfo.Source)] {
        var result: [(String, EngineInfo.Source)] = []
        // A chosen path that does not work is reported instead of silently replaced.
        if let custom, !custom.isEmpty { return [(custom.expandedPath, .custom)] }
        result.append((support.managedPath(kind).path(percentEncoded: false), .managed))
        if let bundled { result.append((bundled.appending(path: kind.executable).path(percentEncoded: false), .bundled)) }
        result += homebrew.map { ($0 + "/" + kind.executable, .homebrew) }
        result.append(("/usr/bin/" + kind.executable, .system))
        return result
    }

    public func locate(_ kind: EngineKind, custom: String?) async -> EngineInfo? {
        var broken: EngineInfo?
        for (path, source) in candidates(kind, custom: custom) where FileManager.default.isExecutableFile(atPath: path) {
            let info = EngineInfo(kind: kind, path: path, source: source, version: await Self.version(kind, at: path))
            if info.isHealthy { return info }
            broken = broken ?? info
        }
        return broken
    }

    static func version(_ kind: EngineKind, at path: String) async -> String? {
        guard let result = try? await Subprocess.run(path, [kind == .ffmpeg ? "-version" : "--version"], timeout: 30), result.status == 0 else { return nil }
        return parseVersion(kind, result.output)
    }

    static func parseVersion(_ kind: EngineKind, _ output: String) -> String? {
        guard let line = output.split(whereSeparator: \.isNewline).first.map(String.init) else { return nil }
        let words = line.split(separator: " ").map(String.init)
        switch kind {
        case .aria2: return line.hasPrefix("aria2 version") ? words.last : nil
        case .ytDlp: return words.count == 1 && line.first?.isNumber == true ? line : nil
        case .ffmpeg: return line.hasPrefix("ffmpeg version") && words.count > 2 ? words[2] : nil
        }
    }

    public static var brew: String? { ["/opt/homebrew/bin/brew", "/usr/local/bin/brew"].first(where: FileManager.default.isExecutableFile) }

    /// YouTube needs a JavaScript runtime. Returns yt-dlp's `name:path` form.
    public static func jsRuntime(custom: String) -> String? {
        let custom = custom.trimmingCharacters(in: .whitespaces).expandedPath
        let names = ["deno", "node", "bun", "quickjs"]
        if !custom.isEmpty {
            let file = (custom as NSString).lastPathComponent
            return FileManager.default.isExecutableFile(atPath: custom) ? names.first { file.hasPrefix($0) }.map { "\($0):\(custom)" } : nil
        }
        for name in names { for folder in ["/opt/homebrew/bin", "/usr/local/bin"] where FileManager.default.isExecutableFile(atPath: "\(folder)/\(name)") { return "\(name):\(folder)/\(name)" } }
        return nil
    }
}
