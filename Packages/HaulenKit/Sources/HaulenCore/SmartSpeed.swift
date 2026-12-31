import Foundation

/// Bytes per second. Zero means no limit.
public struct SpeedLimits: Codable, Hashable, Sendable {
    public var download: Int64
    public var upload: Int64
    public init(download: Int64, upload: Int64) {
        self.download = max(0, download)
        self.upload = max(0, upload)
    }
    public static let unlimited = SpeedLimits(download: 0, upload: 0)
    public var isUnlimited: Bool { self == .unlimited }
}

public enum SpeedMode: String, Codable, CaseIterable, Sendable { case unlimited, preset, automatic }

public struct TriggerApp: Codable, Hashable, Sendable, Identifiable {
    public var bundleID: String
    public var name: String
    public var id: String { bundleID }
    public init(bundleID: String, name: String) {
        self.bundleID = bundleID
        self.name = name
    }
}

/// A daily period on some weekdays. One that ends before it starts runs past midnight
/// and belongs to the day it starts on.
public struct TimeWindow: Codable, Hashable, Sendable {
    public var isEnabled = false
    /// 0 is Sunday.
    public var weekdays: Set<Int> = []
    /// Minutes since midnight.
    public var start = 60
    public var end = 17 * 60 + 28

    public init(isEnabled: Bool = false, weekdays: Set<Int> = [], start: Int = 60, end: Int = 1048) {
        self.isEnabled = isEnabled
        self.weekdays = weekdays
        self.start = start
        self.end = end
    }

    public func contains(_ date: Date, calendar: Calendar = .current) -> Bool {
        guard isEnabled else { return false }
        let parts = calendar.dateComponents([.weekday, .hour, .minute], from: date)
        let today = (parts.weekday ?? 1) - 1, minute = (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
        if start < end { return weekdays.contains(today) && minute >= start && minute < end }
        // The same start and end is a whole day.
        return (weekdays.contains(today) && minute >= start) || (weekdays.contains((today + 6) % 7) && minute < end)
    }
}

public struct SmartSpeedSettings: Codable, Hashable, Sendable {
    public enum AppMatch: String, Codable, CaseIterable, Sendable { case frontmost, running }

    public var mode = SpeedMode.unlimited
    public var limits = SpeedLimits(download: 100_000, upload: 5_000)
    public var followsApps = false
    public var appMatch = AppMatch.frontmost
    public var apps = [
        TriggerApp(bundleID: "com.apple.Safari", name: "Safari"),
        TriggerApp(bundleID: "org.mozilla.firefox", name: "Firefox"),
        TriggerApp(bundleID: "com.operasoftware.Opera", name: "Opera"),
        TriggerApp(bundleID: "com.google.Chrome", name: "Google Chrome"),
    ]
    public var window = TimeWindow()

    public init() {}
}

public struct SpeedDecision: Equatable, Sendable {
    public enum Reason: Equatable, Sendable { case unlimited, preset, app(String), time }
    public let limits: SpeedLimits
    public let reason: Reason
    public init(limits: SpeedLimits, reason: Reason) {
        self.limits = limits
        self.reason = reason
    }

    public static func evaluate(_ settings: SmartSpeedSettings, at date: Date, frontmost: String?, running: Set<String>,
                                calendar: Calendar = .current) -> SpeedDecision {
        let none = SpeedDecision(limits: .unlimited, reason: .unlimited)
        switch settings.mode {
        case .unlimited: return none
        case .preset: return SpeedDecision(limits: settings.limits, reason: .preset)
        case .automatic:
            if settings.followsApps, let app = settings.apps.first(where: {
                settings.appMatch == .frontmost ? $0.bundleID == frontmost : running.contains($0.bundleID)
            }) { return SpeedDecision(limits: settings.limits, reason: .app(app.name)) }
            return settings.window.contains(date, calendar: calendar) ? SpeedDecision(limits: settings.limits, reason: .time) : none
        }
    }
}

/// Holds back changes caused by switching apps, so that ⌘Tab does not make the speed jump.
public struct SmartSpeedMachine: Sendable {
    public private(set) var applied = SpeedDecision(limits: .unlimited, reason: .unlimited)
    private var pending: (decision: SpeedDecision, since: Date)?
    private let engageDelay: TimeInterval
    private let releaseDelay: TimeInterval

    public init(engageDelay: TimeInterval = 1, releaseDelay: TimeInterval = 3) {
        self.engageDelay = engageDelay
        self.releaseDelay = releaseDelay
    }

    /// Returns when to call again if a change is waiting.
    @discardableResult
    public mutating func update(_ decision: SpeedDecision, at date: Date, immediately: Bool = false) -> Date? {
        guard decision != applied else { pending = nil; return nil }
        let involvesApp = [decision.reason, applied.reason].contains { if case .app = $0 { true } else { false } }
        if immediately || !involvesApp || decision.limits == applied.limits {
            applied = decision
            pending = nil
            return nil
        }
        if pending?.decision != decision { pending = (decision, date) }
        let due = pending!.since.addingTimeInterval(decision.limits.isUnlimited ? releaseDelay : engageDelay)
        if date >= due {
            applied = decision
            pending = nil
            return nil
        }
        return due
    }
}
