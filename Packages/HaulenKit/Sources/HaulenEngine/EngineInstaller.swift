import CryptoKit
import Foundation
import HaulenCore

/// Downloads engines from their GitHub releases into Haulen's folder, and checks SHA-256 before
/// anything runs. aria2 publishes no build for macOS, so that one comes from Homebrew.
public struct EngineInstaller: Sendable {
    public enum Failure: Error, Equatable { case noAsset, noChecksum, checksumMismatch, download(Int), doesNotRun, noHomebrew, homebrew(String) }
    public enum Method: Sendable { case github, homebrew }

    struct Release: Decodable, Sendable {
        struct Asset: Decodable, Sendable { let name: String, browser_download_url: URL, digest: String? }
        let tag_name: String, assets: [Asset]
    }

    private let support: SupportFolder
    private let session: URLSession
    public init(support: SupportFolder, session: URLSession) {
        self.support = support
        self.session = session
    }

    public static func method(for kind: EngineKind) -> Method { kind == .aria2 ? .homebrew : .github }

    /// yt-dlp has official builds. ffmpeg.org links to third parties for macOS; this is a widely used one.
    static func repository(_ kind: EngineKind) -> String { kind == .ytDlp ? "yt-dlp/yt-dlp" : "eugeneware/ffmpeg-static" }

    static var architecture: String {
        #if arch(arm64)
        "arm64"
        #else
        "x64"
        #endif
    }

    func latest(_ kind: EngineKind) async throws -> Release {
        var request = URLRequest(url: URL(string: "https://api.github.com/repos/\(Self.repository(kind))/releases/latest")!, timeoutInterval: 20)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        let (data, response) = try await session.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw Failure.download((response as? HTTPURLResponse)?.statusCode ?? 0) }
        return try JSONDecoder().decode(Release.self, from: data)
    }

    /// The version to offer when the managed copy is older. Only yt-dlp changes often enough to matter.
    public func update(for info: EngineInfo) async -> String? {
        guard info.kind == .ytDlp, let current = info.version, let latest = try? await latest(.ytDlp).tag_name else { return nil }
        return latest.compare(current, options: .numeric) == .orderedDescending ? latest : nil
    }

    public func install(_ kind: EngineKind, progress: @escaping @Sendable (Double) -> Void) async throws {
        try support.create()
        if Self.method(for: kind) == .homebrew { return try await installWithHomebrew(kind) }
        let release = try await latest(kind)
        let work = support.bin.appending(path: ".install-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: work) }

        if kind == .ytDlp {
            // The project's own checksum list, which its releases are signed with.
            guard let sums = release.assets.first(where: { $0.name == "SHA2-256SUMS" }) else { throw Failure.noChecksum }
            let (list, _) = try await session.data(from: sums.browser_download_url)
            let archive = try await fetch("yt-dlp_macos.zip", from: release, into: work, checksum: Self.checksum(of: "yt-dlp_macos.zip", in: String(decoding: list, as: UTF8.self)), progress: progress)
            let folder = work.appending(path: "yt-dlp")
            let result = try await Subprocess.run("/usr/bin/ditto", ["-x", "-k", archive.path(percentEncoded: false), folder.path(percentEncoded: false)], timeout: 120)
            guard result.status == 0 else { throw Failure.doesNotRun }
            try await finish(kind, folder.appending(path: "yt-dlp_macos"))
            try replace(support.bin.appending(path: "yt-dlp"), with: folder)
        } else {
            for (index, tool) in ["ffprobe", "ffmpeg"].enumerated() {
                let file = try await fetch("\(tool)-darwin-\(Self.architecture)", from: release, into: work, checksum: nil) { progress((Double(index) + $0) / 2) }
                if tool == "ffmpeg" { try await finish(kind, file) } else { try makeExecutable(file) }
                try replace(support.bin.appending(path: tool), with: file)
            }
        }
    }

    static func checksum(of name: String, in list: String) -> String? {
        for line in list.split(whereSeparator: \.isNewline) {
            let parts = line.split(whereSeparator: \.isWhitespace)
            if parts.count == 2, parts[1] == name || parts[1] == "*" + name { return String(parts[0]).lowercased() }
        }
        return nil
    }

    private func fetch(_ name: String, from release: Release, into folder: URL, checksum: String?, progress: @escaping @Sendable (Double) -> Void) async throws -> URL {
        guard let asset = release.assets.first(where: { $0.name == name }) else { throw Failure.noAsset }
        let published = asset.digest.flatMap { $0.hasPrefix("sha256:") ? String($0.dropFirst(7)) : nil }
        guard let expected = checksum ?? published, expected.count == 64 else { throw Failure.noChecksum }
        let (file, response) = try await session.download(from: asset.browser_download_url, delegate: DownloadProgress(progress))
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw Failure.download((response as? HTTPURLResponse)?.statusCode ?? 0) }
        let target = folder.appending(path: name)
        try FileManager.default.moveItem(at: file, to: target)
        guard try Self.sha256(of: target) == expected, published == nil || published == expected else { throw Failure.checksumMismatch }
        return target
    }

    static func sha256(of url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hash = SHA256()
        while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty { hash.update(data: chunk) }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private func makeExecutable(_ url: URL) throws {
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path(percentEncoded: false))
    }

    private func finish(_ kind: EngineKind, _ url: URL) async throws {
        try makeExecutable(url)
        guard await EngineLocator.version(kind, at: url.path(percentEncoded: false)) != nil else { throw Failure.doesNotRun }
    }

    private func replace(_ target: URL, with source: URL) throws {
        if FileManager.default.fileExists(atPath: target.path(percentEncoded: false)) { _ = try FileManager.default.replaceItemAt(target, withItemAt: source) }
        else { try FileManager.default.moveItem(at: source, to: target) }
    }

    private func installWithHomebrew(_ kind: EngineKind) async throws {
        guard let brew = EngineLocator.brew else { throw Failure.noHomebrew }
        let result = try await Subprocess.run(brew, ["install", "--formula", kind.formula], timeout: 1800)
        guard result.status == 0 else { throw Failure.homebrew(Redactor()(String(result.error.suffix(400)))) }
    }

    public func removeManaged(_ kind: EngineKind) throws {
        let names = kind == .ytDlp ? ["yt-dlp"] : (kind == .ffmpeg ? ["ffmpeg", "ffprobe"] : [kind.executable])
        for name in names {
            let url = support.bin.appending(path: name)
            if FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) { try FileManager.default.removeItem(at: url) }
        }
    }
}

private final class DownloadProgress: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let report: @Sendable (Double) -> Void
    private var observation: NSKeyValueObservation?
    init(_ report: @escaping @Sendable (Double) -> Void) { self.report = report }
    func urlSession(_ session: URLSession, didCreateTask task: URLSessionTask) {
        observation = task.progress.observe(\.fractionCompleted) { [report] progress, _ in report(progress.fractionCompleted) }
    }
}
