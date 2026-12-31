import AppKit
import HaulenCore

/// Tells which app is in front and which are running, for Smart Speed.
@MainActor
public final class AppActivityMonitor {
    public private(set) var frontmost: String?
    public private(set) var running: Set<String> = []
    private var tokens: [any NSObjectProtocol] = []
    private let onChange: () -> Void

    public init(onChange: @escaping () -> Void) {
        self.onChange = onChange
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didActivateApplicationNotification, NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            tokens.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.refresh() } })
        }
        refresh(notifying: false)
    }

    private func refresh(notifying: Bool = true) {
        // Haulen's own menu bar popover must not count as leaving the browser.
        if let front = NSWorkspace.shared.frontmostApplication?.bundleIdentifier, front != Bundle.main.bundleIdentifier { frontmost = front }
        running = Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
        if notifying { onChange() }
    }
}

/// Watches the clipboard for links while the setting is on.
@MainActor
public final class ClipboardMonitor {
    private var timer: Timer?
    private var count = NSPasteboard.general.changeCount
    private let onLinks: ([RecognizedLink]) -> Void
    /// Text that Haulen put there itself.
    public static var ownText: String?

    public init(onLinks: @escaping ([RecognizedLink]) -> Void) { self.onLinks = onLinks }

    public var isRunning: Bool {
        get { timer != nil }
        set {
            guard newValue != isRunning else { return }
            timer?.invalidate()
            timer = nil
            guard newValue else { return }
            count = NSPasteboard.general.changeCount
            timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.check() } }
            timer?.tolerance = 0.5
        }
    }

    private func check() {
        let pasteboard = NSPasteboard.general
        guard pasteboard.changeCount != count else { return }
        count = pasteboard.changeCount
        // Password managers mark what they copy.
        let types = Set((pasteboard.types ?? []).map(\.rawValue))
        guard types.isDisjoint(with: ["org.nspasteboard.ConcealedType", "org.nspasteboard.TransientType"]),
              let text = pasteboard.string(forType: .string), text.utf8.count < 200_000, text != Self.ownText else { return }
        let links = Self.downloadable(text)
        if !links.isEmpty { onLinks(links) }
    }

    /// Only what is surely a download: an ordinary page address is copied all the time.
    public static func downloadable(_ text: String) -> [RecognizedLink] {
        guard case .links(let links) = InputRecognizer.recognize(text) else { return [] }
        return links.filter { $0.kind == .file || $0.kind == .magnet || $0.kind == .media }
    }
}
