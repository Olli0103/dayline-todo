import Foundation
import Testing
@testable import OpenTodoModel

/// Stored dates are ISO 8601 whatever calendar the user's device shows: reading "today" and
/// turning a stored day into an instant give the Gregorian result in every calendar.
@Suite("Non-Gregorian calendars")
struct NonGregorianCalendarTests {
    static let identifiers: [Calendar.Identifier] = [
        .buddhist, .japanese, .republicOfChina, .islamicUmmAlQura, .islamicCivil, .persian, .indian, .hebrew, .coptic,
        .ethiopicAmeteMihret, .chinese,
    ]

    static func calendar(_ identifier: Calendar.Identifier, _ zone: String = "Asia/Bangkok") -> Calendar {
        var calendar = Calendar(identifier: identifier)
        calendar.timeZone = TimeZone(identifier: zone)!
        return calendar
    }

    let today = CalendarDay(year: 2026, month: 12, day: 16)
    /// 16 December 2026, 10:00 in Bangkok.
    let now = Date(timeIntervalSince1970: 1_797_390_000)

    @Test("An instant's day is Gregorian, and the day's start leads back to it", arguments: identifiers)
    func bothDirections(_ identifier: Calendar.Identifier) throws {
        let calendar = Self.calendar(identifier)
        let gregorian = Self.calendar(.gregorian)
        #expect(CalendarDay(now, in: calendar) == today)
        #expect(today.start(in: calendar) == gregorian.startOfDay(for: now))
        #expect(CalendarDay(try #require(today.start(in: calendar)), in: calendar) == today)
        #expect(today.instant(at: WallTime(hour: 10), in: calendar) == now)
        #expect(CalendarDay(try #require(today.instant(in: calendar)), in: calendar) == today)
        // What goes to the server and what comes back.
        let written = try JSONEncoder().encode(Due.allDay(CalendarDay(now, in: calendar)))
        #expect(String(decoding: written, as: UTF8.self) == #"{"date":"2026-12-16"}"#)
        #expect(CalendarDay("2026-12-16")?.start(in: calendar) == gregorian.startOfDay(for: now))
    }

    @Test("A leap day exists in both directions", arguments: identifiers)
    func leapDay(_ identifier: Calendar.Identifier) throws {
        let calendar = Self.calendar(identifier)
        let leap = CalendarDay(year: 2028, month: 2, day: 29)
        #expect(CalendarDay(try #require(leap.instant(in: calendar)), in: calendar) == leap)
    }

    @Test("A zoned due is read on the viewer's Gregorian day", arguments: identifiers)
    func zonedDue(_ identifier: Calendar.Identifier) {
        let due = Due.zoned(today, hour: 20, timeZone: TimeZone(identifier: "America/New_York")!)
        let local = due.local(in: Self.calendar(identifier))
        #expect(local.date == today.adding(days: 1))
        #expect(local.time == WallTime(hour: 8))
    }

    @Test("The day start, its interval and the reminder anchors", arguments: identifiers)
    func dayStart(_ identifier: Calendar.Identifier) throws {
        let calendar = Self.calendar(identifier)
        let gregorian = Self.calendar(.gregorian)
        let rule = DayStart(minutes: 270)
        let night = try #require(today.instant(at: WallTime(hour: 2), in: gregorian))
        for instant in [now, night] {
            #expect(rule.day(of: instant, in: calendar) == rule.day(of: instant, in: gregorian))
            #expect(rule.interval(containing: instant, in: calendar) == rule.interval(containing: instant, in: gregorian))
            #expect(rule.accountTime(instant, in: calendar) == rule.accountTime(instant, in: gregorian))
        }
        #expect(rule.day(of: night, in: calendar) == today.adding(days: -1))
        #expect(Due.allDay(today).reminderAnchor(in: calendar) == today.instant(at: WallTime(hour: 9), in: gregorian))
        #expect(today.deadlineReminderAnchor(in: calendar) == today.instant(at: WallTime(hour: 9), in: gregorian))
    }

