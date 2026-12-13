import Foundation
import OpenTodoFeatures
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoRepository
import Testing

/// Today and Tomorrow in the When picker and Quick Add begin at the account's day start
/// (`user_prefs.day_start`, issue #139), as the Today list does: with 04:30, at 02:00 on
/// Thursday Today is still Wednesday.
@Suite("When: day start")
@MainActor
struct WhenDayStartTests {
    /// Berlin, with a German week (Monday first).
    private var calendar: Calendar {
        var calendar = Fixtures.referenceCalendar
        calendar.locale = Locale(identifier: "de_DE")
        return calendar
    }

    /// `hour:minute` Berlin time on `day` March 2026 (Wednesday the 11th is the reference day).
    private func date(_ day: Int, _ hour: Int, _ minute: Int = 0) throws -> Date {
        try #require(calendar.date(from: DateComponents(year: 2026, month: 3, day: day, hour: hour, minute: minute)))
    }

    private func day(_ day: Int) -> CalendarDay { CalendarDay(year: 2026, month: 3, day: day) }

    // MARK: - Planner

    @Test("Before a 04:30 day start, Today is still the previous day")
    func plannerBeforeDayStart() throws {
        let planner = WhenPlanner(now: try date(12, 2), calendar: calendar, dayStartMinutes: 270)
        #expect(planner.today == day(11))
        #expect(planner.day(for: .today) == day(11))
        #expect(planner.day(for: .thisEvening) == day(11))
        #expect(planner.day(for: .tomorrow) == day(12))
        #expect(planner.day(for: .weekend) == day(14), "The Saturday after Wednesday")
        #expect(planner.day(for: .nextWeek) == day(16), "The Monday after Wednesday")
        #expect(planner.dayNow == (try date(11, 21, 30)))
    }

    @Test("From a 04:30 day start on, Today is the calendar day")
    func plannerAfterDayStart() throws {
        for (hour, minute) in [(4, 30), (5, 0), (23, 59)] {
            let planner = WhenPlanner(now: try date(12, hour, minute), calendar: calendar, dayStartMinutes: 270)
            #expect(planner.today == day(12), "\(hour):\(minute)")
            #expect(planner.day(for: .tomorrow) == day(13))
        }
        let midnight = WhenPlanner(now: try date(12, 2), calendar: calendar)
        #expect(midnight.today == day(12), "Without a day start the day begins at midnight")
    }

    @Test("Before the day start the weekday is the previous day's: never two choices for one day")
    func plannerWeekdayBeforeDayStart() throws {
        // 02:00 on Saturday 14 March is still Friday: Tomorrow is Saturday, so Weekend
        // (Saturday) is left out, as on any Friday.
        let planner = WhenPlanner(now: try date(14, 2), calendar: calendar, dayStartMinutes: 270)
        #expect(planner.day(for: .weekend) == day(14))
        #expect(planner.options().map(\.choice) == [.today, .thisEvening, .tomorrow, .nextWeek, .someday])
        // 02:00 on Monday 16 March is still Sunday: Next Week is this Monday.
        #expect(WhenPlanner(now: try date(16, 2), calendar: calendar, dayStartMinutes: 270).nextWeekDay == day(16))
    }

    @Test("Is current: a task due on the previous calendar day is planned for Today before the day start")
    func plannerIsCurrent() throws {
        let planner = WhenPlanner(now: try date(12, 2), calendar: calendar, dayStartMinutes: 270)
        let task = TaskItem(id: "t", title: "Water the plants", due: .allDay(day(11)), createdAt: try date(10, 9))
        #expect(planner.isCurrent(.today, for: task))
        #expect(!planner.isCurrent(.tomorrow, for: task))
        #expect(planner.command(for: task, choice: .today) == nil, "Already planned for Today")
    }

    // MARK: - Repository, lists and Quick Add

    /// A repository at `now` with a 04:30 day start, and one open Inbox task without a due
    /// date.
    private func repository(at now: Date) -> (FixtureRepository, TaskItem) {
        let task = TaskItem(id: "t", title: "Water the plants", createdAt: now.addingTimeInterval(-86_400))
        let repository = FixtureRepository(tasks: [task], calendar: calendar, now: { now }, dayStartMinutes: 270)
        return (repository, task)
    }

    @Test("When picker at 02:00: Today keeps the task in the Today list; Tomorrow is the calendar day")
    func listsApplyWhen() async throws {
        let now = try date(12, 2)
        let (repository, task) = repository(at: now)
        #expect(repository.dayStartMinutes == 270)
        let lists = TaskLists(repository: repository, toastDuration: .seconds(60), now: { now }, calendar: calendar)
        let run = Task { await lists.run() }
        defer { run.cancel() }

        #expect(await lists.applyWhen(.today, to: [task], calendar: calendar) == WhenOutcome(changed: 1))
        #expect(await repository.task(task.id)?.due == .allDay(day(11)))
        #expect(await eventually { lists.today.buckets.today.contains { $0.id == task.id } })
        #expect(lists.today.buckets.overdue.isEmpty, "Not overdue: it is still the 11th")

        let planned = try #require(await repository.task(task.id))
        #expect(await lists.applyWhen(.tomorrow, to: [planned], calendar: calendar) == WhenOutcome(changed: 1))
        #expect(await repository.task(task.id)?.due == .allDay(day(12)))
    }

    @Test("Quick Add at 02:00: captured from Today it is due on the day the Today list shows")
    func quickAdd() async throws {
        let now = try date(12, 2)
        let (repository, _) = repository(at: now)
        let lists = TaskLists(repository: repository, toastDuration: .seconds(60), now: { now }, calendar: calendar)
        let model = QuickAddModel(
            repository: repository, projects: lists.projects, store: InMemoryQuickAddDraftStore(),
            calendar: calendar, now: { now })
        #expect(model.today == day(11))
        #expect(model.tomorrow == day(12))
        #expect(model.dayNow == (try date(11, 21, 30)))

        model.present(in: .today)
        #expect(model.due == .allDay(day(11)))
        model.applyWhen(.tomorrow)
        #expect(model.due == .allDay(day(12)))
        model.applyWhen(.thisEvening)
        #expect(model.due == .allDay(day(11)))
        #expect(model.evening)
    }
}
