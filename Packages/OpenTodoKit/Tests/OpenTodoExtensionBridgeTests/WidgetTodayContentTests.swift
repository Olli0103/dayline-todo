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

// The December 2026 audit, P1-3: a week without new data.
@Suite("Today widget: the days ahead")
struct WidgetDaysAheadTests {
    private let calendar = utcCalendar
    private var today: CalendarDay { CalendarDay(referenceNow, in: calendar) }

    /// Today's task, one for each of the next two days, complete for six days.
    private var state: SharedTodayState {
        SharedTodayState(
            account: SharedAccount(id: "account-1"),
            today: TodaySnapshot(
                generatedAt: referenceNow, items: [item("now", due: today)],
                ahead: [1, 2].map {
                    TodaySnapshot.Day(day: today.adding(days: $0), items: [item(TaskID("in-\($0)"), due: today.adding(days: $0))])
                }, coveredThrough: today.adding(days: 6)))
    }

    private func content(_ state: SharedTodayState, days: Int, queued: [ExtensionCommand] = []) -> WidgetTodayContent {
        WidgetTodayContent.make(
            state: state, queued: queued, now: referenceNow.addingTimeInterval(Double(days) * 86_400), calendar: calendar)
    }

    @Test("Each day's tasks join on their day; the age is said, and when the state is too old")
    func rollover() {
        #expect(content(state, days: 0).rows.map(\.id) == ["now"])
        #expect(content(state, days: 0).freshness == .current)
        let tomorrow = content(state, days: 1)
        #expect(tomorrow.rows.map(\.id) == ["now", "in-1"])
        #expect(tomorrow.rows.map(\.isOverdue) == [true, false])
        #expect(tomorrow.openCount == 2)
        #expect(tomorrow.freshness == .earlierDay)
        #expect(content(state, days: 2).openCount == 3)
        #expect(content(state, days: 7).freshness == .outdated)
        let earlier = SharedTodayState(
            account: SharedAccount(id: "account-1"), today: TodaySnapshot(generatedAt: referenceNow, items: []))
        #expect(content(earlier, days: 1).freshness == .outdated, "Written by an earlier version of the app")
    }

    @Test("One timeline entry per covered day, and one for the first day not covered")
    func timeline() throws {
        let dates = WidgetTodayContent.timelineDates(state: state, now: referenceNow, calendar: calendar)
        let starts = try (1...7).map { try #require(today.adding(days: $0).start(in: calendar)) }
        #expect(dates == [referenceNow] + starts)
        // Nothing known about later days, or too old already: the next day is looked at.
        let onlyToday = todayState(items: [item("a", due: today)])
        #expect(
            WidgetTodayContent.timelineDates(state: onlyToday, now: referenceNow, calendar: calendar)
                == [referenceNow, starts[0]])
        let late = referenceNow.addingTimeInterval(20 * 86_400)
        #expect(WidgetTodayContent.timelineDates(state: state, now: late, calendar: calendar).count == 2)
        // A wrong clock must not make years of entries.
        let past = referenceNow.addingTimeInterval(-900 * 86_400)
        #expect(WidgetTodayContent.timelineDates(state: state, now: past, calendar: calendar).count <= 9)
        #expect(WidgetTodayContent.timelineDates(state: nil, now: referenceNow, calendar: calendar).isEmpty)
        #expect(WidgetTodayContent.timelineDates(state: .signedOut, now: referenceNow, calendar: calendar).isEmpty)
    }

    @Test("A completion the app has not taken in is checked today and gone tomorrow")
    func completedYesterday() {
        let command = ExtensionCommand(
            accountID: "account-1", action: .complete("now"), issuedAt: referenceNow, source: .widget)
        #expect(content(state, days: 0, queued: [command]).rows.map(\.isCompleted) == [true])
        let tomorrow = content(state, days: 1, queued: [command])
        #expect(tomorrow.rows.map(\.id) == ["in-1"])
        #expect(tomorrow.openCount == 1)
    }

    @Test("Reopening takes back the queued completions of this task, widget and account only, and queues a reopen")
    func reopen() throws {
        let tapped = referenceNow.addingTimeInterval(60)
        let queued = [
            ExtensionCommand(
                id: "c1", accountID: "account-1", action: .complete("now"), issuedAt: referenceNow, source: .widget),
            ExtensionCommand(
                id: "c2", accountID: "account-1", action: .complete("in-1"), issuedAt: referenceNow, source: .widget),
            ExtensionCommand(
                id: "c3", accountID: "account-2", action: .complete("now"), issuedAt: referenceNow, source: .widget),
        ]
        let reopen = { (account: String?, state: SharedTodayState?) in
            WidgetCompletion.reopen(taskID: "now", drawnFor: account, state: state, queued: queued, at: tapped, id: "r1")
        }
        let reopening = try reopen("account-1", state).get()
        #expect(reopening.withdrawn == ["c1"])
        #expect(
            reopening.command
                == ExtensionCommand(
                    id: "r1", accountID: "account-1", action: .reopen("now"), issuedAt: tapped, source: .widget))
        #expect(reopening.command.taskID == "now")
        // Shown open again at once: the withdrawn completion no longer checks the row.
        let remaining = queued.filter { !reopening.withdrawn.contains($0.id) } + [reopening.command]
        #expect(content(state, days: 0, queued: remaining).rows.map(\.isCompleted) == [false])

