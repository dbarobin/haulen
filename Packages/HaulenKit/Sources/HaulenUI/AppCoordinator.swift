import AppKit
import HaulenCore
import HaulenEngine
import Observation
import QuickLookUI
import SwiftUI
import UserNotifications

/// Owns the windows, the menu bar item, the Dock tile and everything macOS sends to the app.
@MainActor
public final class AppCoordinator: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private var model: AppModel!
    private var mainWindow: MainWindow?
    private var settingsWindow: NSWindow?
    private var statusItem: NSStatusItem?
    private var popover: NSPopover?
    private var popoverClosed = Date.distantPast
    private var basket: NSPanel?
    private var clipboard: ClipboardMonitor?
    private let notifications = Notifications()
    /// Links that arrive before the downloads have been loaded.
    private var early: [URL] = []
    private var isReady = false
    private var isTerminating = false

    public func applicationWillFinishLaunching(_ notification: Notification) {
        NSAppleEventManager.shared().setEventHandler(self, andSelector: #selector(openAddress(_:reply:)), forEventClass: AEEventClass(kInternetEventClass), andEventID: AEEventID(kAEGetURL))
    }

    public func applicationDidFinishLaunching(_ notification: Notification) {
        #if DEBUG
        if let index = CommandLine.arguments.firstIndex(of: "--snapshots"), CommandLine.arguments.count > index + 1 {
            Task { await Snapshots.write(to: URL(filePath: CommandLine.arguments[index + 1])); exit(0) }
            return
        }
        #endif
        let settings = SettingsStore(), support = SupportFolder()
        try? support.create()
        L10n.shared.use(settings.value.general.language)
        // Without its database Haulen still works, but forgets the list when it quits.
        let database = try? TaskDatabase(url: support.database)
        let center = TransferCenter(settings: settings, secrets: Keychain(), support: support, database: database)
        let model = AppModel(settings: settings, center: center)
        self.model = model
        model.openMain = { [weak self] in self?.showMain() }
        model.openSettings = { [weak self] in self?.showSettings($0) }
        model.preview = { [weak self] in self?.togglePreview() }
        model.applyAppearance()
        NSApp.mainMenu = MainMenu.make(self)
        clipboard = ClipboardMonitor { [weak model] in model?.accept($0, from: .outside) }
        center.onEvent = { [weak self] event in
            self?.model.handle(event)
            self?.notifications.post(event)
        }
        notifications.onOpen = { [weak self] id in self?.showMain(); self?.model.selection = [id]; self?.model.showsInspector = true }
        settings.onChange { [weak self] old, new in self?.settingsChanged(old, new) }
        // By default an open sheet, such as the welcome screen, stops the app from quitting and the Mac from shutting down.
        NotificationCenter.default.addObserver(self, selector: #selector(sheetOpens(_:)), name: NSWindow.willBeginSheetNotification, object: nil)
        followProgress()
        applyCompanions()
        showMain()
        if !settings.value.general.hasFinishedOnboarding { model.sheet = .onboarding }
        Task {
            await center.start {
                isReady = true
                open(early)
                early = []
            }
            if database == nil { model.show(tr("toast.noDatabase"), symbol: "externaldrive.badge.exclamationmark", isWarning: true) }
        }
    }

    // MARK: Quitting

    @objc private func sheetOpens(_ notification: Notification) {
        let window = notification.object as? NSWindow
        // The sheet is attached right after this notification.
        DispatchQueue.main.async { window?.sheets.forEach { $0.preventsApplicationTerminationWhenModal = false } }
    }

    public func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let model, !isTerminating else { return .terminateNow }
        isTerminating = true
        // This takes a few seconds, which nobody needs to watch.
        model.sheet = nil
        NSApp.windows.forEach { $0.orderOut(nil) }
        // aria2c saves its session and yt-dlp finishes writing before the app goes away.
        Task { await model.center.stop(); sender.reply(toApplicationShouldTerminate: true) }
        return .terminateLater
    }

    public func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
    public func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool { true }
    public func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool { showMain(); return false }

    // MARK: Links from outside

    @objc private func openAddress(_ event: NSAppleEventDescriptor, reply: NSAppleEventDescriptor) {
        if let text = event.paramDescriptor(forKeyword: keyDirectObject)?.stringValue, let url = URL(string: text) { open([url]) }
    }

    public func application(_ application: NSApplication, open urls: [URL]) { open(urls) }

    private func open(_ urls: [URL]) {
        guard isReady else { return early += urls }
        for url in urls {
            if url.isFileURL { if let link = InputRecognizer.link(url.path(percentEncoded: false)) { model.accept([link], from: .outside) } }
            else if url.scheme?.lowercased() == "haulen" {
                let links = HaulenURL.links(in: url)
                if !model.settings.value.general.acceptsBrowserLinks { showMain(); model.show(tr("toast.captureOff"), symbol: "safari", isWarning: true) }
                else if links.isEmpty { showMain() } else { model.accept(links, from: .outside) }
            } else { model.accept(url.absoluteString, from: .outside) }
        }
    }

    // MARK: Windows

    private func showMain() {
        if mainWindow == nil {
            let window = MainWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 660), styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: true)
            window.title = "Haulen"
            window.titleVisibility = .hidden
            window.titlebarAppearsTransparent = true
            // An empty toolbar gives the title bar the height of the omnibox.
            window.toolbar = NSToolbar(identifier: "Main")
            window.toolbarStyle = .unified
            window.titlebarSeparatorStyle = .none
            window.isReleasedWhenClosed = false
            window.minSize = NSSize(width: 760, height: 480)
            window.previewItems = { [weak self] in self?.previewItems ?? [] }
            window.contentView = NSHostingView(rootView: MainView(model: model))
            window.center()
            window.setFrameAutosaveName("Main")
            mainWindow = window
        }
        NSApp.activate(ignoringOtherApps: true)
        mainWindow?.makeKeyAndOrderFront(nil)
    }

    private func showSettings(_ page: SettingsPage) {
        model.settingsPage = page
        if settingsWindow == nil {
            let window = NSWindow(contentRect: NSRect(origin: .zero, size: SettingsView.size), styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: true)
            window.titleVisibility = .hidden
            window.titlebarAppearsTransparent = true
            window.isReleasedWhenClosed = false
            window.minSize = NSSize(width: SettingsView.size.width, height: 480)
            window.contentView = NSHostingView(rootView: SettingsView(model: model))
            window.center()
            settingsWindow = window
        }
        settingsWindow?.title = tr("main.settings")
        NSApp.activate(ignoringOtherApps: true)
        settingsWindow?.makeKeyAndOrderFront(nil)
    }

    // MARK: Settings

    private func settingsChanged(_ old: HaulenCore.Settings, _ new: HaulenCore.Settings) {
        if old.general.language != new.general.language {
            L10n.shared.use(new.general.language)
            NSApp.mainMenu = MainMenu.make(self)
            settingsWindow?.title = tr("main.settings")
        }
        if old.general.appearance != new.general.appearance { model.applyAppearance() }
        if old.general != new.general { applyCompanions() }
    }

    private func applyCompanions() {
        let general = model.settings.value.general
        clipboard?.isRunning = general.watchesClipboard
        if general.showsMenuBar, statusItem == nil {
            let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
            item.autosaveName = "Haulen"
            item.button?.image = Self.menuBarImage
            item.button?.setAccessibilityLabel("Haulen")
            item.button?.target = self
            item.button?.action = #selector(togglePopover)
            statusItem = item
        } else if !general.showsMenuBar, let item = statusItem {
            NSStatusBar.system.removeStatusItem(item)
            statusItem = nil
        }
        if general.showsBasket { showBasket() } else { basket?.orderOut(nil); basket = nil }
    }

    /// The mark of the app icon: a line hauled in over a wave.
    static let menuBarImage: NSImage = {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: true) { _ in
            NSColor.black.setStroke()
            let path = NSBezierPath()
            path.move(to: NSPoint(x: 9, y: 2)); path.line(to: NSPoint(x: 9, y: 10.5))
            path.move(to: NSPoint(x: 5.6, y: 7.4)); path.line(to: NSPoint(x: 9, y: 10.8)); path.line(to: NSPoint(x: 12.4, y: 7.4))
            path.move(to: NSPoint(x: 2.2, y: 11.2)); path.curve(to: NSPoint(x: 15.8, y: 11.2), controlPoint1: NSPoint(x: 3.4, y: 17.4), controlPoint2: NSPoint(x: 14.6, y: 17.4))
            path.lineWidth = 1.7
            path.lineCapStyle = .round
            path.lineJoinStyle = .round
            path.stroke()
            return true
        }
        image.isTemplate = true
        return image
    }()

    @objc private func togglePopover() {
        if let popover, popover.isShown { return popover.performClose(nil) }
        // The click that closes the popover must not open it again.
        guard let button = statusItem?.button, popoverClosed.timeIntervalSinceNow < -0.2 else { return }
        let popover = NSPopover()
        popover.behavior = .transient
        popover.delegate = self
        let content = NSHostingController(rootView: MenuBarView(model: model) { [weak self] in self?.popover?.performClose(nil) })
        content.sizingOptions = .preferredContentSize
        popover.contentViewController = content
        self.popover = popover
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        popover.contentViewController?.view.window?.makeKey()
    }

    private func showBasket() {
        guard basket == nil else { return }
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 96, height: 96), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = .floating
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isMovableByWindowBackground = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.contentView = NSHostingView(rootView: BasketView(model: model))
        if !panel.setFrameUsingName("Basket"), let screen = NSScreen.main?.visibleFrame { panel.setFrameOrigin(NSPoint(x: screen.maxX - 120, y: screen.minY + 120)) }
        panel.setFrameAutosaveName("Basket")
        panel.orderFrontRegardless()
        basket = panel
    }

    // MARK: Dock

    private func followProgress() {
        withObservationTracking {
            let running = model.center.tasks.filter(\.status.isDownloading)
            let total = running.reduce(0) { $0 + $1.totalBytes }, done = running.reduce(0) { $0 + min($1.completedBytes, $1.totalBytes) }
            DockTile.update(count: running.count, fraction: total > 0 ? Double(done) / Double(total) : 0)
        } onChange: { [weak self] in
            Task { @MainActor in
                // At most twice a second.
                try? await Task.sleep(for: .milliseconds(500))
                self?.followProgress()
            }
        }
    }

    // MARK: Quick Look

    private var previewItems: [URL] {
        model.visibleTasks.filter { model.selection.contains($0.id) && $0.status.hasFinished }.compactMap(\.primaryFile).filter(FileManager.default.fileExists).map { URL(filePath: $0) }
    }

    private func togglePreview() {
        guard let panel = QLPreviewPanel.shared() else { return }
        if panel.isVisible { panel.orderOut(nil) } else if !previewItems.isEmpty { mainWindow?.makeFirstResponder(mainWindow?.contentView); panel.makeKeyAndOrderFront(nil) }
        else if !model.selection.isEmpty { model.show(tr("toast.previewLater"), symbol: "eye") }
    }

    // MARK: Menu commands

    @objc func newDownload() { model.present(.newTask(Draft())) }
    @objc func focusOmnibox() { showMain(); model.focusOmnibox += 1 }
    @objc func openTorrent() { if let url = Panels.file(extensions: ["torrent"]) { showMain(); model.accept(url.path(percentEncoded: false)) } }
    @objc func openSettings() { showSettings(model.settingsPage) }
    @objc func openAbout() { showSettings(.about) }
    @objc func openMain() { showMain() }
    @objc func pauseAll() { model.center.pauseAll() }
    @objc func resumeAll() { model.center.resumeAll() }
    @objc func removeCompleted() { model.center.removeCompleted() }
    @objc func toggleTags() { withAnimation(Theme.spring) { model.showsTags.toggle() } }
    @objc func toggleInspector() { withAnimation(Theme.spring) { model.showsInspector.toggle() } }
    @objc func openDonation() { showSettings(.donation) }
    @objc func openRepository() { NSWorkspace.shared.open(Links.repository) }
}

