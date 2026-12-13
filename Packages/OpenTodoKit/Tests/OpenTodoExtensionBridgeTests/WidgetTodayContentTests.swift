import Foundation
import OpenTodoModel
import OpenTodoWatchBridge
import Testing
@testable import OpenTodoExtensionBridge

@Suite("What the Today widget shows")
struct WidgetTodayContentTests {
    private let calendar = utcCalendar
    private var today: CalendarDay { CalendarDay(referenceNow, in: calendar) }

    private func complete(_ id: TaskID, account: String = "account-1") -> ExtensionCommand {
        ExtensionCommand(accountID: account, action: .complete(id), issuedAt: referenceNow, source: .widget)
    }

    @Test("Nothing from the app yet, or signed out")
    func states() {
        #expect(WidgetTodayContent.make(state: nil, queued: [], now: referenceNow, calendar: calendar).status == .notReady)
        var foreign = todayState(items: [item("a")])
        foreign.version = ExtensionSchema.version + 1
        #expect(
            WidgetTodayContent.make(state: foreign, queued: [], now: referenceNow, calendar: calendar).status == .notReady)
        let signedOut = WidgetTodayContent.make(state: .signedOut, queued: [], now: referenceNow, calendar: calendar)
        #expect(signedOut.status == .signedOut)
        #expect(signedOut.rows.isEmpty)
    }

    @Test("Overdue, Today and This Evening in the app's order, with the count of what did not fit")
    func rows() {
        let state = todayState(
            items: [
                item("late", due: today.adding(days: -1), overdue: true),
                item("now", due: today),
                item("tonight", due: today, evening: true),
            ],
            totalCount: 7)
        let content = WidgetTodayContent.make(state: state, queued: [], now: referenceNow, calendar: calendar)
        #expect(content.status == .ready)
        #expect(content.rows.map(\.id) == ["late", "now", "tonight"])
        #expect(content.rows.map(\.isOverdue) == [true, false, false])
        #expect(content.rows.map(\.isEvening) == [false, false, true])
        #expect(content.openCount == 7)
        #expect(content.updatedAt == referenceNow)
    }

    @Test("A completion queued in the widget shows checked in place and leaves the count")
    func queuedCompletion() {
        let state = todayState(items: [item("a", due: today), item("b", due: today)])
        let content = WidgetTodayContent.make(
            state: state, queued: [complete("a"), complete("b", account: "someone-else")], now: referenceNow,
            calendar: calendar)
        #expect(content.rows.map(\.id) == ["a", "b"])
        #expect(content.rows.map(\.isCompleted) == [true, false], "Another account's command is not shown")
        #expect(content.openCount == 1)
    }

    @Test("Tasks completed elsewhere are not listed; repeating ones cannot be completed here")
    func completedAndBlocked() {
        var state = todayState(items: [
            item("open", due: today),
            TodaySnapshot.Item(
                id: "done", title: "Done", due: .allDay(today), isOverdue: false, isCompleted: true,
                completedAt: referenceNow),
            item("series", due: today),
        ])
        state.notCompletableTaskIDs = ["series"]
        let content = WidgetTodayContent.make(state: state, queued: [], now: referenceNow, calendar: calendar)
        #expect(content.rows.map(\.id) == ["open", "series"])
        #expect(content.rows.map(\.canComplete) == [true, false])
        #expect(content.openCount == 2)
    }

    @Test("After the day turned, yesterday's tasks show as overdue, first, without new data")
    func dayTurns() throws {
        let state = todayState(items: [
            item("today", due: today),
            item("tonight", due: today, evening: true),
        ])
        let tomorrow = try #require(today.adding(days: 1).start(in: calendar)).addingTimeInterval(3_600)
        let content = WidgetTodayContent.make(state: state, queued: [], now: tomorrow, calendar: calendar)
        #expect(content.rows.map(\.isOverdue) == [true, true])
        #expect(content.rows.allSatisfy { !$0.isEvening }, "An overdue evening task is listed as overdue")
    }

    @Test("The widget looks again at the account's next day start")
    func nextDayStart() throws {
        let state = SharedTodayState(
            account: SharedAccount(id: "account-1"),
            today: TodaySnapshot(generatedAt: referenceNow, items: [], dayStartMinutes: 4 * 60 + 30))
        let next = try #require(WidgetTodayContent.nextDayStart(state: state, now: referenceNow, calendar: calendar))
        let midnight = try #require(today.adding(days: 1).start(in: calendar))
        #expect(next == midnight.addingTimeInterval(4.5 * 3_600))
        #expect(WidgetTodayContent.nextDayStart(state: .signedOut, now: referenceNow, calendar: calendar) == nil)
    }
}
