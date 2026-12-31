import AppKit
import HaulenCore
import Observation

/// Something to download, as the user described it.
public struct NewTransfer: Sendable {
    public var link: RecognizedLink
    public var name: String?
    /// Nil goes by the tags.
    public var folder: String?
    /// Nil lets the rules decide.
    public var tags: [UUID]?
    public var media: MediaRequest?
    public var estimatedBytes: Int64 = 0
    public var options = TransferOptions()
    public var password: String?
    public var startsNow = true
    /// The contents of a .torrent file, and the files wanted from it.
    public var torrent: Data?
    public var files: [TorrentFile] = []
    public init(link: RecognizedLink) { self.link = link }
}

public enum TransferEvent: Sendable {
    case completed(DownloadTask), failed(DownloadTask), needsFileChoice(DownloadTask), allFinished, musicFailed(DownloadTask), engineUpdate(EngineKind, String)
}

/// Owns the downloads: decides what runs, tells the engines, and keeps the list up to date.
@MainActor @Observable
public final class TransferCenter {
    public struct PendingAction: Equatable, Sendable { public let action: CompletionAction; public let date: Date }
    public enum EngineState: Equatable, Sendable { case starting, running, missing, failed(String) }

    public private(set) var tasks: [DownloadTask] = []
    public private(set) var downloadSpeed: Int64 = 0
    public private(set) var uploadSpeed: Int64 = 0
    public private(set) var speed = SpeedDecision(limits: .unlimited, reason: .unlimited)
    /// Nil while the scheduler is off.
    public private(set) var scheduleState: ScheduleState?
    public private(set) var engines: [EngineKind: EngineInfo] = [:]
    public private(set) var isCheckingEngines = false
    /// The progress of engines being installed.
    public private(set) var installing: [EngineKind: Double] = [:]
    public private(set) var engineUpdates: [EngineKind: String] = [:]
    public private(set) var engineState = EngineState.starting
    public private(set) var portMapping = PortMapping.off
    public private(set) var portState = PortState.checking
    /// Quitting or sleeping soon, unless the user objects.
    public private(set) var pendingAction: PendingAction?
    public private(set) var logs: [UUID: [String]] = [:]
    /// How many peers answered while the contents of a magnet link are unknown.
    public private(set) var peerAnswers: [UUID: PeerAnswers] = [:]
    public struct PeerAnswers: Equatable, Sendable { public let answered, asked: Int }

    @ObservationIgnored public var onEvent: (TransferEvent) -> Void = { _ in }
    @ObservationIgnored public let settings: SettingsStore
    @ObservationIgnored public let secrets: any SecretStoring
    @ObservationIgnored public let support: SupportFolder
    @ObservationIgnored private let database: TaskDatabase?
    @ObservationIgnored private let daemon: Aria2Daemon
    @ObservationIgnored private let bridge = SocksBridge()
    @ObservationIgnored private let book: AddressBook
    @ObservationIgnored private let relay: TrackerRelay
    @ObservationIgnored private var searches: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored private let mapper = PortMapper()
    @ObservationIgnored private let locator: EngineLocator
    @ObservationIgnored private var activity: AppActivityMonitor?
    @ObservationIgnored private var machine = SmartSpeedMachine()
    @ObservationIgnored private var media: [UUID: MediaRun] = [:]
    @ObservationIgnored private var dirty: Set<UUID> = []
    @ObservationIgnored private var unsaved: Set<UUID> = []
    @ObservationIgnored private var reconciling: Set<UUID> = []
    @ObservationIgnored private var overrides: Set<UUID> = []
    @ObservationIgnored private var loops: [Task<Void, Never>] = []
    @ObservationIgnored private var speedTimer: Task<Void, Never>?
    @ObservationIgnored private var actionTimer: Task<Void, Never>?
    @ObservationIgnored private var restartTimer: Task<Void, Never>?
    @ObservationIgnored private var restarts: [Date] = []
    @ObservationIgnored private var finishedSomething = false
    @ObservationIgnored private var isStopping = false
    @ObservationIgnored private var awake: (any NSObjectProtocol)?
    @ObservationIgnored public private(set) var torrentPort: Int

    private struct MediaRun {
        let process: RunningProcess
        var progress: MediaProgress
        var output: String?
        var errors: [String] = []
        /// Haulen interrupted it, so its exit says nothing about the download.
        var wasStopped = false
    }

    public init(settings: SettingsStore, secrets: any SecretStoring, support: SupportFolder = SupportFolder(), locator: EngineLocator? = nil, database: TaskDatabase?) {
        self.settings = settings
        self.secrets = secrets
        self.support = support
        self.locator = locator ?? EngineLocator(support: support)
        self.database = database
        daemon = Aria2Daemon(support: support)
        let book = AddressBook()
        self.book = book
        relay = TrackerRelay(book: book)
        torrentPort = settings.value.torrents.randomizesPort ? LocalPort.random() : settings.value.torrents.port
        settings.onChange { [weak self] old, new in self?.settingsChanged(old, new) }
    }

    /// Fills the list without starting anything, for screenshots.
    public func present(_ tasks: [DownloadTask], engines: [EngineKind: EngineInfo], speed: SpeedDecision, scheduleState: ScheduleState?) {
        self.tasks = tasks
        self.engines = engines
        self.speed = speed
        self.scheduleState = scheduleState
        engineState = .running
        portMapping = .mapped(.natPMP, externalAddress: nil)
        portState = .mapped(.natPMP)
        updateTotals()
    }

    private var value: Settings { settings.value }
    public subscript(id: UUID) -> DownloadTask? { tasks.first { $0.id == id } }

    private func change(_ id: UUID, _ edit: (inout DownloadTask) -> Void) {
        guard let index = tasks.firstIndex(where: { $0.id == id }) else { return }
        var task = tasks[index]
        edit(&task)
        guard task != tasks[index] else { return }
        tasks[index] = task
        unsaved.insert(id)
    }