extension AppCoordinator: NSPopoverDelegate {
    public func popoverDidClose(_ notification: Notification) { popoverClosed = Date(); popover = nil }
}

/// Answers for the Quick Look panel, which asks the key window.
final class MainWindow: NSWindow, QLPreviewPanelDataSource {
    var previewItems: () -> [URL] = { [] }
    private var shown: [URL] = []
    override nonisolated func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool { true }
    override nonisolated func beginPreviewPanelControl(_ panel: QLPreviewPanel!) { MainActor.assumeIsolated { shown = previewItems(); QLPreviewPanel.shared().dataSource = self } }
    override nonisolated func endPreviewPanelControl(_ panel: QLPreviewPanel!) { MainActor.assumeIsolated { QLPreviewPanel.shared().dataSource = nil } }
    nonisolated func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int { MainActor.assumeIsolated { shown.count } }
    nonisolated func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> (any QLPreviewItem)! { MainActor.assumeIsolated { shown[index] as NSURL } }
}

/// A progress bar and a count on the Dock icon. The system's own badge would be red.
@MainActor
enum DockTile {
    private static var last: (Int, Int) = (0, 0)

    static func update(count: Int, fraction: Double) {
        let state = (count, Int(fraction * 100))
        guard state != last else { return }
        last = state
        let tile = NSApp.dockTile
        tile.contentView = count > 0 ? NSHostingView(rootView: DockIcon(count: count, fraction: fraction)) : nil
        tile.display()
    }

