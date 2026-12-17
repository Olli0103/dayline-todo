import Foundation
import OpenTodoModel
import OpenTodoWatchBridge
import Testing
@testable import OpenTodoExtensionBridge

// The December 2026 audit, G-2: the Today widget's due lines ignored the account's day
// start. At 00:30 with a 04:00 day start, a task due the evening before is still today's;
// the widget said "Overdue since yesterday". The widget's rows were already on the account's
// day (``TodaySnapshot/rebucketed(now:calendar:)``); its due lines now are too
// (`WidgetTodayContent.dueLine(for:at:calendar:locale:)` in the app, which uses
// ``WidgetTodayContent/today(at:calendar:)`` and ``WidgetTodayContent/dayStart``).
@Suite("Today widget: the account's day")
struct WidgetAccountDayTests {
    private let calendar = utcCalendar
    private var today: CalendarDay { CalendarDay(referenceNow, in: calendar) }

    private func state(dayStartMinutes: Int?) -> SharedTodayState {
        SharedTodayState(
            account: SharedAccount(id: "account-1"),
            today: TodaySnapshot(
                generatedAt: referenceNow, items: [item("evening", due: today)], dayStartMinutes: dayStartMinutes))
    }

    @Test("The content carries the app's day start: at 00:30 with 04:00 it is still the day before")
    func beforeTheDayStart() throws {
        let nightAfter = try #require(today.adding(days: 1).start(in: calendar)).addingTimeInterval(30 * 60)
        let content = WidgetTodayContent.make(
            state: state(dayStartMinutes: 4 * 60), queued: [], now: nightAfter, calendar: calendar)
        #expect(content.dayStart == DayStart(minutes: 4 * 60))
        #expect(content.today(at: nightAfter, calendar: calendar) == today)
        #expect(content.rows.map(\.isOverdue) == [false], "Still the day the task is due")
        #expect(content.freshness == .current)

        let morningAfter = nightAfter.addingTimeInterval(4 * 3_600)
        #expect(content.today(at: morningAfter, calendar: calendar) == today.adding(days: 1))
    }

    @Test("Without a day start the day turns at midnight")
    func midnight() throws {
        let nightAfter = try #require(today.adding(days: 1).start(in: calendar)).addingTimeInterval(30 * 60)
        let content = WidgetTodayContent.make(
            state: state(dayStartMinutes: nil), queued: [], now: nightAfter, calendar: calendar)
        #expect(content.dayStart == .midnight)
        #expect(content.today(at: nightAfter, calendar: calendar) == today.adding(days: 1))
        #expect(content.rows.map(\.isOverdue) == [true])
    }

    @Test("Content that is not ready has no day start of its own")
    func notReady() {
        #expect(WidgetTodayContent(status: .signedOut, dayStart: DayStart(minutes: 4 * 60)).dayStart == .midnight)
        #expect(WidgetTodayContent.make(state: .signedOut, queued: [], now: referenceNow, calendar: calendar).dayStart == .midnight)
    }
}