    @Test("Daylight-saving gaps and overlaps resolve as in the Gregorian calendar", arguments: identifiers)
    func daylightSaving(_ identifier: Calendar.Identifier) {
        let calendar = Self.calendar(identifier, "Europe/Berlin")
        let gregorian = Self.calendar(.gregorian, "Europe/Berlin")
        for (day, time) in [
            (CalendarDay(year: 2026, month: 3, day: 29), WallTime(hour: 2, minute: 30)),
            (CalendarDay(year: 2026, month: 10, day: 25), WallTime(hour: 2, minute: 30)),
        ] {
            #expect(day.instant(at: time, in: calendar) == day.instant(at: time, in: gregorian))
        }
    }

    @Test("Today, overdue and Upcoming hold the same tasks", arguments: identifiers)
    func bucketing(_ identifier: Calendar.Identifier) {
        let calendar = Self.calendar(identifier)
        func task(_ id: TaskID, _ days: Int) -> TaskItem {
            TaskItem(id: id, title: id.rawValue, due: .allDay(today.adding(days: days)), createdAt: now)
        }
        let tasks = [task("yesterday", -1), task("today", 0), task("tomorrow", 1)]
        let buckets = TodayBucketing.buckets(for: tasks, now: now, calendar: calendar)
        #expect(buckets.overdue.map(\.id) == ["yesterday"])
        #expect(buckets.today.map(\.id) == ["today"])
        #expect(TodayBucketing.daysOverdue(tasks[0].due!, now: now, calendar: calendar) == 1)
        let upcoming = UpcomingGrouping.days(for: tasks, now: now, calendar: calendar)
        #expect(upcoming.map(\.day) == [today.adding(days: 1)])
        #expect(OpenTaskCounts.counting(tasks, now: now, calendar: calendar).today == 2)
    }

    @Test("Only the kind of calendar changes: the time zone stays, a Gregorian one is untouched")
    func storage() {
        let buddhist = Self.calendar(.buddhist)
        #expect(buddhist.storage.identifier == .gregorian)
        #expect(buddhist.storage.timeZone == buddhist.timeZone)
        var monday = Self.calendar(.gregorian)
        monday.firstWeekday = 2
        #expect(monday.storage == monday)
    }
}

@Suite("Calendar provider")
struct CalendarProviderTests {
    @Test("The system's provider signals a time-zone change")
    func systemSignals() async {
        let changes = CalendarProvider.system.changes()
        // Posted with the stream already listening; other listeners only read again.
        NotificationCenter.default.post(name: .NSSystemTimeZoneDidChange, object: nil)
        var iterator = changes.makeAsyncIterator()
        #expect(await iterator.next() != nil)
    }

    #if os(macOS) || os(Linux)
    @Test("The system's provider and an auto-updating calendar read the zone of the moment")
    func systemFollowsTheDevice() async {
        // In a process of its own: the default time zone is shared by every test.
        await #expect(processExitsWith: .success) {
            let provider = CalendarProvider.system
            let updating = Calendar.autoupdatingCurrent
            for name in ["Europe/Berlin", "Pacific/Auckland"] {
                let zone = TimeZone(identifier: name)!
                NSTimeZone.default = zone
                precondition(provider.current.timeZone.identifier == name)
                precondition(updating.timeZone.identifier == name)
                // 13:00 on 11 March in Berlin, 01:00 on 12 March in Auckland.
                let day = CalendarDay(Date(timeIntervalSince1970: 1_773_230_400), in: updating)
                precondition(day.day == (name == "Europe/Berlin" ? 11 : 12))
            }
        }
    }
    #endif

    @Test("A fixed provider keeps its calendar and never signals")
    func fixed() async {
        let calendar = NonGregorianCalendarTests.calendar(.gregorian)
        let provider = CalendarProvider.fixed(calendar)
        #expect(provider.current == calendar)
        for await _ in provider.changes() { Issue.record("A fixed calendar does not change") }
    }
}
