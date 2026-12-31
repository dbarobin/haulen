import Foundation
import Observation

public enum UserAgent: String, Codable, CaseIterable, Sendable {
    case safari, chrome, firefox, custom
    public var value: String {
        switch self {
        case .safari: "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.0 Safari/605.1.15"
        case .chrome: "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/143.0.0.0 Safari/537.36"
        case .firefox: "Mozilla/5.0 (Macintosh; Intel Mac OS X 10.15; rv:146.0) Gecko/20100101 Firefox/146.0"
        case .custom: ""
        }
    }
}

/// Every setting. There are no passwords in here.
public struct Settings: Codable, Equatable, Sendable {
    public struct General: Codable, Equatable, Sendable {
        public var maxDownloads = 5
        public var maxUploads = 5
        public var userAgent = UserAgent.safari
        public var customUserAgent = ""
        public var whenFinished = CompletionAction.notify
        public var showsNewTask = true
        public var showsAllTasks = true
        public var showsMenuBar = true
        public var acceptsBrowserLinks = true
        public var watchesClipboard = false
        public var showsBasket = false
        public var language = AppLanguage.system
        public var appearance = AppAppearance.system
        /// Nil is the system's Downloads folder.
        public var folder: String?
        public var hasFinishedOnboarding = false

        public var userAgentValue: String {
            let custom = customUserAgent.trimmingCharacters(in: .whitespacesAndNewlines)
            return userAgent == .custom && !custom.isEmpty ? custom : (userAgent == .custom ? UserAgent.safari.value : userAgent.value)
        }
    }

    public struct Scheduler: Codable, Equatable, Sendable {
        public var isEnabled = false
        public var whenStopped = StopAction.nothing
        public var grid = WeekGrid(.active)
    }

    public struct Engines: Codable, Equatable, Sendable {
        /// Paths the user chose, by engine.
        public var customPaths: [String: String] = [:]
        public var connections = 8
        /// In megabytes. aria2 does not split pieces smaller than this.
        public var minSplitSize = 10
        public var maxTries = 5
        public var retryWait = 10
        public var saveInterval = 60
        /// Zero is the best quality.
        public var height = 1080
        public var container = MediaContainer.mp4
        public var embedsSubtitles = false
        public var embedsThumbnail = false
        public var cookies = CookieBrowser.none
        public var jsRuntime = ""
    }

    public struct Torrents: Codable, Equatable, Sendable {
        public enum AfterAdding: String, Codable, CaseIterable, Sendable { case chooseFiles, start }
        public var usesNATPMP = true
        public var usesUPnP = true
        public var port = 14082
        public var randomizesPort = false
        public var stopsAtRatio = true
        public var ratio = 2.0
        public var limitsSeedTime = false
        public var seedMinutes = 1440
        public var usesDHT = true
        public var usesLPD = false
        public var usesPEX = true
        public var maxPeers = 55
        /// Kilobytes per second; zero is no limit.
        public var uploadLimit = 0
        public var uploadLimitPerTask = 0
        public var trackers = ""
        public var trackerListURL = ""
        public var afterAdding = AfterAdding.chooseFiles
        public var trashesTorrentFile = false
        public var savesTorrentFiles = false
        public var torrentFolder: String?
    }

    public var general = General()
    public var scheduler = Scheduler()
    public var smartSpeed = SmartSpeedSettings()
    public var tags = DownloadTag.defaults
    public var syncsFinderTags = true
    public var engines = Engines()
    public var proxy = ProxySettings()
    public var torrents = Torrents()
    public var searchSources = SearchSource.defaults

    public init() {}

    public static var systemDownloads: String {
        FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first?.path(percentEncoded: false) ?? "~/Downloads".expandedPath
    }

    public var downloadFolder: String { general.folder?.expandedPath ?? Self.systemDownloads }

    /// Where a download with these tags goes: the first tag with a folder of its own decides.
    public func folder(for tagIDs: [UUID]) -> String {
        tagIDs.lazy.compactMap { id in tags.first { $0.id == id }?.folder }.first?.expandedPath ?? downloadFolder
    }

    /// Keeps numbers within what the engines accept, whatever was stored.
    public var normalized: Settings {
        var s = self
        func clamp(_ value: inout Int, _ range: ClosedRange<Int>) { value = min(max(value, range.lowerBound), range.upperBound) }
        clamp(&s.general.maxDownloads, 1...50)
        clamp(&s.general.maxUploads, 1...50)
        clamp(&s.engines.connections, 1...16)
        clamp(&s.engines.minSplitSize, 1...1024)
        clamp(&s.engines.maxTries, 1...100)
        clamp(&s.engines.retryWait, 0...600)
        clamp(&s.engines.saveInterval, 10...3600)
        clamp(&s.torrents.port, 1024...65535)
        clamp(&s.torrents.maxPeers, 1...1000)
        clamp(&s.torrents.seedMinutes, 1...525_600)
        clamp(&s.torrents.uploadLimit, 0...10_000_000)
        clamp(&s.torrents.uploadLimitPerTask, 0...10_000_000)
        s.torrents.ratio = min(max(s.torrents.ratio, 0.1), 100)
        return s
    }

    // MARK: Storage

    /// Lays what was stored over the defaults, so a setting added later gets its default value.
    static func merge(_ stored: Any, over defaults: Any) -> Any {
        guard let stored = stored as? [String: Any], var result = defaults as? [String: Any] else { return stored }
        for (key, value) in stored { result[key] = result[key].map { merge(value, over: $0) } ?? value }
        return result
    }

    public init(stored: Data) {
        self.init()
        guard let object = try? JSONSerialization.jsonObject(with: stored) as? [String: Any],
              let base = try? JSONSerialization.jsonObject(with: JSONEncoder().encode(self)) as? [String: Any] else { return }
        func decode(_ object: Any) -> Settings? {
            (try? JSONSerialization.data(withJSONObject: object)).flatMap { try? JSONDecoder().decode(Settings.self, from: $0) }
        }
        if let settings = decode(Self.merge(object, over: base)) { self = settings.normalized; return }
        // One damaged section must not reset the others.
        var merged = base
        for (key, value) in object {
            var trial = merged
            trial[key] = trial[key].map { Self.merge(value, over: $0) } ?? value
            if decode(trial) != nil { merged = trial }
        }
        if let settings = decode(merged) { self = settings.normalized }
    }
}

@MainActor @Observable
public final class SettingsStore {
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var observers: [(Settings, Settings) -> Void] = []

    public var value: Settings {
        didSet {
            guard value != oldValue else { return }
            defaults.set(try? JSONEncoder().encode(value), forKey: "settings")
            for observer in observers { observer(oldValue, value) }
        }
    }

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        value = defaults.data(forKey: "settings").map(Settings.init(stored:)) ?? Settings()
    }

    public func onChange(_ observer: @escaping (Settings, Settings) -> Void) { observers.append(observer) }
}
