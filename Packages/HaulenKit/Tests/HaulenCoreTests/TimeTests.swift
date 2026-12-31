import Foundation
import Testing
@testable import HaulenCore

private let calendar: Calendar = {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
    return calendar
}()

/// 4 January 2026 is a Sunday.
private func date(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
    calendar.date(from: DateComponents(year: 2026, month: 1, day: 4 + day, hour: hour, minute: minute))!
}

struct ScheduleTests {
    @Test func statePerHour() {
        var grid = WeekGrid(.off)
        grid[1, 9] = .downloading
        grid[6, 23] = .seeding
        #expect(grid.state(at: date(1, 8, 59), calendar: calendar) == .off)
        #expect(grid.state(at: date(1, 9), calendar: calendar) == .downloading)
        #expect(grid.state(at: date(1, 9, 59), calendar: calendar) == .downloading)
        #expect(grid.state(at: date(1, 10), calendar: calendar) == .off)
        #expect(grid.state(at: date(6, 23, 30), calendar: calendar) == .seeding)
    }

    @Test func whatEachStateAllows() {
        #expect(ScheduleState.allCases.map(\.allowsDownloads) == [true, false, true, false])
        #expect(ScheduleState.allCases.map(\.allowsSeeding) == [true, true, false, false])
    }

    @Test func nextChangeWrapsAroundTheWeek() throws {
        var grid = WeekGrid(.off)
        grid[0, 1] = .active
        let next = try #require(grid.nextChange(after: date(0, 1, 30), calendar: calendar))
        #expect(next.date == date(0, 2) && next.state == .off)
        let wrapped = try #require(grid.nextChange(after: date(0, 5), calendar: calendar))
        #expect(wrapped.date == date(7, 1) && wrapped.state == .active)
        #expect(WeekGrid(.active).nextChange(after: date(0, 0), calendar: calendar) == nil)
    }

    @Test func nightsAndStorage() throws {
        #expect(WeekGrid.nights.state(at: date(3, 6, 59), calendar: calendar) == .active)
        #expect(WeekGrid.nights.state(at: date(3, 7), calendar: calendar) == .off)
        #expect(try JSONDecoder().decode(WeekGrid.self, from: JSONEncoder().encode(WeekGrid.nights)) == .nights)
        #expect(throws: (any Error).self) { try JSONDecoder().decode(WeekGrid.self, from: Data(#""AAA""#.utf8)) }
    }

    @Test func dragFillsARectangle() {
        var grid = WeekGrid(.active)
        grid.fill(days: 1...5, hours: 9...17, with: .off)
        #expect((0..<7).flatMap { d in (0..<24).map { grid[d, $0] } }.filter { $0 == .off }.count == 45)
        #expect(grid[0, 9] == .active && grid[5, 17] == .off && grid[5, 18] == .active)
    }
}

struct SmartSpeedTests {
    @Test func windowWithinADay() {
        let window = TimeWindow(isEnabled: true, weekdays: [1], start: 60, end: 17 * 60 + 28)
        #expect(!window.contains(date(1, 0, 59), calendar: calendar))
        #expect(window.contains(date(1, 1), calendar: calendar))
        #expect(window.contains(date(1, 17, 27), calendar: calendar))
        #expect(!window.contains(date(1, 17, 28), calendar: calendar))
        #expect(!window.contains(date(2, 12), calendar: calendar))
    }

    @Test func windowPastMidnightBelongsToItsFirstDay() {
        let window = TimeWindow(isEnabled: true, weekdays: [6], start: 23 * 60, end: 7 * 60)
        #expect(window.contains(date(6, 23), calendar: calendar))
        #expect(window.contains(date(7, 6, 59), calendar: calendar))   // Sunday morning
        #expect(!window.contains(date(7, 7), calendar: calendar))
        #expect(!window.contains(date(6, 3), calendar: calendar))      // Saturday morning belongs to Friday
        #expect(!window.contains(date(7, 23), calendar: calendar))
    }

    @Test func emptyAndDisabledWindows() {
        #expect(!TimeWindow(isEnabled: true, weekdays: [], start: 0, end: 1439).contains(date(1, 5), calendar: calendar))
        #expect(!TimeWindow(isEnabled: false, weekdays: [1], start: 0, end: 1439).contains(date(1, 5), calendar: calendar))
        #expect(TimeWindow(isEnabled: true, weekdays: [1], start: 600, end: 600).contains(date(1, 12), calendar: calendar))
    }

    @Test func decisions() {
        var settings = SmartSpeedSettings()
        func reason(_ front: String?, _ running: Set<String> = [], _ at: Date = date(1, 12)) -> SpeedDecision.Reason {
            SpeedDecision.evaluate(settings, at: at, frontmost: front, running: running, calendar: calendar).reason
        }
        settings.followsApps = true
        #expect(reason("com.apple.Safari") == .unlimited)
        settings.mode = .preset
        #expect(reason(nil) == .preset)
        settings.mode = .automatic
        #expect(reason("com.apple.Safari") == .app("Safari"))
        #expect(reason("com.apple.finder", ["com.apple.Safari"]) == .unlimited)
        settings.appMatch = .running
        #expect(reason("com.apple.finder", ["com.apple.Safari"]) == .app("Safari"))
        settings.followsApps = false
        settings.window = TimeWindow(isEnabled: true, weekdays: [1], start: 0, end: 1439)
        #expect(reason("com.apple.Safari") == .time)
        #expect(reason(nil, [], date(2, 12)) == .unlimited)
    }

    @Test func switchingAppsIsSmoothed() {
        let limits = SpeedLimits(download: 100, upload: 5)
        let limited = SpeedDecision(limits: limits, reason: .app("Safari")), free = SpeedDecision(limits: .unlimited, reason: .unlimited)
        var machine = SmartSpeedMachine()
        let start = date(0, 0)
        #expect(machine.update(limited, at: start) == start.addingTimeInterval(1))
        #expect(machine.applied == free)
        // Leaving before the delay is over changes nothing.
        #expect(machine.update(free, at: start.addingTimeInterval(0.5)) == nil)
        machine.update(limited, at: start.addingTimeInterval(1))
        #expect(machine.applied == free)
        machine.update(limited, at: start.addingTimeInterval(2))
        #expect(machine.applied == limited)
        machine.update(free, at: start.addingTimeInterval(3))
        #expect(machine.applied == limited)
        machine.update(free, at: start.addingTimeInterval(6))
        #expect(machine.applied == free)
        // The user's own choice applies at once.
        machine.update(SpeedDecision(limits: limits, reason: .preset), at: start.addingTimeInterval(7))
        #expect(machine.applied.limits == limits)
    }
}