        #expect(reopen("account-2", state) == .failure(.otherAccount), "Another account is signed in now")
        #expect(reopen(nil, state) == .failure(.unowned))
        #expect(reopen("account-1", .signedOut) == .failure(.notReady))
        #expect(
            WidgetCompletion.reopen(taskID: "a b", drawnFor: "account-1", state: state, queued: queued, at: tapped)
                == .failure(.malformedTask))
    }

    @Test("Reopening after the app took the completion in still queues the reopen (audit G-3)")
    func reopenAfterIntake() throws {
        // The entry on screen was drawn while the completion was queued; the app has taken it
        // in since, so nothing is queued any more.
        let reopening = try WidgetCompletion.reopen(
            taskID: "now", drawnFor: "account-1", state: state, queued: [], at: referenceNow, id: "r1"
        ).get()
        #expect(reopening.withdrawn.isEmpty)
        #expect(reopening.command.action == .reopen("now"))
        #expect(reopening.command.accountID == "account-1")
    }
}

// Issue #60: a row drawn for one account is never opened or completed in another. The
// widget's timeline entry can be on screen after the app opened another account, where the
// same task ID can name another task.
@Suite("Today widget: rows stay with their account")
struct WidgetAccountTests {
    private let calendar = utcCalendar

    private func content(_ state: SharedTodayState?) -> WidgetTodayContent {
        WidgetTodayContent.make(state: state, queued: [], now: referenceNow, calendar: calendar)
    }

    @Test("The content names the account its rows are of, and every row's link carries it")
    func linksCarryTheAccount() {
        let a = content(todayState(account: "account-a", items: [item("t1")]))
        let b = content(todayState(account: "account-b", items: [item("t1")]))
        #expect(a.account == SharedAccount(id: "account-a"))
        #expect(a.link(to: a.rows[0]) == .task("t1", account: "account-a"))
        #expect(b.link(to: b.rows[0]) == .task("t1", account: "account-b"))
        #expect(a.link(to: a.rows[0]).url != b.link(to: b.rows[0]).url)
        // Not ready or signed out: no account, and nothing to link to but Today.
        #expect(content(nil).account == nil)
        #expect(content(.signedOut).account == nil)
        let placeholder = WidgetTodayContent(status: .ready, rows: a.rows, openCount: 1)
        #expect(placeholder.link(to: a.rows[0]) == .today)
        #expect(WidgetTodayContent(status: .signedOut, account: SharedAccount(id: "account-a")).account == nil)
    }

    @Test("A completion is queued for the account the row was drawn for, while it is still signed in")
    func completion() throws {
        let state = todayState(account: "account-a", items: [item("t1")])
        let command = try WidgetCompletion.command(
            taskID: "t1", drawnFor: "account-a", state: state, at: referenceNow, id: "c1"
        ).get()
        #expect(command.id == "c1")
        #expect(command.accountID == "account-a")
        #expect(command.action == .complete("t1"))
        #expect(command.issuedAt == referenceNow)
        #expect(command.source == .widget)
    }

    @Test("A stale row: after a switch to B, tapping A's circle queues nothing, also for a task ID B has too")
    func staleRowAfterSwitch() {
        // The entry on screen was drawn for A; the app has written B's state since.
        let drawnFor = content(todayState(account: "account-a", items: [item("t1")])).account?.id
        let now = todayState(account: "account-b", items: [item("t1")])
        #expect(
            WidgetCompletion.command(taskID: "t1", drawnFor: drawnFor, state: now, at: referenceNow)
                == .failure(.otherAccount))
        // Signed out meanwhile, or the app's state unreadable.
        #expect(
            WidgetCompletion.command(taskID: "t1", drawnFor: drawnFor, state: .signedOut, at: referenceNow)
                == .failure(.notReady))
        #expect(
            WidgetCompletion.command(taskID: "t1", drawnFor: drawnFor, state: nil, at: referenceNow)
                == .failure(.notReady))
        var foreign = now
        foreign.version = ExtensionSchema.version + 1
        #expect(
            WidgetCompletion.command(taskID: "t1", drawnFor: "account-b", state: foreign, at: referenceNow)
                == .failure(.notReady))
    }

    @Test("A button without an account (an entry of an earlier build) queues nothing")
    func legacyButton() {
        let state = todayState(account: "account-a", items: [item("t1")])
        for account in [nil, "", "  "] as [String?] {
            #expect(
                WidgetCompletion.command(taskID: "t1", drawnFor: account, state: state, at: referenceNow)
                    == .failure(.unowned))
        }
    }

    @Test("Not a task ID, or a task the widget may not complete")
    func refusedTasks() {
        var state = todayState(account: "account-a", items: [item("t1"), item("series")])
        state.notCompletableTaskIDs = ["series"]
        #expect(
            WidgetCompletion.command(taskID: "series", drawnFor: "account-a", state: state, at: referenceNow)
                == .failure(.notCompletable))
        #expect(
            WidgetCompletion.command(taskID: "a b", drawnFor: "account-a", state: state, at: referenceNow)
                == .failure(.malformedTask))
    }

    @Test("Only the queued completions of the account on screen check its rows")
    func queuedOfAnotherAccount() {
        let state = todayState(account: "account-b", items: [item("t1")])
        let stale = ExtensionCommand(accountID: "account-a", action: .complete("t1"), issuedAt: referenceNow, source: .widget)
        let shown = WidgetTodayContent.make(state: state, queued: [stale], now: referenceNow, calendar: calendar)
        #expect(shown.rows.map(\.isCompleted) == [false])
    }
}
