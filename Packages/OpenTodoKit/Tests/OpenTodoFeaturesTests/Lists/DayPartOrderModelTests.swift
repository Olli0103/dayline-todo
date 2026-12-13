import Foundation
import Testing
import OpenTodoFeatures
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoRepository

/// Issue #166: Today and Upcoming list a day's tasks in the due order by part of the day
/// while the account has day parts on: "the tasks of one day SHALL be listed by part of
/// the day, in the order Time of day groups them: tasks with neither a part nor a due time
/// first, then Morning, Afternoon and This Evening … Within a part, tasks with a due time
/// SHALL come by time, then those without, then by the existing tie-breaks. This SHALL
/// apply in Upcoming's days, in Today under every grouping … It SHALL apply only while day
/// parts are on; with them off, the order SHALL be as before" (upstream
/// openspec/specs/day-parts/spec.md v1.15.0, "Part of the day in the due order").
@MainActor
@Suite("Today and Upcoming: due order by part of the day")
struct DayPartOrderModelTests {
    private let calendar = Fixtures.referenceCalendar
    private var today: CalendarDay { CalendarDay(Fixtures.referenceDate, in: calendar) }

    /// One day's tasks, listed by position in the opposite order of their parts.
    private func tasks(on day: CalendarDay, prefix: String) -> [TaskItem] {
        func task(_ name: String, position: Double, due: Due, part: DayPart? = nil) -> TaskItem {
            TaskItem(
                id: TaskID("\(prefix)-\(name)"), title: name, due: due, dayPart: part,
                createdAt: Fixtures.referenceDate, position: position)
        }
        return [
            task("afternoon", position: 1, due: .allDay(day), part: .afternoon),
            task("morning-untimed", position: 2, due: .allDay(day), part: .morning),
            task("morning-at-8", position: 3, due: .floating(day, hour: 8), part: .morning),
            task("none", position: 4, due: .allDay(day)),
        ]
    }

    private func repository() -> FixtureRepository {
        FixtureRepository(
            projects: [], tasks: tasks(on: today, prefix: "today") + tasks(on: today.adding(days: 1), prefix: "next"),
            calendar: calendar, now: { Fixtures.referenceDate })
    }

    private let byPart = ["none", "morning-at-8", "morning-untimed", "afternoon"]

    @Test("Off: the repository's order; on: by part, timed before untimed within a part; off again: back")
    func todayOrder() async {
        let repository = repository()
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }
        let unordered = await repository.todaySnapshot().today.map(\.id)
        #expect(await eventually { lists.today.buckets.today.map(\.id) == unordered })
        #expect(!lists.today.usesDayParts)
        #expect(unordered != byPart.map { TaskID("today-\($0)") }, "The fixture order differs from the part order")

        await repository.setGroupsTodayByDayPart(true)
        #expect(await eventually { lists.today.buckets.today.map(\.id) == byPart.map { TaskID("today-\($0)") } })
        #expect(lists.today.usesDayParts)
        #expect(
            lists.today.buckets.today.map(\.id)
                == (await repository.todaySnapshot()).orderedByDayPart(calendar: calendar).today.map(\.id))

        await repository.setGroupsTodayByDayPart(false)
        #expect(await eventually { lists.today.buckets.today.map(\.id) == unordered })
    }

    @Test("Upcoming days follow the same order while day parts are on")
    func upcomingOrder() async throws {
        let repository = repository()
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }
        let tomorrow = today.adding(days: 1)
        func ids() -> [TaskID]? { lists.upcoming.days.first { $0.day == tomorrow }?.tasks.map(\.id) }
        let unordered = await repository.upcomingSnapshot().first { $0.day == tomorrow }?.tasks.map(\.id)
        #expect(await eventually { ids() != nil && ids() == unordered })

        await repository.setGroupsTodayByDayPart(true)
        #expect(await eventually { ids() == byPart.map { TaskID("next-\($0)") } })

        // A part set from the list moves the task: Afternoon, after the other afternoon
        // task by position.
        let current = try #require(await repository.task("next-none"))
        try await repository.perform(try #require(Command.setPartOfDay(current, to: .afternoon)))
        let expected = ["morning-at-8", "morning-untimed", "afternoon", "none"].map { TaskID("next-\($0)") }
        #expect(await eventually { ids() == expected })
    }
}
