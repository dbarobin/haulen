import Foundation
import HaulenCore

/// What yt-dlp says about a page, before anything is downloaded.
public struct MediaInfo: Sendable, Equatable {
    public struct Quality: Sendable, Equatable, Identifiable {
        public let height: Int
        /// An estimate for picture and sound together.
        public let bytes: Int64?
        /// The server has a file of this size with both, so ffmpeg is not needed.
        public let isSingleFile: Bool
        public init(height: Int, bytes: Int64?, isSingleFile: Bool) {
            self.height = height
            self.bytes = bytes
            self.isSingleFile = isSingleFile
        }
        public var id: Int { height }
        public var label: String { height >= 4320 ? "8K" : height >= 2160 ? "4K" : "\(height)p" }
    }

    public struct Entry: Sendable, Equatable, Identifiable {
        public let index: Int
        public let title: String
        public let address: String
        public let duration: Double?
        public init(index: Int, title: String, address: String, duration: Double?) {
            self.index = index
            self.title = title
            self.address = address
            self.duration = duration
        }
        public var id: Int { index }
    }

    public var title = ""
    public var address = ""
    public var author: String?
    public var duration: Double?
    public var thumbnail: URL?
    public var qualities: [Quality] = []
    public var audioBytes: Int64?
    public var hasAudioOnly = false
    /// There is a file with picture and sound whose size is not known.
    public var hasSingleFile = false
    public var subtitles: [String] = []
    public var isLive = false
    public var entries: [Entry] = []
    public var isPlaylist: Bool { !entries.isEmpty }

    public init() {}

    public init?(json: Data) {
        guard let object = try? JSONSerialization.jsonObject(with: json) as? [String: Any] else { return nil }
        func text(_ keys: String..., from source: [String: Any]) -> String? { keys.lazy.compactMap { source[$0] as? String }.first { !$0.isEmpty } }
        func size(_ format: [String: Any]) -> Int64? {
            for key in ["filesize", "filesize_approx"] { if let value = format[key] as? NSNumber, value.int64Value > 0 { return value.int64Value } }
            return nil
        }
        title = text("title", "id", from: object) ?? ""
        address = text("webpage_url", "original_url", "url", from: object) ?? ""
        author = text("uploader", "channel", "artist", "creator", from: object)
        duration = (object["duration"] as? NSNumber)?.doubleValue
        thumbnail = text("thumbnail", from: object).flatMap(URL.init(string:))
        isLive = object["is_live"] as? Bool ?? false

        if let list = object["entries"] as? [[String: Any]] {
            entries = list.enumerated().compactMap { index, entry in
                guard let address = text("webpage_url", "url", from: entry), address.contains("://") else { return nil }
                return Entry(index: index + 1, title: text("title", "id", from: entry) ?? address, address: address, duration: (entry["duration"] as? NSNumber)?.doubleValue)
            }
            return
        }

        // A missing codec means "unknown"; only the word "none" means there is no such track.
        let formats = (object["formats"] as? [[String: Any]] ?? []).filter { ($0["ext"] as? String) != "mhtml" }
        func hasVideo(_ f: [String: Any]) -> Bool { (f["vcodec"] as? String) != "none" }
        func hasAudio(_ f: [String: Any]) -> Bool { (f["acodec"] as? String) != "none" }
        let audio = formats.filter { !hasVideo($0) && hasAudio($0) }
        let video = formats.filter(hasVideo)
        hasAudioOnly = !audio.isEmpty
        audioBytes = (audio.filter { $0["ext"] as? String == "m4a" }.compactMap(size).max()) ?? audio.compactMap(size).max()
        hasSingleFile = video.contains(where: hasAudio)
        let heights = Set(video.compactMap { ($0["height"] as? NSNumber)?.intValue }).filter { $0 >= 144 }
        qualities = heights.sorted(by: >).map { height in
            let same = video.filter { ($0["height"] as? NSNumber)?.intValue == height }
            let single = same.filter(hasAudio)
            // The order in which the download prefers them.
            let separate = same.filter { !hasAudio($0) }
            let preferred = separate.filter { $0["ext"] as? String == "mp4" }.compactMap(size).max() ?? separate.compactMap(size).max()
            return Quality(height: height, bytes: preferred.map { $0 + (audioBytes ?? 0) } ?? single.compactMap(size).max(), isSingleFile: !single.isEmpty)
        }
        subtitles = (object["subtitles"] as? [String: Any] ?? [:]).keys.filter { $0 != "live_chat" }.sorted()
    }

    /// The qualities on offer without ffmpeg.
    public var singleFileQualities: [Quality] { qualities.filter(\.isSingleFile) }
}

public struct YtDlpContext: Sendable {
    public var path: String
    public var ffmpeg: String?
    public var jsRuntime: String?
    public var proxy = ResolvedProxy()
    public var userAgent: String?

