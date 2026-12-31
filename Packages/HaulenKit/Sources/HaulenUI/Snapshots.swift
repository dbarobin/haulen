#if DEBUG
import AppKit
import HaulenCore
import HaulenEngine
import SwiftUI

/// Draws every screen into a folder with made-up downloads: Haulen --snapshots <folder>
/// Nothing here starts an engine or touches the user's settings.
@MainActor
enum Snapshots {
    static func write(to folder: URL) async {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for (language, dark) in [(AppLanguage.zhHans, false), (.en, false), (.zhHans, true), (.en, true)] {
            L10n.shared.use(language)
            let suffix = "\(language.rawValue)-\(dark ? "dark" : "light")"
            func save<V: View>(_ name: String, _ size: CGSize, _ view: V) async { await draw(view, size, dark, folder.appending(path: "\(name)-\(suffix).png"), hasTitleBar: ["main", "inspector", "empty"].contains(name) || name.hasPrefix("settings-")) }

            let model = sample(language)
            await save("main", CGSize(width: 1000, height: 660), MainView(model: model))
            model.selection = [model.center.tasks[1].id]
            model.showsInspector = true
            await save("inspector", CGSize(width: 1180, height: 660), MainView(model: model))
            await save("empty", CGSize(width: 900, height: 560), MainView(model: sample(language, isEmpty: true)))
            for page in SettingsPage.allCases {
                model.settingsPage = page
                await save("settings-\(page.rawValue)", CGSize(width: 860, height: page == .scheduler || page == .general || page == .engines || page == .smartSpeed || page == .proxy ? 960 : 700), SettingsView(model: model))
            }
            await save("torrents-peers", CGSize(width: 640, height: 720), TorrentsPage(model: model, tab: .peers).padding(20).background(Theme.background).harbor())
            await save("torrents-files", CGSize(width: 640, height: 460), TorrentsPage(model: model, tab: .files).padding(20).background(Theme.background).harbor())
            await save("menubar", CGSize(width: 320, height: 320), MenuBarView(model: model) {}.background(Theme.surface))
            await save("basket", CGSize(width: 96, height: 96), BasketView(model: model))
            await save("onboarding", CGSize(width: 540, height: 620), OnboardingView(model: model).background(Theme.background).harbor())
            var engines = model.center.engines
            engines[.ffmpeg] = EngineInfo(kind: .ffmpeg, path: "/opt/homebrew/bin/ffmpeg", source: .homebrew, version: "9.1")
            model.center.present(model.center.tasks, engines: engines, speed: model.center.speed, scheduleState: model.center.scheduleState)
            await save("media", CGSize(width: 620, height: 620), MediaSheet(model: model, address: "https://www.youtube.com/watch?v=example", sample: video).background(Theme.background).harbor())
            await save("new", CGSize(width: 600, height: 560), NewTaskSheet(model: model, text: "https://cdn.example.org/releases/harbor-2.4.dmg").background(Theme.background).harbor())
        }
        print("Wrote snapshots to \(folder.path)")
    }

    private static func draw<V: View>(_ view: V, _ size: CGSize, _ dark: Bool, _ url: URL, hasTitleBar: Bool) async {
        let window = NSWindow(contentRect: NSRect(origin: CGPoint(x: -20_000, y: -20_000), size: size), styleMask: hasTitleBar ? [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView] : [.borderless], backing: .buffered, defer: false)
        if hasTitleBar {
            // As in AppCoordinator: the title bar changes the layout below it.
            window.titleVisibility = .hidden
            window.titlebarAppearsTransparent = true
            if !url.lastPathComponent.hasPrefix("settings-") { window.toolbar = NSToolbar(identifier: "Snapshot"); window.toolbarStyle = .unified }
        }
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        let host = NSHostingView(rootView: view.frame(width: size.width, height: size.height, alignment: .top).background(Theme.background))
        window.contentView = host
        window.orderFrontRegardless()
        host.layoutSubtreeIfNeeded()
        try? await Task.sleep(for: .milliseconds(180))
        let frame = hasTitleBar ? host.superview ?? host : host
        if let bitmap = frame.bitmapImageRepForCachingDisplay(in: frame.bounds) {
            frame.cacheDisplay(in: frame.bounds, to: bitmap)
            try? bitmap.representation(using: .png, properties: [:])?.write(to: url)
        }
        window.close()
    }