    public func log(_ id: UUID, _ text: String) {
        var lines = logs[id] ?? []
        lines.append("\(Date().formatted(.iso8601.time(includingFractionalSeconds: false).dateSeparator(.omitted)))  \(redactor(text))")
        logs[id] = lines.suffix(300)
    }

    private var redactor: Redactor { Redactor(secrets: ProxyKind.allCases.compactMap { value.proxy[$0].user.isEmpty ? nil : secrets.secret(for: $0.secretAccount) }) }

    // MARK: Life cycle

    /// - Parameter onLoad: called once the list is there. The engines can take longer.
    public func start(onLoad: () -> Void = {}) async {
        tasks = (try? await database?.load()) ?? []
        for task in tasks where task.status.isRunning {
            change(task.id) { $0.status = task.status == .seeding ? .seedWaiting : .waiting; $0.downloadSpeed = 0; $0.uploadSpeed = 0 }
        }
        onLoad()
        activity = AppActivityMonitor { [weak self] in self?.updateSpeed() }
        await refreshEngines()
        await startAria2()
        updateSchedule()
        updateSpeed(immediately: true)
        loops = [
            Task { [weak self] in while !Task.isCancelled { await self?.poll(); try? await Task.sleep(for: .seconds(1)) } },
            Task { [weak self] in
                while !Task.isCancelled {
                    // On the minute, when schedules and time limits change.
                    let now = Date().timeIntervalSinceReferenceDate
                    try? await Task.sleep(for: .seconds(60 - now.truncatingRemainder(dividingBy: 60) + 0.05))
                    self?.updateSchedule()
                    self?.updateSpeed()
                }
            },
            Task { [weak self] in while !Task.isCancelled { try? await Task.sleep(for: .seconds(5)); await self?.save() } },
            Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(self?.value.normalized.engines.saveInterval ?? 60))
                    guard let self else { return }
                    await self.daemon.saveSession(hasPasswords: self.tasks.contains { $0.options.needsPassword && $0.gid != nil && !$0.status.hasFinished })
                }
            },
            // Router mappings expire, so they are renewed at half time.
            Task { [weak self] in while !Task.isCancelled { await self?.mapPort(); try? await Task.sleep(for: .seconds(Double(PortMapper.lifetime) / 2)) } },
        ]
    }

    public func stop() async {
        isStopping = true
        loops.forEach { $0.cancel() }
        [speedTimer, actionTimer, restartTimer].forEach { $0?.cancel() }
        let runs = media.values.map(\.process)
        media.keys.forEach(interrupt)
        await save()
        // The router can take a while to answer, so it is asked while aria2c says goodbye to its trackers.
        async let unmapped: Void = mapper.unmap()
        await daemon.stop(forgetting: tasks.filter(\.options.needsPassword).compactMap(\.gid))
        await bridge.stop()
        await relay.stop()
        await unmapped
        for run in runs { _ = await run.waitUntilExit() }
        await save()
    }

    private func save() async {
        let changed = tasks.filter { unsaved.contains($0.id) }
        unsaved = []
        guard !changed.isEmpty, let database else { return }
        do { try await database.save(changed) } catch { unsaved.formUnion(changed.map(\.id)) }
    }

    // MARK: Engines

    public func refreshEngines() async {
        isCheckingEngines = true
        defer { isCheckingEngines = false }
        let custom = value.engines.customPaths, locator = locator
        await withTaskGroup(of: (EngineKind, EngineInfo?).self) { group in
            for kind in EngineKind.allCases { group.addTask { (kind, await locator.locate(kind, custom: custom[kind.rawValue])) } }
            for await (kind, info) in group { engines[kind] = info }
        }
    }

    /// Throws `EngineInstaller.Failure`.
    public func install(_ kind: EngineKind) async throws {
        guard installing[kind] == nil else { return }
        installing[kind] = 0
        defer { installing[kind] = nil }
        try await installer.install(kind) { [weak self] fraction in Task { @MainActor in if self?.installing[kind] != nil { self?.installing[kind] = fraction } } }
        engineUpdates[kind] = nil
        await refreshEngines()
        if kind == .aria2 { await startAria2() }
        for task in tasks where task.status == .failed && (kind == .aria2 && task.issue?.code == .aria2Missing || kind == .ytDlp && task.issue?.code == .ytDlpMissing || kind == .ffmpeg && task.issue?.code == .ffmpegMissing) { resume(task.id) }
    }

    public func checkEngineUpdates() async {
        for info in engines.values { if let version = await installer.update(for: info) { engineUpdates[info.kind] = version; onEvent(.engineUpdate(info.kind, version)) } }
    }

    private var installer: EngineInstaller { EngineInstaller(support: support, session: webSession()) }

    private func startAria2() async {
        guard !isStopping else { return }
        guard let info = engines[.aria2], info.isHealthy else { engineState = .missing; return pump() }
        engineState = .starting
        do {
            for task in tasks where task.kind == .torrent && !task.status.hasFinished || task.status == .seedWaiting { await registerTrackers(task) }
            let network = await aria2Network().merging(await dhtEntry()) { $1 }
            let client = try await daemon.start(path: info.path, settings: value, proxy: network, torrentPort: torrentPort) { [weak self] in
                Task { @MainActor in await self?.daemonExited() }
            }
            await adopt(client)
            await applyLimits()
            engineState = .running
            pump()
        } catch Aria2Daemon.Failure.didNotStart(let message) { engineState = .failed(message) } catch { engineState = .failed(redactor(error.localizedDescription)) }
    }

    /// Forgets what the saved session brought back but no download refers to.
    private func adopt(_ client: Aria2Client) async {
        let known = Set(tasks.filter { !$0.status.hasFinished || $0.status == .seedWaiting }.compactMap(\.gid))
        for status in (try? await client.all()) ?? [] where !known.contains(status.gid) { await client.forget(status.gid) }
    }

    private func daemonExited() async {
        guard !isStopping else { return }
        for task in tasks where task.kind != .media && task.status.isRunning {
            log(task.id, "aria2c exited")
            change(task.id) { $0.status = $0.status == .seeding ? .seedWaiting : .waiting; $0.downloadSpeed = 0; $0.uploadSpeed = 0 }
        }
        restarts = restarts.filter { $0.timeIntervalSinceNow > -60 } + [Date()]
        guard restarts.count <= 3 else { engineState = .failed("aria2c exited repeatedly"); return }
        try? await Task.sleep(for: .seconds(1))
        await startAria2()
    }

    public func restartEngine() async {
        restarts = []
        for task in tasks where task.kind != .media && task.status.isRunning { change(task.id) { $0.status = $0.status == .seeding ? .seedWaiting : .waiting } }
        await daemon.stop(forgetting: tasks.filter(\.options.needsPassword).compactMap(\.gid))
        await startAria2()
    }

    // MARK: Settings

    private func settingsChanged(_ old: Settings, _ new: Settings) {
        if old.engines.customPaths != new.engines.customPaths { Task { await refreshEngines(); await restartEngine() } }
        if old.scheduler != new.scheduler { updateSchedule() }
        if old.smartSpeed != new.smartSpeed { updateSpeed(immediately: true) }
        if old.torrents.port != new.torrents.port { torrentPort = new.normalized.torrents.port }
        // aria2 reads these only when it starts.
        if old.torrents.port != new.torrents.port || old.torrents.usesDHT != new.torrents.usesDHT { restartSoon() }
        else if old.engines != new.engines || old.torrents != new.torrents || old.proxy != new.proxy || old.general != new.general { Task { await applyOptions() } }
        if (old.torrents.usesNATPMP, old.torrents.usesUPnP) != (new.torrents.usesNATPMP, new.torrents.usesUPnP) { Task { await mapPort() } }
        if old.general.maxDownloads != new.general.maxDownloads || old.general.maxUploads != new.general.maxUploads { pump() }
        if old.torrents.uploadLimit != new.torrents.uploadLimit { Task { await applyLimits() } }
    }

    /// Several quick changes, such as typing a port, restart aria2 once.
    private func restartSoon() {
        restartTimer?.cancel()
        restartTimer = Task {
            try? await Task.sleep(for: .seconds(1.5))
            guard !Task.isCancelled else { return }
            await restartEngine()
            await mapPort()
        }
    }

    private func applyOptions() async {
        guard let client = await daemon.client else { return }
        let options = Aria2Options.global(value, proxy: await aria2Network())
        do { try await client.setGlobal(options) } catch { engineState = .failed(redactor("\(error)")) }
        await applyLimits()
    }

    /// Call after a proxy password changed, which the settings do not notice.
    public func proxySecretChanged() { Task { await applyOptions() } }

    private var proxy: ResolvedProxy { ResolvedProxy.resolve(value.proxy, secrets: secrets) }

    /// The proxy, and Haulen's relay in place of every tracker.
    private func aria2Network() async -> [String: String] {
        var options = await aria2Proxy()
        // Without the relay aria2 asks the trackers itself, as it always could.
        guard let address = try? await relay.start(session: webSession(), onReport: { [weak self] hash, line in
            Task { @MainActor in if let self, let task = self.tasks.first(where: { $0.infoHash == hash }) { self.log(task.id, line) } }
        }) else { return options }
        options["bt-tracker"] = address
        options["bt-exclude-tracker"] = "*"
        options["no-proxy"] = [options["no-proxy"] ?? "", "127.0.0.1"].filter { !$0.isEmpty }.joined(separator: ",")
        return options
    }

    /// aria2 knows no one to ask on its first run. A plain name would not do behind some VPNs, see `AddressBook`.
    private func dhtEntry() async -> [String: String] {
        guard value.torrents.usesDHT else { return [:] }
        let session = webSession()
        for host in ["dht.transmissionbt.com", "router.bittorrent.com"] {
            if let address = await book.addresses(of: host, session: session).first { return ["dht-entry-point": "\(address):6881"] }
        }
        return [:]
    }

    private func registerTrackers(_ task: DownloadTask) async {
        guard let hash = task.infoHash else { return }
        let info = task.torrentCopy.flatMap { try? Data(contentsOf: support.torrents.appending(path: $0)) }.flatMap(TorrentInfo.init(data:))
        // A magnet link can name trackers that the file it leads to does not.
        var list = (info?.trackers ?? []) + (Magnet(task.source)?.trackers ?? [])
        if info?.isPrivate != true { list.append(value.torrents.trackers) }
        await relay.set(Aria2Options.trackers(list.joined(separator: "\n")), for: hash)
    }

    /// Looks for the contents of a magnet link next to aria2, which asks few peers at a time and
    /// can fill all its places with silent ones. Whoever is first wins.
    private func searchMetadata(_ id: UUID) {
        guard searches[id] == nil, let task = self[id], let magnet = Magnet(task.source), task.torrentCopy == nil, task.files.isEmpty else { return }
        let hash = Data(stride(from: 0, to: 40, by: 2).compactMap { UInt8(magnet.infoHash.dropFirst($0).prefix(2), radix: 16) })
        searches[id] = Task {
            defer { searches[id] = nil; peerAnswers[id] = nil }
            while let task = self[id], task.status == .downloading, task.files.isEmpty, !Task.isCancelled, !isStopping {
                let trackers = Aria2Options.trackers((magnet.trackers + [value.torrents.trackers]).joined(separator: "\n"))
                let data = await relay.metadata(for: hash, trackers: trackers, port: UInt16(clamping: torrentPort), session: webSession())
                let tally = await relay.tally(magnet.infoHash)
                peerAnswers[id] = PeerAnswers(answered: tally.answered, asked: tally.asked)
                log(id, "file list: \(tally.answered) of \(tally.asked) peers answered, \(data == nil ? "not found yet" : "found")")
                if let data { return await adopt(PeerWire.torrent(info: data, trackers: magnet.trackers), for: id) }
                try? await Task.sleep(for: .seconds(15))
            }
        }
    }

    private func adopt(_ torrent: Data, for id: UUID) async {
        guard let info = TorrentInfo(data: torrent), let task = self[id], task.status == .downloading, task.files.isEmpty else { return }
        let asks = value.torrents.afterAdding == .chooseFiles && info.files.count > 1
        // From here on `poll` leaves aria2's own attempt alone.
        change(id) {
            $0.gid = nil
            $0.files = info.files
            $0.name = info.name
            $0.totalBytes = info.totalBytes
            keepTorrent(torrent, for: &$0)
            if asks { $0.status = .paused; $0.awaitsFileChoice = true }
        }
        if let gid = task.gid, let client = await daemon.client { await client.forget(gid) }
        retag(id, was: task.subject)
        if asks, let task = self[id] { onEvent(.needsFileChoice(task)); pump() } else { settle(id) }
    }

    private func aria2Proxy() async -> [String: String] {
        let proxy = proxy
        var local: ProxyEndpoint?
        if let socks = proxy.socks, !proxy.isDirect, proxy.http == nil || proxy.https == nil {
            // Should the bridge fail, the address refuses connections: better than going around the proxy.
            local = (try? await bridge.endpoint(for: socks)) ?? ProxyEndpoint(host: "127.0.0.1", port: 9)
        } else { await bridge.stop() }
        return proxy.aria2Options(bridge: local)
    }

    public func webSession() -> URLSession { URLSession(configuration: proxy.sessionConfiguration()) }

    public var ytDlp: YtDlp? {
        guard let info = engines[.ytDlp], info.isHealthy else { return nil }
        return YtDlp(YtDlpContext(path: info.path, ffmpeg: engines[.ffmpeg].flatMap { $0.isHealthy ? $0.path : nil },
                                  jsRuntime: EngineLocator.jsRuntime(custom: value.engines.jsRuntime), proxy: proxy, userAgent: value.general.userAgentValue))
    }

    public var hasFFmpeg: Bool { engines[.ffmpeg]?.isHealthy == true }

    // MARK: Schedule and speed

    private func updateSchedule() {
        let new = value.scheduler.isEnabled ? value.scheduler.grid.state(at: Date()) : nil
        guard new != scheduleState else { return }
        let old = scheduleState
        scheduleState = new
        overrides = []
        if new == .off, old != nil {
            switch value.scheduler.whenStopped {
            case .nothing: break
            case .pauseAll: pauseAll()
            case .quit: schedule(.quit)
            case .sleep: schedule(.sleep)
            }
        }
        pump()
        Task { await applyLimits() }
    }

    private func updateSpeed(immediately: Bool = false) {
        let now = Date()
        let decision = SpeedDecision.evaluate(value.smartSpeed, at: now, frontmost: activity?.frontmost, running: activity?.running ?? [])
        let due = machine.update(decision, at: now, immediately: immediately)
        speedTimer?.cancel()
        if let due { speedTimer = Task { try? await Task.sleep(for: .seconds(max(0.05, due.timeIntervalSinceNow + 0.02))); if !Task.isCancelled { updateSpeed() } } }
        guard machine.applied != speed else { return }
        let changed = machine.applied.limits != speed.limits
        speed = machine.applied
        guard changed else { return }
        Task { await applyLimits() }
        // yt-dlp takes its limit when it starts, so running ones are continued with the new one.
        for id in media.keys where self[id]?.status == .downloading { interrupt(id) }
    }

    /// The part of the limit for one video, when several things download at once.
    private var mediaShare: Int64 {
        guard speed.limits.download > 0 else { return 0 }
        return max(1000, speed.limits.download / Int64(max(1, tasks.filter { $0.status == .downloading }.count)))
    }

    private func applyLimits() async {
        guard let client = await daemon.client else { return }
        var limits = speed.limits
        let videos = Int64(tasks.filter { $0.kind == .media && $0.status == .downloading }.count)
        if limits.download > 0 { limits.download = max(1000, limits.download - videos * mediaShare) }
        let own = Int64(value.torrents.uploadLimit) * 1000
        if own > 0 { limits.upload = limits.upload > 0 ? min(limits.upload, own) : own }
        // "Download only" keeps running torrents from giving anything but the minimum.
        if scheduleState == .downloading { limits.upload = 1024 }
        try? await client.setGlobal(["max-overall-download-limit": "\(limits.download)", "max-overall-upload-limit": "\(limits.upload)"])
    }

    // MARK: Adding

    /// Returns the existing download if the address is already in the list and unfinished.
    @discardableResult
    public func add(_ new: NewTransfer) -> UUID {
        var address = new.link.address, options = new.options, password = new.password
        if let login = Self.extractLogin(&address) { options.user = options.user ?? login.user; password = password ?? login.password }
        if let existing = tasks.first(where: { $0.source == address && !$0.status.hasFinished && $0.media == new.media }) {
            if existing.status == .failed || existing.status == .paused, new.startsNow { resume(existing.id) }
            return existing.id
        }
        let kind: TransferKind = new.media != nil ? .media : (new.link.kind == .magnet || new.link.kind == .torrentFile || address.lowercased().hasSuffix(".torrent") ? .torrent : .file)
        let name = new.name?.safeFileName ?? ""
        var task = DownloadTask(kind: kind, source: address, name: name.isEmpty ? new.link.suggestedName : name, folder: "")
        task.media = new.media
        task.totalBytes = new.estimatedBytes
        task.options = options
        task.status = new.startsNow ? .waiting : .paused
        task.files = new.files
        if kind == .file, !name.isEmpty { task.outputPath = name }
        if let magnet = Magnet(address) { task.infoHash = magnet.infoHash }
        if let data = new.torrent, let info = TorrentInfo(data: data) {
            task.infoHash = info.infoHash
            task.totalBytes = info.files.filter { file in new.files.first { $0.index == file.index }?.selected ?? true }.reduce(0) { $0 + $1.length }
            if new.name == nil { task.name = info.name }
            if task.files.isEmpty { task.files = info.files }
            keepTorrent(data, for: &task)
        }
        task.hasAutomaticTags = new.tags == nil
        task.tags = new.tags ?? value.tags.matching(task.subject)
        task.folder = (new.folder ?? value.folder(for: task.tags)).abbreviatedPath
        if options.needsPassword { secrets.setSecret(password, for: task.secretAccount) }
        tasks.append(task)
        unsaved.insert(task.id)
        Task { await save() }
        pump()
        return task.id
    }

    static func extractLogin(_ address: inout String) -> (user: String, password: String?)? {
        guard !address.lowercased().hasPrefix("magnet:"), var parts = URLComponents(string: address), let user = parts.user, !user.isEmpty else { return nil }
        let password = parts.password
        parts.user = nil
        parts.password = nil
        guard let clean = parts.string else { return nil }
        address = clean
        return (user, password)
    }

    private func keepTorrent(_ data: Data, for task: inout DownloadTask) {
        guard let hash = task.infoHash else { return }
        let name = hash + ".torrent"
        try? support.create()
        try? data.write(to: support.torrents.appending(path: name), options: .atomic)
        task.torrentCopy = name
        if value.torrents.savesTorrentFiles {
            let folder = URL(filePath: value.torrents.torrentFolder?.expandedPath ?? value.downloadFolder)
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try? data.write(to: folder.appending(path: task.name.safeFileName + ".torrent"), options: .withoutOverwriting)
        }
    }

    // MARK: Commands

    public func pause(_ id: UUID) {
        guard let task = self[id] else { return }
        overrides.remove(id)
        switch task.status {
        // Pausing a finished torrent ends its seeding.
        case .seeding, .seedWaiting: change(id) { $0.status = .completed }
        case .completed, .failed, .paused: return
        default: change(id) { $0.status = .paused }
        }
        settle(id)
    }

    public func resume(_ id: UUID) {
        guard let task = self[id], task.status == .paused || task.status == .failed || task.status == .waiting else { return }
        // Asking for one download by name beats the schedule until that changes.
        if scheduleState?.allowsDownloads == false { overrides.insert(id) }
        change(id) { $0.status = .waiting; $0.issue = nil; $0.awaitsFileChoice = false; $0.retries = 0 }
        pump()
    }

    public func pauseAll() { for task in tasks where task.status.isDownloading || task.status == .waiting || task.status == .seeding || task.status == .seedWaiting {
        if task.status.hasFinished { change(task.id) { $0.status = .completed } } else { change(task.id) { $0.status = .paused } }
        settle(task.id)
    } }

    public func resumeAll() { for task in tasks where task.status == .paused && !task.awaitsFileChoice { change(task.id) { $0.status = .waiting } }; pump() }

    /// Deletes what was downloaded so far and begins again.
    public func startOver(_ id: UUID) {
        guard let task = self[id], !task.status.hasFinished else { return }
        change(id) { $0.status = .paused }
        Task {
            await halt(task)
            for path in partialFiles(of: task) { SystemActions.moveToTrash(path) }
            change(id) { $0.completedBytes = 0; $0.gid = nil }
            resume(id)
        }
    }

    private func partialFiles(of task: DownloadTask) -> [String] {
        guard let output = task.outputPath?.expandedPath, output.hasPrefix("/") else { return [] }
        return [output, output + ".aria2"].filter(FileManager.default.fileExists)
    }

    /// `trashingFiles` moves the download itself to the Trash too. Unfinished parts always go there.
    public func remove(_ ids: [UUID], trashingFiles: Bool) {
        let removed = tasks.filter { ids.contains($0.id) }
        tasks.removeAll { ids.contains($0.id) }
        ids.forEach { logs[$0] = nil; overrides.remove($0); unsaved.remove($0) }
        updateTotals()
        Task {
            for task in removed {
                await halt(task)
                if trashingFiles || !task.status.hasFinished { for path in partialFiles(of: task) { SystemActions.moveToTrash(path) } }
                if let copy = task.torrentCopy, !tasks.contains(where: { $0.torrentCopy == copy }) { try? FileManager.default.removeItem(at: support.torrents.appending(path: copy)) }
                if task.options.needsPassword { secrets.setSecret(nil, for: task.secretAccount) }
            }
            try? await database?.delete(ids)
        }
        pump()
    }

    public func removeCompleted() { remove(tasks.filter { $0.status == .completed }.map(\.id), trashingFiles: false) }

    public func setTags(_ tags: [UUID], for id: UUID) {
        change(id) { $0.tags = tags; $0.hasAutomaticTags = false }
        if let task = self[id], task.status.hasFinished { syncFinderTags(task) }
    }

    public func tagRemoved(_ id: UUID) { for task in tasks where task.tags.contains(id) { change(task.id) { $0.tags.removeAll { $0 == id } } } }

    public func choose(files: [TorrentFile], for id: UUID) {
        guard let task = self[id], files.contains(where: \.selected) else { return }
        change(id) {
            $0.files = files
            $0.totalBytes = files.filter(\.selected).reduce(0) { $0 + $1.length }
        }
        Task {
            if let gid = task.gid, let client = await daemon.client { try? await client.set(["select-file": Aria2Options.selection(files) ?? "1-\(files.count)"], for: gid) }
            if task.awaitsFileChoice { resume(id) }
        }
    }

    public func setPassword(user: String, password: String, for id: UUID) {
        change(id) { $0.options.user = user }
        if let task = self[id] { secrets.setSecret(password, for: task.secretAccount) }
        Task {
            // aria2 keeps the old login with the old download.
            if let gid = self[id]?.gid, let client = await daemon.client { await client.forget(gid) }
            resume(id)
        }
    }

    public func move(_ id: UUID, toFolder folder: String) {
        change(id) { $0.folder = folder.abbreviatedPath; if let output = $0.outputPath { $0.outputPath = (output as NSString).lastPathComponent }; $0.completedBytes = 0 }
        Task {
            if let gid = self[id]?.gid, let client = await daemon.client { await client.forget(gid) }
            resume(id)
        }
    }

    public func setCookies(_ browser: CookieBrowser, for id: UUID) {
        change(id) { $0.media?.cookies = browser }
        resume(id)
    }

    // MARK: Deciding what runs

    /// Starts and holds downloads to match the limits and the schedule.
    private func pump() {
        guard !isStopping else { return }
        let state = scheduleState ?? .active
        let queue = tasks.sorted { $0.addedAt < $1.addedAt }

        var running = queue.filter(\.status.isDownloading)
        for task in running where !state.allowsDownloads && !overrides.contains(task.id) { hold(task.id, .waiting) }
        running.removeAll { !state.allowsDownloads && !overrides.contains($0.id) }
        // Merging is nearly done and costs no bandwidth, so it is left alone.
        while running.count > value.general.maxDownloads, let last = running.lastIndex(where: { $0.status == .downloading }) { hold(running.remove(at: last).id, .waiting) }
        var room = value.general.maxDownloads - running.count
        for task in queue where task.status == .waiting && room > 0 && (state.allowsDownloads || overrides.contains(task.id)) {
            // Without its engine a download waits instead of failing, unless the engine is missing.
            if task.kind != .media, engineState == .starting { continue }
            if task.kind != .media, engineState == .missing { fail(task.id, TransferIssue(.aria2Missing)); continue }
            if task.kind != .media, case .failed = engineState { fail(task.id, TransferIssue(.engineStopped)); continue }
            if task.kind == .media, isCheckingEngines { continue }
            if task.kind == .media, ytDlp == nil { fail(task.id, TransferIssue(.ytDlpMissing)); continue }
            change(task.id) { $0.status = .downloading; $0.issue = nil }
            settle(task.id)
            room -= 1
        }

        let seeds = queue.filter { $0.status == .seeding }
        var seedRoom = state.allowsSeeding ? value.general.maxUploads : 0
        for task in seeds { if seedRoom > 0 { seedRoom -= 1 } else { hold(task.id, .seedWaiting) } }
        if engineState == .running { for task in queue where task.status == .seedWaiting && seedRoom > 0 { change(task.id) { $0.status = .seeding }; settle(task.id); seedRoom -= 1 } }
        updateTotals()
    }

    private func hold(_ id: UUID, _ status: TaskStatus) {
        change(id) { $0.status = status }
        settle(id)
    }

    private func updateTotals() {
        for task in tasks where !task.status.isRunning && (task.downloadSpeed != 0 || task.uploadSpeed != 0) { change(task.id) { $0.downloadSpeed = 0; $0.uploadSpeed = 0; $0.connections = 0 } }
        let down = tasks.reduce(0) { $0 + $1.downloadSpeed }, up = tasks.reduce(0) { $0 + $1.uploadSpeed }
        if down != downloadSpeed { downloadSpeed = down }
        if up != uploadSpeed { uploadSpeed = up }
        let isBusy = tasks.contains(where: \.status.isDownloading)
        if isBusy, awake == nil { awake = ProcessInfo.processInfo.beginActivity(options: [.idleSystemSleepDisabled, .suddenTerminationDisabled], reason: "Downloading") }
        else if !isBusy, let token = awake { ProcessInfo.processInfo.endActivity(token); awake = nil }
    }

    /// Brings the engine in line with the status of a download. One at a time for each, so that a
    /// quick pause and resume cannot overtake each other.
    private func settle(_ id: UUID) {
        dirty.insert(id)
        guard reconciling.insert(id).inserted else { return }
        Task {
            while dirty.remove(id) != nil { if let task = self[id] { await bring(task) } }
            reconciling.remove(id)
        }
    }

    private func bring(_ task: DownloadTask) async {
        if task.kind == .media {
            if task.status.isDownloading { startMedia(task) } else { interrupt(task.id) }
            return
        }
        guard let client = await daemon.client else { return }
        do {
            var gid = task.gid ?? RandomToken.gid()
            let known = try await client.status(gid)
            guard task.status.isRunning else {
                guard let known else { return }
                if task.status == .completed || task.status == .failed { await client.forget(gid) }
                else if known.status == "active" || known.status == "waiting" { try await client.pause(gid) }
                return
            }
            switch known?.status {
            case "active", "waiting": return searchMetadata(task.id)
            case "paused": searchMetadata(task.id); return try await client.resume(gid)
            case nil: break
            default: await client.forget(gid); gid = RandomToken.gid()
            }
            var fresh = task
            fresh.gid = gid
            let options = Aria2Options.task(fresh, settings: value, password: task.options.needsPassword ? secrets.secret(for: task.secretAccount) : nil)
            try FileManager.default.createDirectory(atPath: task.folder.expandedPath, withIntermediateDirectories: true)
            change(task.id) { $0.gid = gid }
            if task.kind == .torrent { await registerTrackers(task) }
            if let copy = task.torrentCopy, let data = try? Data(contentsOf: support.torrents.appending(path: copy)) { _ = try await client.addTorrent(data, options) }
            else { _ = try await client.addURI(task.source, options); if task.kind == .torrent { searchMetadata(task.id) } }
            log(task.id, "aria2 \(gid) added: \(task.source)")
        } catch let error as Aria2Error { fail(task.id, .aria2(code: error.message.contains("InfoHash") ? 12 : error.code, message: error.message)) }
        catch let error as CocoaError { fail(task.id, TransferIssue(.cannotWrite, detail: redactor(error.localizedDescription))) }
        // The connection to aria2c is gone; `daemonExited` puts its downloads back in the queue.
        catch { log(task.id, error.localizedDescription) }
    }

    private func halt(_ task: DownloadTask) async {
        if let run = media[task.id] { interrupt(task.id); _ = await run.process.waitUntilExit() }
        if let gid = task.gid, let client = await daemon.client { await client.forget(gid) }
    }

    private func fail(_ id: UUID, _ issue: TransferIssue) {
        guard let task = self[id], task.status != .failed else { return }
        if !issue.detail.isEmpty { log(id, issue.detail) }
        // A dropped connection is tried again twice before anyone is bothered.
        if issue.isTransient, task.retries < 2, task.status.isDownloading {
            change(id) { $0.retries += 1; $0.status = .waiting }
            settle(id)
            Task { try? await Task.sleep(for: .seconds(5)); pump() }
            return
        }
        change(id) { $0.status = .failed; $0.issue = issue; $0.downloadSpeed = 0; $0.uploadSpeed = 0 }
        if let task = self[id] { onEvent(.failed(task)) }
        pump()
        checkAllFinished()
    }

    // MARK: aria2 progress

    private func poll() async {
        guard tasks.contains(where: { $0.kind != .media && $0.status.isRunning }), let client = await daemon.client, let all = try? await client.all() else { return updateTotals() }
        let byGID = Dictionary(all.map { ($0.gid, $0) }) { first, _ in first }
        for task in tasks where task.kind != .media && task.status.isRunning && !reconciling.contains(task.id) {
            if let gid = task.gid, let status = byGID[gid] { await update(task, status, byGID) }
        }
        updateTotals()
    }

    private func update(_ task: DownloadTask, _ status: Aria2Status, _ all: [String: Aria2Status]) async {
        let id = task.id
        func number(_ text: String?) -> Int64 { text.flatMap { Int64($0) } ?? 0 }
        if status.status == "complete", let next = status.followedBy?.first { return await follow(task, next, all[next]) }
        if status.status == "error" {
            return fail(id, .aria2(code: Int(status.errorCode ?? "") ?? 1, message: status.errorMessage ?? ""))
        }
        let isMetadata = status.files?.first?.path.hasPrefix("[METADATA]") == true || status.files?.first?.path.hasPrefix("[MEMORY]") == true
        change(id) {
            $0.downloadSpeed = number(status.downloadSpeed)
            $0.uploadSpeed = number(status.uploadSpeed)
            $0.connections = Int(number(status.connections))
            $0.seeders = Int(number(status.numSeeders))
            if let hash = status.infoHash { $0.infoHash = hash }
            guard !isMetadata else { return }
            // The size is unknown right after a restart.
            if number(status.totalLength) > 0 {
                $0.totalBytes = number(status.totalLength)
                $0.completedBytes = number(status.completedLength)
            }
            $0.uploadedBytes = max($0.uploadedBytes, number(status.uploadLength))
            if task.kind == .torrent {
                $0.files = status.torrentFiles
                if let name = status.bittorrent?.info?.name, !name.isEmpty { $0.name = name.safeFileName; $0.outputPath = ($0.folder as NSString).appendingPathComponent(name) }
            } else if let path = status.files?.first?.path, path.hasPrefix("/") {
                $0.name = (path as NSString).lastPathComponent
                $0.outputPath = path.abbreviatedPath
            }
        }
        retag(id, was: task.subject)
        if status.status == "complete" || (status.status == "active" && status.seeder == "true" && task.status != .seeding) { finish(id, isSeeding: status.status == "active") }
    }

    /// A magnet link or .torrent address has become the download it describes.
    private func follow(_ task: DownloadTask, _ next: String, _ status: Aria2Status?) async {
        guard let client = await daemon.client else { return }
        var status = status
        if status == nil { status = try? await client.status(next) }
        // Haulen can have found the contents itself in the meantime.
        guard let status, self[task.id]?.gid == task.gid else { return }
        let isPaused = status.status == "paused"
        change(task.id) {
            $0.gid = next
            $0.infoHash = status.infoHash ?? $0.infoHash
            $0.files = status.torrentFiles
            if let name = status.bittorrent?.info?.name { $0.name = name.safeFileName }
            $0.totalBytes = status.totalLength.flatMap { Int64($0) } ?? 0
        }
        // aria2 saves the metadata next to the download; it belongs with Haulen's own files.
        if let hash = status.infoHash {
            let file = URL(filePath: task.folder.expandedPath).appending(path: hash + ".torrent")
            if let data = try? Data(contentsOf: file), TorrentInfo(data: data)?.infoHash == hash {
                change(task.id) { keepTorrent(data, for: &$0) }
                try? FileManager.default.removeItem(at: file)
            } else if task.source.lowercased().hasPrefix("http"), let url = URL(string: task.source),
                      let (data, _) = try? await webSession().data(for: URLRequest(url: url, timeoutInterval: 15)), TorrentInfo(data: data)?.infoHash == hash {
                // aria2 keeps a downloaded .torrent file in memory only.
                change(task.id) { keepTorrent(data, for: &$0) }
            }
        }
        if let task = self[task.id] { await registerTrackers(task) }
        retag(task.id, was: task.subject)
        log(task.id, "metadata complete: \(status.files?.count ?? 0) files")
        if isPaused, (status.files?.count ?? 0) > 1 {
            change(task.id) { $0.status = .paused; $0.awaitsFileChoice = true }
            if let task = self[task.id] { onEvent(.needsFileChoice(task)) }
            pump()
        } else if isPaused { try? await client.resume(next) }
    }

    /// The real name can say more than the address did.
    private func retag(_ id: UUID, was old: TagSubject) {
        guard let task = self[id], task.hasAutomaticTags, task.subject != old else { return }
        let tags = value.tags.matching(task.subject)
        if tags != task.tags { change(id) { $0.tags = tags } }
    }

    // MARK: yt-dlp progress

    private func startMedia(_ task: DownloadTask) {
        guard media[task.id] == nil, let ytDlp else { return }
        let id = task.id, engines = value.normalized.engines
        do {
            try FileManager.default.createDirectory(atPath: task.folder.expandedPath, withIntermediateDirectories: true)
            let (events, feed) = AsyncStream.makeStream(of: MediaEvent.self)
            let process = try ytDlp.download(task, connections: task.options.connections ?? engines.connections, retries: engines.maxTries, limit: mediaShare) { feed.yield($0) }
            media[id] = MediaRun(process: process, progress: MediaProgress(estimate: task.totalBytes))
            log(id, "yt-dlp started: \(task.source)")
            Task {
                for await event in events { mediaEvent(id, event) }
            }
            Task {
                let status = await process.waitUntilExit()
                feed.finish()
                // The last events are still on their way through the stream.
                await Task.yield()
                try? await Task.sleep(for: .milliseconds(50))
                mediaEnded(id, status)
            }
            Task { await applyLimits() }
        } catch { fail(id, TransferIssue(.cannotWrite, detail: redactor(error.localizedDescription))) }
    }

    private func interrupt(_ id: UUID) {
        media[id]?.wasStopped = true
        media[id]?.process.stop()
    }

    private func mediaEvent(_ id: UUID, _ event: MediaEvent) {
        guard media[id] != nil else { return }
        media[id]?.progress.apply(event)
        let progress = media[id]?.progress
        switch event {
        case .progress(_, _, let speed, _):
            change(id) {
                guard $0.status.isDownloading else { return }
                $0.status = .downloading
                $0.downloadSpeed = speed
                $0.completedBytes = max($0.completedBytes, progress?.done ?? 0)
                $0.totalBytes = progress?.total ?? 0
            }
        case .fileFinished: change(id) { $0.completedBytes = progress?.done ?? 0; $0.downloadSpeed = 0 }
        // MoveFiles runs before and after every download and says nothing.
        case .processing(let step): if step != "MoveFiles" { change(id) { if $0.status == .downloading { $0.status = .processing; $0.downloadSpeed = 0 } }; log(id, "step: \(step)") }
        case .output(let path): media[id]?.output = path
        case .log(let line):
            if line.contains("ERROR") { media[id]?.errors.append(line) }
            log(id, line)
        }
    }

    private func mediaEnded(_ id: UUID, _ status: Int32) {
        guard let run = media.removeValue(forKey: id), let task = self[id] else { return }
        if let output = run.output, status == 0 {
            let size = (try? FileManager.default.attributesOfItem(atPath: output)[.size] as? Int64) ?? run.progress.done
            change(id) { $0.name = (output as NSString).lastPathComponent; $0.outputPath = output.abbreviatedPath; $0.totalBytes = size; $0.completedBytes = size }
            retag(id, was: task.subject)
            return finish(id, isSeeding: false)
        }
        guard !isStopping, task.status.isDownloading else { return }
        // Interrupted for a new speed limit, or resumed right after a pause.
        if run.wasStopped { change(id) { $0.status = .downloading }; return settle(id) }
        fail(id, .ytDlp(run.errors.isEmpty ? (logs[id]?.suffix(3).joined(separator: "\n") ?? "") : run.errors.joined(separator: "\n")))
    }

    // MARK: Finishing

    private func finish(_ id: UUID, isSeeding: Bool) {
        guard let task = self[id] else { return }
        let isNew = !task.status.hasFinished
        change(id) {
            $0.status = isSeeding ? .seeding : .completed
            $0.completedAt = $0.completedAt ?? Date()
            $0.downloadSpeed = 0
            $0.issue = nil
        }
        if !isSeeding { settle(id) }
        if isNew, let task = self[id] {
            log(id, "completed")
            finishedSomething = true
            syncFinderTags(task)
            if let path = task.primaryFile, FileKind.musicAppAccepts(path), value.tags.contains(where: { task.tags.contains($0.id) && $0.addsToMusic }) {
                Task { if await !SystemActions.addToMusic(path) { onEvent(.musicFailed(task)) } }
            }
            onEvent(.completed(task))
        }
        Task { await save() }
        pump()
        if isNew { checkAllFinished() }
    }

    private func syncFinderTags(_ task: DownloadTask) {
        guard value.syncsFinderTags, let path = task.primaryFile else { return }
        SystemActions.addFinderTags(value.tags.filter { task.tags.contains($0.id) }.map(finderName), to: path)
    }

    /// How a built-in tag is called in the current language. Set by the app.
    @ObservationIgnored public var finderName: (DownloadTag) -> String = \.name

    private func checkAllFinished() {
        guard finishedSomething, !tasks.contains(where: { $0.status.isDownloading || $0.status == .waiting }) else { return }
        finishedSomething = false
        switch value.general.whenFinished {
        case .nothing: break
        case .notify: onEvent(.allFinished)
        case .quit, .sleep: schedule(value.general.whenFinished)
        }
    }

    private func schedule(_ action: CompletionAction) {
        actionTimer?.cancel()
        pendingAction = PendingAction(action: action, date: Date().addingTimeInterval(30))
        actionTimer = Task {
            try? await Task.sleep(for: .seconds(30))
            guard !Task.isCancelled else { return }
            pendingAction = nil
            if action == .quit { NSApp.terminate(nil) } else { await SystemActions.sleepMac() }
        }
    }

    public func cancelPendingAction() {
        actionTimer?.cancel()
        pendingAction = nil
    }

    // MARK: Port

    public func randomizePort() { settings.value.torrents.port = LocalPort.random() }

    public func mapPort() async {
        portMapping = .working
        portMapping = await mapper.map(port: torrentPort, natPMP: value.torrents.usesNATPMP, upnp: value.torrents.usesUPnP)
        await checkPort()
    }

    public func checkPort() async {
        portState = .checking
        portState = await PortState.check(port: torrentPort, torrentsRunning: tasks.contains { $0.kind == .torrent && $0.status.isRunning }, mapping: portMapping)
    }

    // MARK: Details for the inspector

    public func pieces(_ id: UUID) async -> Aria2Pieces? {
        guard let gid = self[id]?.gid, let client = await daemon.client else { return nil }
        return try? await client.pieces(gid)
    }

    public func peers(_ id: UUID) async -> [Aria2Peer] {
        guard let task = self[id], task.kind == .torrent, task.status.isRunning, let gid = task.gid, let client = await daemon.client else { return [] }
        return (try? await client.peers(gid)) ?? []
    }

    // MARK: Trackers

    /// Adds the trackers of the list the user entered. Returns how many there are now.
    public func refreshTrackers() async throws -> Int {
        guard let url = URL(string: value.torrents.trackerListURL), ["http", "https"].contains(url.scheme) else { throw TransferIssue(.unsupportedAddress) }
        let (data, response) = try await webSession().data(for: URLRequest(url: url, timeoutInterval: 20))
        guard (response as? HTTPURLResponse)?.statusCode == 200, data.count < 1_000_000 else { throw TransferIssue(.serverError) }
        let list = Aria2Options.trackers(value.torrents.trackers + "\n" + String(decoding: data, as: UTF8.self))
        settings.value.torrents.trackers = list.prefix(200).joined(separator: "\n")
        return min(200, list.count)
    }
}
