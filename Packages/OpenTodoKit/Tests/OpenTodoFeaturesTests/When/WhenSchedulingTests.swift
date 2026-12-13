import Foundation
import Testing
import OpenTodoFeatures
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoRepository

/// Applying When choices to stored tasks through the window's undo (WP-37b): the task
/// leaves or joins Today, and undo puts it back.
@Suite("When scheduling")
@MainActor
struct WhenSchedulingTests {
    /// The reference calendar (Berlin, Wednesday 11 March 2026) with a German week.
    private var calendar: Calendar {
        var calendar = Fixtures.referenceCalendar
        calendar.locale = Locale(identifier: "de_DE")
        return calendar
    }

    @Test("Tomorrow takes an overdue task out of Overdue; undo brings it back")
    func overdueToTomorrowAndUndo() async throws {
        let repository = makeRepository()
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }
        var performed: [UndoToast] = []
        lists.undo.onPerform = { performed.append($0) }
        #expect(await eventually { lists.today.phase == .content })
        let passport = try #require(lists.today.buckets.overdue.first { $0.id == T.renewPassport.en })

        let outcome = await lists.applyWhen(.tomorrow, to: [passport], calendar: calendar)
        #expect(outcome == WhenOutcome(changed: 1))
        #expect(await repository.task(passport.id)?.due == .allDay(CalendarDay(year: 2026, month: 3, day: 12)))
        #expect(await eventually { !lists.today.tasks.contains { $0.id == passport.id } })
        #expect(lists.undo.toast?.action == .scheduled(.tomorrow), "The toast names the choice and offers Undo")