    private static var video: MediaInfo {
        var info = MediaInfo()
        info.title = "Tides of Victoria Harbour — 4K Timelapse"
        info.address = "https://www.youtube.com/watch?v=example"
        info.author = "Harbor Films"
        info.duration = 754
        info.qualities = [.init(height: 2160, bytes: 1_840_000_000, isSingleFile: false), .init(height: 1080, bytes: 412_000_000, isSingleFile: false), .init(height: 720, bytes: 186_000_000, isSingleFile: true)]
        info.hasAudioOnly = true
        info.audioBytes = 12_000_000
        info.subtitles = ["en", "zh-Hans"]
        return info
    }

    private static func sample(_ language: AppLanguage, isEmpty: Bool = false) -> AppModel {
        let defaults = UserDefaults(suiteName: "io.github.dbarobin.haulen.snapshots")!
        defaults.removePersistentDomain(forName: "io.github.dbarobin.haulen.snapshots")
        let settings = SettingsStore(defaults: defaults)
        settings.value.general.language = language
        settings.value.general.hasFinishedOnboarding = true
        settings.value.scheduler.isEnabled = true
        settings.value.scheduler.grid.fill(days: 1...5, hours: 18...22, with: .seeding)
        settings.value.scheduler.grid.fill(days: 0...6, hours: 0...6, with: .downloading)
        settings.value.scheduler.grid.fill(days: 0...0, hours: 18...23, with: .off)
        settings.value.torrents.port = 51_413
        let support = SupportFolder(url: FileManager.default.temporaryDirectory.appending(path: "haulen-snapshots"))
        let center = TransferCenter(settings: settings, secrets: MemorySecrets(), support: support, database: nil)
        let model = AppModel(settings: settings, center: center)
        let engines: [EngineKind: EngineInfo] = [
            .aria2: EngineInfo(kind: .aria2, path: "/opt/homebrew/bin/aria2c", source: .homebrew, version: "1.37.0"),
            .ytDlp: EngineInfo(kind: .ytDlp, path: NSHomeDirectory() + "/Library/Application Support/Haulen/bin/yt-dlp", source: .managed, version: "2026.12.12"),
        ]
        center.present(isEmpty ? [] : tasks(settings.value.tags), engines: engines, speed: SpeedDecision(limits: .unlimited, reason: .unlimited), scheduleState: settings.value.scheduler.grid.state(at: Date()))
        return model
    }

    private static func tasks(_ tags: [DownloadTag]) -> [DownloadTask] {
        func task(_ kind: TransferKind, _ name: String, _ source: String, _ status: TaskStatus, _ total: Int64, _ done: Double, tag: Int, change: (inout DownloadTask) -> Void = { _ in }) -> DownloadTask {
            var task = DownloadTask(kind: kind, source: source, name: name, folder: "~/Downloads")
            task.status = status
            task.totalBytes = total
            task.completedBytes = Int64(Double(total) * done)
            task.tags = tags.indices.contains(tag) ? [tags[tag].id] : []
            change(&task)
            return task
        }
        return [
            task(.media, "Tides of Victoria Harbour — 4K Timelapse", "https://www.youtube.com/watch?v=example", .downloading, 1_840_000_000, 0.64, tag: 1) { $0.downloadSpeed = 11_400_000; $0.media = MediaRequest(); $0.connections = 4 },
            task(.torrent, "debian-13.2.0-arm64-netinst.iso", "magnet:?xt=urn:btih:0123456789abcdef0123456789abcdef01234567", .downloading, 702_000_000, 0.38, tag: 0) {
                $0.downloadSpeed = 6_200_000; $0.uploadSpeed = 410_000; $0.connections = 42; $0.seeders = 31; $0.uploadedBytes = 88_000_000; $0.infoHash = "0123456789abcdef0123456789abcdef01234567"
            },
            task(.file, "harbor-field-recordings.flac", "https://cdn.example.org/audio/harbor-field-recordings.flac", .waiting, 318_000_000, 0, tag: 2),
            task(.file, "Haulen-0.1.0.dmg", "https://github.com/dbarobin/haulen/releases", .completed, 9_400_000, 1, tag: 0) { $0.completedAt = Date() },
            task(.torrent, "Open Movie Collection", "magnet:?xt=urn:btih:89abcdef0123456789abcdef0123456789abcdef", .seeding, 4_300_000_000, 1, tag: 1) { $0.uploadSpeed = 920_000; $0.uploadedBytes = 5_200_000_000; $0.connections = 9 },
            task(.media, "Members-only talk", "https://www.youtube.com/watch?v=members", .failed, 0, 0, tag: 1) { $0.media = MediaRequest(); $0.issue = TransferIssue(.cookiesNeeded) },
        ]
    }
}
#endif