    private struct DockIcon: View {
        let count: Int
        let fraction: Double
        var body: some View {
            Image(nsImage: NSApp.applicationIconImage).resizable()
                .overlay(alignment: .bottom) {
                    Capsule().fill(Theme.Tokens.background.color).frame(width: 94, height: 13).overlay(alignment: .leading) { Capsule().fill(Theme.download).frame(width: max(9, 90 * fraction), height: 9).padding(.leading, 2) }.padding(.bottom, 14)
                }
                .overlay(alignment: .topTrailing) { Text(verbatim: "\(count)").font(.system(size: 21, weight: .semibold)).monospacedDigit().foregroundStyle(Theme.onBrand).padding(.horizontal, 9).frame(minWidth: 34, minHeight: 34).background(Theme.brand, in: Capsule()) }
                .frame(width: 128, height: 128)
        }
    }
}

@MainActor
final class Notifications: NSObject, UNUserNotificationCenterDelegate {
    var onOpen: (UUID) -> Void = { _ in }
    // Tests and tools have no bundle, and the center raises an exception without one.
    private let center = Bundle.main.bundleIdentifier == nil ? nil : UNUserNotificationCenter.current()
    private var hasAsked = false

    override init() {
        super.init()
        center?.delegate = self
    }

    func post(_ event: TransferEvent) {
        switch event {
        case .failed(let task): send(tr("notify.failed"), task.name + "\n" + tr("issue.\(task.issue?.code.rawValue ?? "unknown")"), id: task.id)
        case .needsFileChoice(let task): send(tr("files.title"), task.name, id: task.id)
        case .allFinished: send(tr("notify.finished"), tr("notify.finished.text"), id: nil)
        case .engineUpdate(let kind, let version): send(tr("notify.update"), "\(kind.executable) \(version)", id: nil)
        case .completed, .musicFailed: break
        }
    }

