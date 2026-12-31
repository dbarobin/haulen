import AppKit
import HaulenCore
import HaulenEngine
import Observation
import SwiftUI

enum SettingsPage: String, CaseIterable, Identifiable, Sendable {
    case general, scheduler, smartSpeed, tags, engines, proxy, torrents, browsers, search, donation, about
    var id: String { rawValue }

    static let groups: [(String, [SettingsPage])] = [
        ("settings.group.daily", [.general, .scheduler, .smartSpeed, .tags]),
        ("settings.group.engine", [.engines, .proxy, .torrents, .browsers, .search]),
        ("settings.group.support", [.donation, .about]),
    ]

    var symbol: String {
        switch self {
        case .general: "gearshape"
        case .scheduler: "calendar.badge.clock"
        case .smartSpeed: "gauge.with.dots.needle.50percent"
        case .tags: "tag"
        case .engines: "engine.combustion"
        case .proxy: "network"
        case .torrents: "point.3.connected.trianglepath.dotted"
        case .browsers: "safari"
        case .search: "magnifyingglass"
        case .donation: "cup.and.saucer"
        case .about: "info.circle"
        }
    }
    @MainActor var title: String { tr("settings.\(rawValue)") }
}

/// A download being set up in a sheet.
struct Draft: Identifiable, Equatable {
    let id = UUID()
    var text = ""
    static func == (a: Draft, b: Draft) -> Bool { a.id == b.id }
}

enum Sheet: Identifiable, Equatable {
    case newTask(Draft), media(String), files(UUID), password(UUID), cookies(UUID), onboarding
    var id: String {
        switch self {
        case .newTask(let draft): draft.id.uuidString
        case .media(let address): "media" + address
        case .files(let id): "files" + id.uuidString
        case .password(let id): "password" + id.uuidString
        case .cookies(let id): "cookies" + id.uuidString
        case .onboarding: "onboarding"
        }
    }
}

struct Toast: Identifiable, Equatable {
    let id = UUID()
    let text: String
    var symbol = "checkmark.circle"
    var isWarning = false
}

@MainActor @Observable
public final class AppModel {
    enum SearchScope: String, CaseIterable { case torrents, media }

    struct SearchState {
        var query: String
        var scope: SearchScope
        var results: [SearchResult] = []
        var pending = 0
        var failures: [(String, TransferIssue)] = []
    }

    public let settings: SettingsStore
    public let center: TransferCenter
    let updates = UpdateChecker()

    var omnibox = ""
    var focusOmnibox = 0
    var filter = TaskFilter.all
    var sort = TaskSort.added
    var query = ""
    var tagFilter: UUID?
    var selection: Set<UUID> = []
    var showsTags = true
    var showsInspector = false
    var sheet: Sheet?
    var toast: Toast?
    var search: SearchState?
    var isAskingServer = false
    var settingsPage = SettingsPage.general
    /// The downloads the user asked to remove, until they confirm.
    var removing: [UUID]?

    @ObservationIgnored var openMain: () -> Void = {}
    @ObservationIgnored var openSettings: (SettingsPage) -> Void = { _ in }
    @ObservationIgnored var preview: () -> Void = {}
    @ObservationIgnored private var searchTask: Task<Void, Never>?
    @ObservationIgnored private var toastTask: Task<Void, Never>?
    /// Sheets asked for while another one was open.
    @ObservationIgnored private var waitingSheets: [Sheet] = []

    public init(settings: SettingsStore, center: TransferCenter) {
        self.settings = settings
        self.center = center
        center.finderName = { title(of: $0) }
    }

    var tags: [DownloadTag] { settings.value.tags }

    var visibleTasks: [DownloadTask] {
        let words = query.lowercased().split(separator: " ")
        return sort.ordered(center.tasks.filter { task in
            filter.includes(task) && (tagFilter == nil || task.tags.contains(tagFilter!)) && words.allSatisfy { task.name.lowercased().contains($0) || task.source.lowercased().contains($0) }
        })
    }

