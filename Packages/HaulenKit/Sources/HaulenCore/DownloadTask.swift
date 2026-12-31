import Foundation

public enum TaskStatus: String, Codable, CaseIterable, Sendable {
    /// In the queue: over the limit, or held by the schedule.
    case waiting
    case downloading
    /// yt-dlp is merging or converting.
    case processing
    case seeding
    /// Downloaded, and will seed when there is room or the schedule allows it.
    case seedWaiting
    /// Stopped by the user.
    case paused
    case completed
    case failed

    public var isDownloading: Bool { self == .downloading || self == .processing }
    public var isRunning: Bool { isDownloading || self == .seeding }
    /// All of the data is here.
    public var hasFinished: Bool { self == .completed || self == .seeding || self == .seedWaiting }
}

public enum TransferKind: String, Codable, Sendable { case file, torrent, media }

public enum MediaContainer: String, Codable, CaseIterable, Sendable { case mp4, mkv, webm }
public enum AudioFormat: String, Codable, CaseIterable, Sendable { case m4a, mp3, flac }
public enum CookieBrowser: String, Codable, CaseIterable, Sendable { case none, safari, chrome, firefox, edge, brave, opera }

/// What the user chose for a video or audio download.
public struct MediaRequest: Codable, Hashable, Sendable {
    /// The largest height to download; nil is the best there is.
    public var height: Int?
    public var container: MediaContainer = .mp4
    /// Set for an audio-only download.
    public var audio: AudioFormat?
    public var subtitles: [String] = []
    public var embedsThumbnail = false
    public var cookies: CookieBrowser = .none
    /// One file that already has picture and sound, for a Mac without ffmpeg.
    public var singleFile = false
    public var thumbnail: URL?
    public var duration: Double?
    public var author: String?
    public init() {}
}

/// Settings of a single download that differ from the defaults. The password is in the Keychain.
public struct TransferOptions: Codable, Hashable, Sendable {
    public var connections: Int?
    public var userAgent: String?
    public var referer: String?
    public var user: String?
    /// For example `sha-256=…`.
    public var checksum: String?
    public init() {}
    public var needsPassword: Bool { user?.isEmpty == false }
}

public struct DownloadTask: Codable, Hashable, Sendable, Identifiable {
    public var id = UUID()
    public var kind: TransferKind
    /// An address, a magnet link, or for a .torrent file the path of Haulen's own copy.
    public var source: String
    public var name: String
    public var folder: String
    public var addedAt = Date()
    public var completedAt: Date?
    public var status = TaskStatus.waiting
    public var tags: [UUID] = []
    /// False once the user has changed the tags.
    public var hasAutomaticTags = true
    public var totalBytes: Int64 = 0
    public var completedBytes: Int64 = 0
    public var uploadedBytes: Int64 = 0
    /// The identifier in aria2: 16 hexadecimal digits.
    public var gid: String?
    public var infoHash: String?
    /// Haulen's own copy of the .torrent file, by name.
    public var torrentCopy: String?
    public var files: [TorrentFile] = []
    /// The magnet link has been resolved, and the user should choose files before it goes on.
    public var awaitsFileChoice = false
    public var issue: TransferIssue?
    public var media: MediaRequest?
    public var options = TransferOptions()
    /// The file or folder that was written.
    public var outputPath: String?

    // Only meaningful while running.
    public var downloadSpeed: Int64 = 0
    public var uploadSpeed: Int64 = 0
    public var connections = 0
    public var seeders = 0
    public var retries = 0

    public init(kind: TransferKind, source: String, name: String, folder: String) {
        self.kind = kind
        self.source = source
        self.name = name
        self.folder = folder
    }

    public var fraction: Double {
        if status.hasFinished { return 1 }
        return totalBytes > 0 ? min(1, Double(completedBytes) / Double(totalBytes)) : 0
    }

    public var eta: Int? {
        guard status == .downloading, downloadSpeed > 0, totalBytes > completedBytes else { return nil }
        return Int((totalBytes - completedBytes) / downloadSpeed)
    }

    public var ratio: Double { completedBytes > 0 ? Double(uploadedBytes) / Double(completedBytes) : 0 }

    /// What the icon and the rules go by: the content rather than the way it arrives.
    public var fileKind: FileKind {
        if let media { return media.audio == nil ? .movie : .music }
        let own = FileKind(fileName: name)
        if own != .other, own != .torrent { return own }
        if kind == .torrent, let largest = files.max(by: { $0.length < $1.length }) {
            let inner = FileKind(fileName: largest.path)
            if inner != .other { return inner }
        }
        return kind == .torrent ? .torrent : own
    }

    public var subject: TagSubject { TagSubject(name: name, address: source, kind: fileKind) }
    /// The Keychain account of the site password.
    public var secretAccount: String { "site.\(id.uuidString)" }

    public var primaryFile: String? {
        guard let outputPath else { return nil }
        return outputPath.expandedPath
    }
}

public enum TaskFilter: String, CaseIterable, Sendable {
    case all, downloading, seeding, waiting, completed, attention, media, torrents

    public func includes(_ task: DownloadTask) -> Bool {
        switch self {
        case .all: true
        case .downloading: task.status.isDownloading
        case .seeding: task.status == .seeding || task.status == .seedWaiting
        case .waiting: task.status == .waiting || task.status == .paused
        case .completed: task.status.hasFinished
        case .attention: task.status == .failed || task.awaitsFileChoice
        case .media: task.kind == .media || [.movie, .music].contains(task.fileKind)
        case .torrents: task.kind == .torrent
        }
    }
}

public enum TaskSort: String, CaseIterable, Codable, Sendable {
    case added, progress, speed, name, size

    public func ordered(_ tasks: [DownloadTask]) -> [DownloadTask] {
        tasks.sorted { a, b in
            switch self {
            case .added: break
            case .progress: if a.fraction != b.fraction { return a.fraction > b.fraction }
            case .speed: if a.downloadSpeed + a.uploadSpeed != b.downloadSpeed + b.uploadSpeed { return a.downloadSpeed + a.uploadSpeed > b.downloadSpeed + b.uploadSpeed }
            case .name:
                let order = a.name.localizedStandardCompare(b.name)
                if order != .orderedSame { return order == .orderedAscending }
            case .size: if a.totalBytes != b.totalBytes { return a.totalBytes > b.totalBytes }
            }
            return a.addedAt != b.addedAt ? a.addedAt > b.addedAt : a.id.uuidString < b.id.uuidString
        }
    }
}