    public init(path: String, ffmpeg: String? = nil, jsRuntime: String? = nil, proxy: ResolvedProxy = ResolvedProxy(), userAgent: String? = nil) {
        self.path = path
        self.ffmpeg = ffmpeg
        self.jsRuntime = jsRuntime
        self.proxy = proxy
        self.userAgent = userAgent
    }
}

public enum YtDlpArguments {
    /// Common to every call. The user's own yt-dlp configuration could run commands, so it is ignored.
    static func common(_ context: YtDlpContext, cookies: CookieBrowser) -> [String] {
        var a = ["--ignore-config", "--color", "never", "--socket-timeout", "20"]
        // Without this, yt-dlp would use the system's proxy even when Haulen is set to none.
        if context.proxy.isDirect { a += ["--proxy", ""] }
        if let runtime = context.jsRuntime { a += ["--js-runtimes", runtime] }
        if cookies != .none { a += ["--cookies-from-browser", cookies.rawValue] }
        return a
    }

    public static func probe(_ address: String, context: YtDlpContext, cookies: CookieBrowser) -> [String] {
        common(context, cookies: cookies) + ["--dump-single-json", "--flat-playlist", "--no-warnings", "--", address]
    }

    public static func search(_ query: String, prefix: String, count: Int, context: YtDlpContext) -> [String] {
        common(context, cookies: .none) + ["--dump-single-json", "--flat-playlist", "--no-warnings", "--", "\(prefix)\(count):\(query)"]
    }

    public static func format(_ request: MediaRequest) -> String {
        let limit = request.height.map { "[height<=?\($0)]" } ?? ""
        if let audio = request.audio { return audio == .m4a ? "ba[ext=m4a]/ba/b" : "ba/b" }
        if request.singleFile { return "b\(limit)[ext=mp4]/b\(limit)/b" }
        return switch request.container {
        case .mp4: "bv*\(limit)[ext=mp4]+ba[ext=m4a]/bv*\(limit)+ba/b\(limit)/b"
        case .webm: "bv*\(limit)[ext=webm]+ba[ext=webm]/bv*\(limit)+ba/b\(limit)/b"
        case .mkv: "bv*\(limit)+ba/b\(limit)/b"
        }
    }

    static let progressMark = "[haulen]", stepMark = "[haulen-step]", fileMark = "[haulen-file]"

    /// `limit` is in bytes per second, zero meaning none.
    public static func download(_ task: DownloadTask, context: YtDlpContext, connections: Int, retries: Int, limit: Int64) -> [String] {
        let request = task.media ?? MediaRequest()
        var a = common(context, cookies: request.cookies)
        a += ["--no-playlist", "--newline", "--progress", "--no-quiet", "--progress-delta", "0.5",
              "--progress-template", "download:\(progressMark)%(progress.{status,downloaded_bytes,total_bytes,total_bytes_estimate,speed,eta,filename})j",
              "--progress-template", "postprocess:\(stepMark)%(progress.{status,postprocessor})j",
              "--print", "after_move:\(fileMark)%(filepath)s",
              "--continue", "--no-mtime", "--no-overwrites", "--retries", "\(retries)", "--fragment-retries", "\(retries)",
              "--concurrent-fragments", "\(min(max(connections, 1), 16))",
              "--format", format(request)]
        if limit > 0 { a += ["--limit-rate", "\(limit)"] }
        if let ffmpeg = context.ffmpeg {
            a += ["--ffmpeg-location", ffmpeg]
            if let audio = request.audio {
                a += ["--extract-audio", "--audio-format", audio.rawValue, "--audio-quality", "0"]
            } else if !request.singleFile {
                a += ["--merge-output-format", request.container == .mkv ? "mkv" : "\(request.container.rawValue)/mkv"]
            }
            if !request.subtitles.isEmpty, request.audio == nil {
                a += ["--write-subs", "--sub-langs", request.subtitles.joined(separator: ","), "--embed-subs"]
            }
            if request.embedsThumbnail, request.container != .webm || request.audio != nil { a += ["--embed-thumbnail"] }
        } else if !request.subtitles.isEmpty {
            a += ["--write-subs", "--sub-langs", request.subtitles.joined(separator: ",")]
        }
        // A percent sign in the name would start a field of the template.
        let name = String(task.name.safeFileName.prefix(120)).replacingOccurrences(of: "%", with: "%%")
        a += ["--paths", task.folder.expandedPath, "--output", (name.isEmpty ? "%(title).150B" : name) + " [%(id)s].%(ext)s", "--", task.source]
        return a
    }
}

public enum MediaEvent: Sendable, Equatable {
    /// `file` tells the separate picture and sound downloads apart.
    case progress(done: Int64, total: Int64?, speed: Int64, file: String)
    case fileFinished(file: String, bytes: Int64)
    case processing(String)
    case output(String)
    case log(String)

    private struct Progress: Decodable { let status: String?, downloaded_bytes, total_bytes, total_bytes_estimate, speed: Double?, filename: String? }
    private struct Step: Decodable { let status: String?, postprocessor: String? }