    var selectedTask: DownloadTask? { selection.count == 1 ? selection.first.flatMap { center[$0] } : nil }
    func count(_ filter: TaskFilter) -> Int { center.tasks.lazy.filter(filter.includes).count }
    func count(tag: UUID) -> Int { center.tasks.lazy.filter { $0.tags.contains(tag) }.count }

    func show(_ text: String, symbol: String = "checkmark.circle", isWarning: Bool = false) {
        withAnimation(Theme.spring) { toast = Toast(text: text, symbol: symbol, isWarning: isWarning) }
        toastTask?.cancel()
        toastTask = Task { try? await Task.sleep(for: .seconds(isWarning ? 6 : 3)); if !Task.isCancelled { withAnimation(Theme.spring) { toast = nil } } }
    }

    func present(_ sheet: Sheet) {
        openMain()
        if self.sheet == nil { self.sheet = sheet } else if self.sheet != sheet { waitingSheets.append(sheet) }
    }

    func dismissSheet() {
        sheet = nil
        guard !waitingSheets.isEmpty else { return }
        let next = waitingSheets.removeFirst()
        Task { try? await Task.sleep(for: .milliseconds(350)); sheet = sheet ?? next }
    }

    // MARK: Input

    enum Origin { case user, outside }

    func submitOmnibox() {
        let text = omnibox
        if case .empty = InputRecognizer.recognize(text) { return present(.newTask(Draft())) }
        omnibox = ""
        accept(text)
    }

    /// `outside` is anything that came without the user choosing it in Haulen, such as a link opened
    /// by a web page. It is always shown first.
    func accept(_ text: String, from origin: Origin = .user) {
        switch InputRecognizer.recognize(text) {
        case .empty: break
        case .search(let query): if origin == .user { startSearch(query) }
        case .links(let links): accept(links, from: origin)
        }
    }

    func accept(_ links: [RecognizedLink], from origin: Origin) {
        guard let first = links.first else { return }
        let asks = settings.value.general.showsNewTask || origin == .outside
        if links.count == 1 {
            switch first.kind {
            case .media: return present(.media(first.address))
            case .page: return ask(first, asks: asks)
            case .torrentFile where !asks: return addTorrentFile(first)
            default: break
            }
        }
        if asks { return present(.newTask(Draft(text: links.map(\.address).joined(separator: "\n")))) }
        for link in links { if link.kind == .torrentFile { addTorrentFile(link) } else { center.add(NewTransfer(link: link)) } }
        didAdd(links.count)
    }

    private func ask(_ link: RecognizedLink, asks: Bool) {
        isAskingServer = true
        let probe = LinkProbe(session: center.webSession(), userAgent: settings.value.general.userAgentValue)
        Task {
            let answer = await probe.ask(link.address)
            isAskingServer = false
            if answer?.isPage == true { return present(.media(link.address)) }
            if asks { return present(.newTask(Draft(text: link.address))) }
            center.add(NewTransfer(link: link))
            didAdd(1)
        }
    }

    private func addTorrentFile(_ link: RecognizedLink) {
        guard let data = try? Data(contentsOf: URL(filePath: link.address)), TorrentInfo(data: data) != nil else { return show(tr("issue.badTorrent"), symbol: "exclamationmark.triangle", isWarning: true) }
        var new = NewTransfer(link: link)
        new.torrent = data
        center.add(new)
        disposeOfTorrentFile(link.address)
        didAdd(1)
    }

    func disposeOfTorrentFile(_ path: String) {
        if settings.value.torrents.trashesTorrentFile, !path.hasPrefix(center.support.url.path(percentEncoded: false)) { SystemActions.moveToTrash(path) }
    }

