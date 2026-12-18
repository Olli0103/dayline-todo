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

    @Test("A state with a new day start moves the widget's timeline to the new day starts")
    func dayStartChange() throws {
        let midnightAfter = try #require(today.adding(days: 1).start(in: calendar))
        let atMidnight = state(dayStartMinutes: nil)
        #expect(
            WidgetTodayContent.nextDayStart(state: atMidnight, now: referenceNow, calendar: calendar) == midnightAfter)
        #expect(
            WidgetTodayContent.timelineDates(state: atMidnight, now: referenceNow, calendar: calendar)
                == [referenceNow, midnightAfter])

        // The app synced a 04:00 day start and wrote the state again.
        let atFour = state(dayStartMinutes: 4 * 60)
        let fourAfter = midnightAfter.addingTimeInterval(4 * 3_600)
        #expect(WidgetTodayContent.nextDayStart(state: atFour, now: referenceNow, calendar: calendar) == fourAfter)
        #expect(
            WidgetTodayContent.timelineDates(state: atFour, now: referenceNow, calendar: calendar)
                == [referenceNow, fourAfter])
        // A completion queued at 02:00 still counts for the day before, which the widget shows.
        let night = midnightAfter.addingTimeInterval(2 * 3_600)
        let queued = ExtensionCommand(
            id: "cmd-1", accountID: "account-1", action: .complete("evening"), issuedAt: night, source: .widget)
        let content = WidgetTodayContent.make(state: atFour, queued: [queued], now: night, calendar: calendar)
        #expect(content.rows.map(\.isCompleted) == [true])
    }

    @Test("Content that is not ready has no day start of its own")
    func notReady() {
        #expect(WidgetTodayContent(status: .signedOut, dayStart: DayStart(minutes: 4 * 60)).dayStart == .midnight)
        #expect(WidgetTodayContent.make(state: .signedOut, queued: [], now: referenceNow, calendar: calendar).dayStart == .midnight)
    }
}

// Audit 6 (A3): the Today widget's provider and its buttons read the app's state through
// `SharedContainer.readState()`. The state of an account that signed out on this device is still
// in the folder when the signed-out write failed; the provider then draws neutral content, a
// single entry without a week of the account's titles, and a tap queues nothing for it.
@Suite("Today widget: the account whose list it may show")
struct WidgetAccountGenerationTests {
    private let calendar = utcCalendar

    /// A's list is in the folder, A signed out, and the signed-out state could not be written.
    private func folderAfterFailedSignOut() throws -> TemporaryContainer {
        let temporary = TemporaryContainer()
        let container = temporary.container
        try container.writeState(SharedContainerWidgetCleanupTests.state(of: "A"))
        let published = try Data(contentsOf: container.stateFile)
        try container.retire("A") { _ in true }
        try published.write(to: container.stateFile)
        return temporary
    }

    @Test("The provider draws one neutral entry, without A's titles or a week of A's entries")
    func neutralTimeline() throws {
        let temporary = try folderAfterFailedSignOut()
        defer { temporary.cleanUp() }
        let state = temporary.container.readState()
        #expect(WidgetTodayContent.timelineDates(state: state, now: referenceNow, calendar: calendar).isEmpty)
        let content = WidgetTodayContent.make(state: state, queued: [], now: referenceNow, calendar: calendar)
        #expect(content.status == .signedOut)
        #expect(content.rows.isEmpty)
        #expect(content.account == nil, "No row link or button names A")
        #expect(WidgetTodayContent.nextDayStart(state: state, now: referenceNow, calendar: calendar) == nil)
    }

    @Test("A tap on a row still on screen queues nothing for the account that signed out")
    func buttonsQueueNothing() throws {
        let temporary = try folderAfterFailedSignOut()
        defer { temporary.cleanUp() }
        let state = temporary.container.readState()
        #expect(
            WidgetCompletion.command(taskID: "a-1", drawnFor: "A", state: state, at: referenceNow)
                == .failure(.notReady))
        #expect(
            WidgetCompletion.reopen(taskID: "a-1", drawnFor: "A", state: state, queued: [], at: referenceNow)
                == .failure(.notReady))
    }
}