    static func parse(_ line: String) -> MediaEvent {
        func decode<T: Decodable>(_ mark: String, _ type: T.Type) -> T? {
            line.hasPrefix(mark) ? try? JSONDecoder().decode(type, from: Data(line.dropFirst(mark.count).utf8)) : nil
        }
        func whole(_ value: Double?) -> Int64 { value.flatMap { $0.isFinite && $0 > 0 && $0 < 9e18 ? Int64($0) : nil } ?? 0 }
        if line.hasPrefix(YtDlpArguments.fileMark) { return .output(String(line.dropFirst(YtDlpArguments.fileMark.count))) }
        if let p = decode(YtDlpArguments.progressMark, Progress.self) {
            let total = whole(p.total_bytes ?? p.total_bytes_estimate), file = p.filename ?? ""
            if p.status == "finished" { return .fileFinished(file: file, bytes: max(whole(p.downloaded_bytes), whole(p.total_bytes))) }
            return .progress(done: whole(p.downloaded_bytes), total: total > 0 ? total : nil, speed: whole(p.speed), file: file)
        }
        if let step = decode(YtDlpArguments.stepMark, Step.self) { return .processing(step.postprocessor ?? "") }
        return .log(line)
    }
}

/// Adds up the separate files of one video.
public struct MediaProgress: Sendable, Equatable {
    private var finished: [String: Int64] = [:]
    private var current: (file: String, done: Int64, total: Int64) = ("", 0, 0)
    /// The estimate from the probe, until the real sizes are known.
    private let estimate: Int64
    public init(estimate: Int64) { self.estimate = estimate }

    public mutating func apply(_ event: MediaEvent) {
        switch event {
        case .progress(let done, let total, _, let file): current = (file, done, max(total ?? 0, done))
        case .fileFinished(let file, let bytes):
            finished[file] = max(finished[file] ?? 0, bytes)
            if current.file == file { current = ("", 0, 0) }
        default: break
        }
    }

    public var done: Int64 { finished.values.reduce(0, +) + (finished[current.file] == nil ? current.done : 0) }
    public var total: Int64 { max(finished.values.reduce(0, +) + (finished[current.file] == nil ? current.total : 0), estimate) }
    public static func == (a: Self, b: Self) -> Bool { a.done == b.done && a.total == b.total }
}

public struct YtDlp: Sendable {
    public let context: YtDlpContext
    public init(_ context: YtDlpContext) { self.context = context }

    private var environment: [String: String] { Subprocess.environment(adding: context.proxy.environment) }

    private func json(_ arguments: [String]) async throws -> Data {
        let result: ProcessResult
        do { result = try await Subprocess.run(context.path, arguments, environment: environment, timeout: 120) }
        catch is CancellationError { throw CancellationError() }
        catch { throw TransferIssue(.ytDlpMissing, detail: error.localizedDescription) }
        guard result.status == 0, !result.output.isEmpty else { throw TransferIssue.ytDlp(result.error) }
        return Data(result.output.utf8)
    }

    public func probe(_ address: String, cookies: CookieBrowser = .none) async throws -> MediaInfo {
        guard var info = MediaInfo(json: try await json(YtDlpArguments.probe(address, context: context, cookies: cookies))) else { throw TransferIssue(.unsupportedPage) }
        if info.address.isEmpty { info.address = address }
        return info
    }

    public func search(_ query: String, source: SearchSource, count: Int = 20) async throws -> [SearchResult] {
        // A line break or colon in the query is harmless: it is a single argument after "--".
        let data = try await json(YtDlpArguments.search(query, prefix: source.address, count: count, context: context))
        return Self.results(data, source: source.name)
    }

    static func results(_ data: Data, source: String) -> [SearchResult] {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let entries = object["entries"] as? [[String: Any]] else { return [] }
        return entries.compactMap { entry in
            guard let address = (entry["webpage_url"] ?? entry["url"]) as? String, address.hasPrefix("http") else { return nil }
            var result = SearchResult(title: entry["title"] as? String ?? address, address: address, sourceName: source)
            result.isMedia = true
            result.duration = (entry["duration"] as? NSNumber)?.doubleValue
            result.author = (entry["channel"] ?? entry["uploader"]) as? String
            result.thumbnail = ((entry["thumbnails"] as? [[String: Any]])?.first?["url"] as? String).flatMap(URL.init(string:))
            return result
        }
    }

    /// Starts the download. `onEvent` gets every line; the returned process can be stopped and later continued.
    public func download(_ task: DownloadTask, connections: Int, retries: Int, limit: Int64, onEvent: @escaping @Sendable (MediaEvent) -> Void) throws -> RunningProcess {
        let process = RunningProcess(path: context.path, arguments: YtDlpArguments.download(task, context: context, connections: connections, retries: retries, limit: limit),
                                     environment: environment, onOutput: { onEvent(MediaEvent.parse($0)) }, onError: { onEvent(.log($0)) })
        try process.start()
        return process
    }
}