        await lists.undo.undo()
        #expect(await eventually { lists.today.buckets.overdue.contains { $0.id == passport.id } })
        #expect(await repository.task(passport.id)?.due == passport.due)
        #expect(performed.count == 1)
    }

    @Test("This Evening moves a task into Today's evening group")
    func thisEvening() async throws {
        let repository = makeRepository()
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }
        #expect(await eventually { lists.inbox.phase == .content })
        let milk = try #require(lists.inbox.tasks.first { $0.id == T.buyMilk.en })

        #expect(await lists.applyWhen(.thisEvening, to: [milk], calendar: calendar).changed == 1)
        #expect(await eventually { lists.today.buckets.evening.contains { $0.id == milk.id } })
        #expect(await eventually { !lists.inbox.tasks.contains { $0.id == milk.id } })
    }

    @Test("Someday parks a task and clears its due date; undo restores both")
    func somedayAndUndo() async throws {
        let repository = makeRepository()
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }
        #expect(await eventually { lists.today.phase == .content })
        let plumber = try #require(lists.today.tasks.first { $0.id == T.callPlumber.en })

        #expect(await lists.applyWhen(.someday, to: [plumber], calendar: calendar).changed == 1)
        let parked = await repository.task(plumber.id)
        #expect(parked?.start == .someday && parked?.due == nil)
        #expect(await eventually { !lists.today.tasks.contains { $0.id == plumber.id } })

        await lists.undo.undo()
        let back = await repository.task(plumber.id)
        #expect(back?.start == nil && back?.due == plumber.due)
    }

    @Test("Overdue › Move All to Today is one undo step: one toast, one Undo for every task")
    func moveAllToTodayIsOneStep() async throws {
        let repository = makeRepository()
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }
        var performed: [UndoToast] = []
        lists.undo.onPerform = { performed.append($0) }
        #expect(await eventually { lists.today.phase == .content })
        let overdue = lists.today.buckets.overdue
        #expect(overdue.count >= 3)

        let outcome = await lists.applyWhen(.today, to: overdue, calendar: calendar)
        #expect(outcome == WhenOutcome(changed: overdue.count))
        #expect(performed.count == 1, "One toast and one Edit › Undo entry for the whole group")
        #expect(performed.first?.action == .scheduled(.today))
        #expect(lists.undo.toast?.action == .scheduled(.today))
        #expect(await eventually { lists.today.buckets.overdue.isEmpty })
        let today = CalendarDay(year: 2026, month: 3, day: 11)
        for task in overdue {
            #expect(await repository.task(task.id)?.due?.local(in: calendar).date == today)
        }

        // The toast's Undo reverts every task at once.
        await lists.undo.undo()
        #expect(await eventually { lists.today.buckets.overdue.map(\.id) == overdue.map(\.id) })
        for task in overdue {
            #expect(await repository.task(task.id)?.due == task.due)
        }
    }

    @Test("Reschedule All… to a day is one undo step, and its redo is one step too (Mac)")
    func rescheduleAllUndoAndRedo() async throws {
        let repository = makeRepository()
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }
        var performed: [UndoToast] = []
        lists.undo.onPerform = { performed.append($0) }
        #expect(await eventually { lists.today.phase == .content })
        let overdue = lists.today.buckets.overdue
        let friday = CalendarDay(year: 2026, month: 3, day: 20)

        let outcome = await lists.applyWhen(.date(friday), to: overdue, calendar: calendar)
        #expect(outcome.changed == overdue.count)
        let step = try #require(performed.first)
        #expect(performed.count == 1)
        #expect(step.action == .scheduled(.date(friday)))

        // Edit › Undo, then Edit › Redo, as MacUndoRegistrar calls them.
        let redo = try #require(await lists.undo.revert(step.id, action: step.action))
        #expect(await eventually { lists.today.buckets.overdue.count == overdue.count })
        #expect(await lists.undo.revert(redo, action: step.action, isRedo: true) != nil)
        for task in overdue {
            #expect(await repository.task(task.id)?.due?.local(in: calendar).date == friday)
        }
    }

    @Test("A group keeps the tasks that were stored when one fails, and keeps the failure for Retry")
    func partialFailure() async throws {
        let repository = makeRepository()
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }
        #expect(await eventually { lists.today.phase == .content })
        let overdue = lists.today.buckets.overdue
        #expect(overdue.count >= 2)
        await repository.setFailure(.throwingOnce(.timeout()))

        let outcome = await lists.applyWhen(.tomorrow, to: overdue, calendar: calendar)
        #expect(outcome == WhenOutcome(changed: overdue.count - 1, failed: 1))
        #expect(lists.undo.failure?.canRetry == true)
        #expect(lists.undo.toast?.action == .scheduled(.tomorrow))
    }

    @Test("Next Week follows the account's week start (user_prefs.week_start)")
    func nextWeekFollowsAccountWeekStart() async throws {
        // Wednesday 11 March 2026; the German calendar starts the week on Monday (16th).
        let repository = makeRepository()
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }
        #expect(await eventually { lists.inbox.phase == .content })
        let milk = try #require(lists.inbox.tasks.first { $0.id == T.buyMilk.en })

        await lists.applyWhen(.nextWeek, to: [milk], calendar: calendar)
        #expect(await repository.task(milk.id)?.due == .allDay(CalendarDay(year: 2026, month: 3, day: 16)))

        await repository.setWeekStart(.sunday)
        let monday = try #require(await repository.task(milk.id))
        await lists.applyWhen(.nextWeek, to: [monday], calendar: calendar)
        #expect(await repository.task(milk.id)?.due == .allDay(CalendarDay(year: 2026, month: 3, day: 15)))

        // An explicit week start wins over the account's.
        let sunday = try #require(await repository.task(milk.id))
        await lists.applyWhen(.nextWeek, to: [sunday], calendar: calendar, weekStart: .saturday)
        #expect(await repository.task(milk.id)?.due == .allDay(CalendarDay(year: 2026, month: 3, day: 14)))
    }

    @Test("Tasks already planned that way are left alone")
    func unchangedTasks() async throws {
        let repository = makeRepository()
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }
        var performed: [UndoToast] = []
        lists.undo.onPerform = { performed.append($0) }
        #expect(await eventually { lists.today.phase == .content })
        let plumber = try #require(lists.today.tasks.first { $0.id == T.callPlumber.en })

        #expect(await lists.applyWhen(.today, to: [plumber], calendar: calendar) == WhenOutcome(unchanged: 1))
        #expect(performed.isEmpty)
    }

    @Test("A write that can't be stored is counted as failed and kept for Retry")
    func failedWrite() async throws {
        let repository = makeRepository()
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }
        #expect(await eventually { lists.today.phase == .content })
        let plumber = try #require(lists.today.tasks.first { $0.id == T.callPlumber.en })
        await repository.setFailure(.throwing(.timeout()))

        let outcome = await lists.applyWhen(.tomorrow, to: [plumber], calendar: calendar)
        #expect(outcome == WhenOutcome(failed: 1))
        #expect(!outcome.succeeded)
        #expect(lists.undo.failure?.canRetry == true)
    }
}
