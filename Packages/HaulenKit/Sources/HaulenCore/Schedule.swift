import Foundation

public enum ScheduleState: String, CaseIterable, Sendable {
    case active = "A", seeding = "S", downloading = "D", off = "O"
    public var allowsDownloads: Bool { self == .active || self == .downloading }
    public var allowsSeeding: Bool { self == .active || self == .seeding }
}

/// One state for each hour of the week. Day 0 is Sunday.
public struct WeekGrid: Codable, Hashable, Sendable {
    private var cells: [ScheduleState]

    public init(_ state: ScheduleState = .active) { cells = Array(repeating: state, count: 168) }

    public subscript(day: Int, hour: Int) -> ScheduleState {
        get { cells[day * 24 + hour] }
        set { cells[day * 24 + hour] = newValue }
    }

    public mutating func fill(days: ClosedRange<Int>, hours: ClosedRange<Int>, with state: ScheduleState) {
        for day in days { for hour in hours { self[day, hour] = state } }
    }

    public func state(at date: Date, calendar: Calendar = .current) -> ScheduleState {
        let parts = calendar.dateComponents([.weekday, .hour], from: date)
        return self[(parts.weekday ?? 1) - 1, parts.hour ?? 0]
    }

    /// The next time the state changes, or nil when the whole week is the same.
    public func nextChange(after date: Date, calendar: Calendar = .current) -> (date: Date, state: ScheduleState)? {
        let current = state(at: date, calendar: calendar)
        guard var hour = calendar.dateInterval(of: .hour, for: date)?.end else { return nil }
        for _ in 0...168 {
            let next = state(at: hour, calendar: calendar)
            if next != current { return (hour, next) }
            hour = hour.addingTimeInterval(3600)
        }
        return nil
    }

    public static let nights: WeekGrid = {
        var grid = WeekGrid(.off)
        grid.fill(days: 0...6, hours: 0...6, with: .active)
        return grid
    }()

    // Stored as 168 letters.
    public init(from decoder: any Decoder) throws {
        let text = try decoder.singleValueContainer().decode(String.self)
        cells = text.compactMap { ScheduleState(rawValue: String($0)) }
        guard cells.count == 168 else { throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "not a week")) }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(cells.map(\.rawValue).joined())
    }
}

public enum StopAction: String, Codable, CaseIterable, Sendable { case nothing, pauseAll, quit, sleep }
public enum CompletionAction: String, Codable, CaseIterable, Sendable { case nothing, notify, quit, sleep }
