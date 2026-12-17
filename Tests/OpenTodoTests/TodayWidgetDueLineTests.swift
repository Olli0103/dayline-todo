import Foundation
import OpenTodoDesignSystem
import OpenTodoExtensionBridge
import OpenTodoModel
import Testing
@testable import OpenTodo

/// The Today widget's due lines are on the account's day (December 2026 audit, G-2): the
/// widget's rows already turned at the account's day start, its due lines turned at
/// midnight. At 00:30 with a 04:00 day start, a task due the evening before is still
/// today's, so its line is the time alone, and an all-day task of that day has none; the
/// widget said "Overdue since yesterday" for both.
///
/// `WidgetTodayContent.dueLine(for:at:calendar:locale:)` is compiled into the app from
/// Extensions/Shared, as the widget extension draws it.
@Suite("Today widget due lines")
struct TodayWidgetDueLineTests {
    private static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Berlin") ?? .gmt
        return calendar
    }()
    /// 24-hour times, English words.
    private static let locale = Locale(identifier: "en_GB")
    /// The calendar day before ``night``.
    private static let wednesday = CalendarDay(year: 2026, month: 3, day: 11)

    /// 00:30 on Thursday, 12 March 2026, in Berlin.
    private var night: Date {
        get throws {
            try #require(Self.calendar.date(from: DateComponents(year: 2026, month: 3, day: 12, hour: 0, minute: 30)))
        }
    }

    private func dueLine(_ due: Due, dayStartMinutes: Int, at date: Date) -> DuePresentation? {
        let row = WidgetTodayContent.Row(
            id: TaskID("evening-task"), title: "Water the herbs", due: due, deadline: nil, isOverdue: false,
            isEvening: false, priority: TaskItem.defaultPriority, isCompleted: false, canComplete: true)
        let content = WidgetTodayContent(
            status: .ready, account: SharedAccount(id: "account-1"), rows: [row], openCount: 1,
            dayStart: DayStart(minutes: dayStartMinutes))
        return content.dueLine(for: row, at: date, calendar: Self.calendar, locale: Self.locale)
    }

    @Test("Before the day start, a task due the evening before shows its time, not overdue")
    func timedBeforeDayStart() throws {
        let line = try #require(dueLine(.floating(Self.wednesday, hour: 18), dayStartMinutes: 4 * 60, at: night))
        #expect(!line.isOverdue)
        #expect(line.text == "18:00")
    }

    @Test("Before the day start, an all-day task of the day before has no due line")
    func allDayBeforeDayStart() throws {
        #expect(try dueLine(.allDay(Self.wednesday), dayStartMinutes: 4 * 60, at: night) == nil)
    }

    @Test("After the day start, or with the day turning at midnight, the same task is overdue")
    func overdueOnceTheDayTurned() throws {
        let morning = try night.addingTimeInterval(4 * 3_600)
        let afterStart = try #require(dueLine(.allDay(Self.wednesday), dayStartMinutes: 4 * 60, at: morning))
        #expect(afterStart.isOverdue)
        #expect(afterStart.text == "Overdue since yesterday")
        let atMidnight = try #require(dueLine(.floating(Self.wednesday, hour: 18), dayStartMinutes: 0, at: night))
        #expect(atMidnight.isOverdue)
        #expect(atMidnight.text == "Overdue since yesterday")
    }
}