    private func send(_ title: String, _ body: String, id: UUID?) {
        guard let center else { return }
        Task {
            if !hasAsked { hasAsked = true; _ = try? await center.requestAuthorization(options: [.alert, .sound]) }
            let content = UNMutableNotificationContent()
            content.title = title
            content.body = body
            if let id { content.userInfo = ["task": id.uuidString] }
            try? await center.add(UNNotificationRequest(identifier: id?.uuidString ?? UUID().uuidString, content: content, trigger: nil))
        }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions { [.banner, .list] }
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let id = (response.notification.request.content.userInfo["task"] as? String).flatMap(UUID.init(uuidString:))
        await MainActor.run { if let id { onOpen(id) } }
    }
}

@MainActor
enum MainMenu {
    static func make(_ target: AppCoordinator) -> NSMenu {
        let menu = NSMenu()
        func add(_ title: String, _ items: [NSMenuItem]) {
            let submenu = NSMenu(title: title), item = NSMenuItem()
            items.forEach(submenu.addItem)
            item.submenu = submenu
            menu.addItem(item)
            if title == tr("menu.window") { NSApp.windowsMenu = submenu }
        }
        func own(_ key: String, _ action: Selector, _ equivalent: String = "", _ modifiers: NSEvent.ModifierFlags = .command) -> NSMenuItem {
            let item = NSMenuItem(title: tr(key), action: action, keyEquivalent: equivalent)
            item.target = target
            item.keyEquivalentModifierMask = modifiers
            return item
        }
        func system(_ key: String, _ action: Selector, _ equivalent: String = "", _ modifiers: NSEvent.ModifierFlags = .command) -> NSMenuItem {
            let item = NSMenuItem(title: tr(key), action: action, keyEquivalent: equivalent)
            item.keyEquivalentModifierMask = modifiers
            return item
        }
        add("Haulen", [own("menu.about", #selector(AppCoordinator.openAbout)), .separator(), own("menu.settings", #selector(AppCoordinator.openSettings), ","), .separator(),
                      system("menu.hide", #selector(NSApplication.hide(_:)), "h"), system("menu.hideOthers", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option]), .separator(),
                      system("menu.quit", #selector(NSApplication.terminate(_:)), "q")])
        add(tr("menu.file"), [own("menu.new", #selector(AppCoordinator.newDownload), "n"), own("menu.location", #selector(AppCoordinator.focusOmnibox), "l"), own("menu.torrent", #selector(AppCoordinator.openTorrent), "o"), .separator(),
                              own("menu.pauseAll", #selector(AppCoordinator.pauseAll), ".", [.command, .shift]), own("menu.resumeAll", #selector(AppCoordinator.resumeAll), "r", [.command, .shift]), own("menu.removeCompleted", #selector(AppCoordinator.removeCompleted)), .separator(),
                              system("menu.close", #selector(NSWindow.performClose(_:)), "w")])
        add(tr("menu.edit"), [system("menu.undo", Selector(("undo:")), "z"), system("menu.redo", Selector(("redo:")), "z", [.command, .shift]), .separator(), system("menu.cut", #selector(NSText.cut(_:)), "x"), system("menu.copy", #selector(NSText.copy(_:)), "c"),
                              system("menu.pasteText", #selector(NSText.paste(_:)), "v"), system("menu.selectAll", #selector(NSText.selectAll(_:)), "a")])
        add(tr("menu.view"), [own("menu.tags", #selector(AppCoordinator.toggleTags), "t", [.command, .option]), own("menu.inspector", #selector(AppCoordinator.toggleInspector), "i"), .separator(), system("menu.fullScreen", #selector(NSWindow.toggleFullScreen(_:)), "f", [.command, .control])])
        add(tr("menu.window"), [system("menu.minimize", #selector(NSWindow.performMiniaturize(_:)), "m"), system("menu.zoom", #selector(NSWindow.performZoom(_:))), .separator(), own("menu.main", #selector(AppCoordinator.openMain), "0")])
        add(tr("menu.help"), [own("about.repository", #selector(AppCoordinator.openRepository)), own("donate.title", #selector(AppCoordinator.openDonation))])
        return menu
    }
}