    func didAdd(_ count: Int) {
        guard count > 0 else { return }
        search = nil
        if settings.value.general.showsAllTasks { filter = .all; tagFilter = nil; query = "" }
        show(tr("toast.added", count), symbol: "arrow.down.circle")
    }

    /// Anything dropped on a window or the basket.
    func accept(_ providers: [NSItemProvider]) -> Bool {
        guard !providers.isEmpty else { return false }
        Task {
            var parts: [String] = []
            for provider in providers {
                if let url = await provider.url() { parts.append(url.isFileURL ? url.path(percentEncoded: false) : url.absoluteString) }
                else if let text = await provider.text() { parts.append(text) }
            }
            let usable = parts.filter { if case .links = InputRecognizer.recognize($0) { true } else { false } }
            if usable.isEmpty { show(tr("toast.nothingToAdd"), symbol: "questionmark.circle", isWarning: true) } else { openMain(); accept(usable.joined(separator: "\n")) }
        }
        return true
    }

    // MARK: Search

    func startSearch(_ query: String, scope: SearchScope? = nil) {
        searchTask?.cancel()
        let sources = settings.value.searchSources.filter(\.isEnabled)
        let hasTorrents = sources.contains { $0.kind != .media }
        let scope = scope ?? search?.scope ?? (hasTorrents ? .torrents : .media)
        let chosen = sources.filter { ($0.kind == .media) == (scope == .media) }
        search = SearchState(query: query, scope: scope, pending: chosen.count)
        let web = WebSearch(session: center.webSession()), ytDlp = center.ytDlp, secrets = center.secrets
        searchTask = Task {
            await withTaskGroup(of: (SearchSource, Result<[SearchResult], any Error>).self) { group in
                for source in chosen {
                    group.addTask {
                        do {
                            if source.kind == .media {
                                guard let ytDlp else { throw TransferIssue(.ytDlpMissing) }
                                return (source, .success(try await ytDlp.search(query, source: source)))
                            }
                            return (source, .success(try await web.search(query, source: source, apiKey: source.kind == .torznab ? secrets.secret(for: source.secretAccount) : nil)))
                        } catch { return (source, .failure(error)) }
                    }
                }
                for await (source, result) in group {
                    guard !Task.isCancelled else { return }
                    search?.pending -= 1
                    switch result {
                    case .success(let results): search?.results = ((search?.results ?? []) + results).sorted { ($0.seeders ?? -1) > ($1.seeders ?? -1) }
                    case .failure(let error): search?.failures.append((source.name, error as? TransferIssue ?? TransferIssue(.network)))
                    }
                }
            }
        }
    }

    func closeSearch() {
        searchTask?.cancel()
        withAnimation(Theme.spring) { search = nil }
    }

    // MARK: Tasks

    func toggle(_ task: DownloadTask) {
        if task.awaitsFileChoice { return present(.files(task.id)) }
        if task.status.isDownloading || task.status == .waiting || task.status == .seeding || task.status == .seedWaiting { center.pause(task.id) } else { center.resume(task.id) }
    }

    func open(_ task: DownloadTask) {
        guard let path = task.primaryFile, FileManager.default.fileExists(atPath: path) else { return show(tr("toast.fileMissing"), symbol: "questionmark.folder", isWarning: true) }
        NSWorkspace.shared.open(URL(filePath: path))
    }

    func reveal(_ task: DownloadTask) {
        let path = task.primaryFile ?? "", folder = task.folder.expandedPath
        if FileManager.default.fileExists(atPath: path) { NSWorkspace.shared.activateFileViewerSelecting([URL(filePath: path)]) }
        else if FileManager.default.fileExists(atPath: folder) { NSWorkspace.shared.open(URL(filePath: folder)) }
        else { show(tr("toast.fileMissing"), symbol: "questionmark.folder", isWarning: true) }
    }

    func copyAddress(_ task: DownloadTask) {
        ClipboardMonitor.ownText = task.source
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(task.source, forType: .string)
        show(tr("toast.copied"), symbol: "doc.on.doc")
    }

    func confirmRemoval(trashingFiles: Bool) {
        guard let ids = removing else { return }
        removing = nil
        selection.subtract(ids)
        withAnimation(Theme.spring) { center.remove(ids, trashingFiles: trashingFiles) }
    }

    /// Puts right what stopped a download.
    func fix(_ issue: TransferIssue, for id: UUID) {
        switch issue.fix {
        case .installEngine, .openEngines, .updateYtDlp: openSettings(.engines)
        case .openCookies: present(.cookies(id))
        case .openDiskAccess: NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")!)
        case .openProxy: openSettings(.proxy)
        case .startOver: center.startOver(id)
        case .chooseFolder: if let task = center[id], let folder = Panels.folder(startingAt: task.folder) { center.move(id, toFolder: folder) }
        case .enterPassword: present(.password(id))
        case .retry: center.resume(id)
        }
    }

    func handle(_ event: TransferEvent) {
        switch event {
        case .needsFileChoice(let task): present(.files(task.id))
        case .musicFailed: show(tr("toast.musicFailed"), symbol: "music.note", isWarning: true)
        case .completed, .failed, .allFinished, .engineUpdate: break
        }
    }

    func install(_ kind: EngineKind) {
        Task {
            do { try await center.install(kind); show(tr("engine.installed", kind.executable)) }
            catch let error as EngineInstaller.Failure { show(Self.text(error), symbol: "exclamationmark.triangle", isWarning: true) }
            catch { show(tr("engine.failure.download"), symbol: "exclamationmark.triangle", isWarning: true) }
        }
    }

    private static func text(_ failure: EngineInstaller.Failure) -> String {
        switch failure {
        case .checksumMismatch, .noChecksum: tr("engine.failure.checksum")
        case .doesNotRun, .noAsset: tr("engine.failure.run")
        case .noHomebrew: tr("engine.failure.noHomebrew")
        case .homebrew: tr("engine.failure.homebrew")
        case .download: tr("engine.failure.download")
        }
    }

    func applyAppearance() {
        NSApp.appearance = switch settings.value.general.appearance {
        case .system: nil
        case .light: NSAppearance(named: .aqua)
        case .dark: NSAppearance(named: .darkAqua)
        }
    }
}

extension NSItemProvider {
    @MainActor func url() async -> URL? {
        guard canLoadObject(ofClass: URL.self) else { return nil }
        return await withCheckedContinuation { continuation in _ = loadObject(ofClass: URL.self) { url, _ in continuation.resume(returning: url) } }
    }
    @MainActor func text() async -> String? {
        guard canLoadObject(ofClass: String.self) else { return nil }
        return await withCheckedContinuation { continuation in _ = loadObject(ofClass: String.self) { text, _ in continuation.resume(returning: text) } }
    }
}

/// Asks GitHub for the latest release, and only when told to.
@MainActor @Observable
final class UpdateChecker {
    enum State: Equatable { case idle, checking, upToDate, available(version: String, page: URL), failed }
    private(set) var state = State.idle

    static let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
    static let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "0"

    private struct Release: Decodable { let tag_name: String, html_url: URL }

    func check(_ session: URLSession) async {
        guard state != .checking else { return }
        state = .checking
        do {
            var request = URLRequest(url: Links.latestRelease, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
            request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
            let (data, response) = try await session.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode
            // No release has been published yet.
            if status == 404 { return state = .upToDate }
            guard status == 200 else { return state = .failed }
            let release = try JSONDecoder().decode(Release.self, from: data)
            guard let latest = Version(release.tag_name), let current = Version(Self.version),
                  release.html_url.scheme == "https", release.html_url.host() == "github.com" else { return state = .failed }
            state = latest > current ? .available(version: release.tag_name, page: release.html_url) : .upToDate
        } catch { state = .failed }
    }
}
