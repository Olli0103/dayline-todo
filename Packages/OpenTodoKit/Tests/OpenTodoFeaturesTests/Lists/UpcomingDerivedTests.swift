import Foundation
import Observation
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoRepository
import Synchronization
import Testing
@testable import OpenTodoFeatures

/// What Upcoming derives from its rows (days, sections, week strip, planned groups) is built
/// once per state of the list, and never answers for an earlier state.
@Suite("Upcoming: derived rows")
@MainActor
struct UpcomingDerivedTests {
    private static let today = CalendarDay(Fixtures.referenceDate, in: Fixtures.referenceCalendar)
    private static let tomorrow = today.adding(days: 1)

    private static func task(
        _ id: String, due: Due? = nil, sector: String? = nil, assignee: UserID? = nil
    ) -> TaskItem {
        var task = TaskItem(
            id: TaskID(id), title: id, due: due, sector: sector.flatMap(TimeSector.init(wireValue:)),
            createdAt: Fixtures.referenceDate, position: 1)
        task.assigneeID = assignee
        return task
    }

    private let repository = FixtureRepository(
        tasks: [
            task("mine", due: .allDay(tomorrow)), task("theirs", due: .allDay(tomorrow), assignee: "other"),
            task("planned", sector: "2026-W11"),
        ],
        calendar: Fixtures.referenceCalendar, now: { Fixtures.referenceDate }, weekStart: .monday)

    private func loaded() async -> (TaskLists, Task<Void, Never>) {
        await repository.setTeam(Team(me: "me", memberships: []))
        let (lists, run) = makeLists(repository)
        #expect(
            await eventually {
                lists.upcoming.hasLoaded && lists.team.team.me == "me" && lists.upcoming.weekStart == .monday
                    && lists.upcoming.tasks.count == 2
            })
        return (lists, run)
    }

    private func readAll(_ upcoming: UpcomingModel) {
        _ = (upcoming.days, upcoming.planned, upcoming.sections, upcoming.stripDays, upcoming.tasks, upcoming.phase)
    }

    @Test("Reading the list again builds nothing")
    func readsOnce() async {
        let (lists, run) = await loaded()
        // Nothing may arrive between the reads.
        run.cancel()
        await run.value
        readAll(lists.upcoming)
        let count = lists.upcoming.derivedBuildCount
        for _ in 0..<10 { readAll(lists.upcoming) }
        #expect(lists.upcoming.derivedBuildCount == count)
    }

    @Test("Others' tasks, the week start and a change each give the rows of now")
    func followsInputs() async {
        let (lists, run) = await loaded()
        defer { run.cancel() }
        let upcoming = lists.upcoming
        #expect(upcoming.tasks.map(\.id) == ["mine", "planned"])
        #expect(upcoming.stripDays.first?.taskCount == 1)
        #expect(upcoming.planned.map(\.group) == [.thisWeek])

        // The switch applies at once, before the repository sends the rows again.
        let shows = lists.team.setShowsOthersTasks(true)
        #expect(Set(upcoming.tasks.map(\.id)) == ["mine", "theirs", "planned"])
        #expect(upcoming.stripDays.first?.taskCount == 2)
        #expect(upcoming.sections.first?.tasks.count == 2)
        await shows.value

        let mine = Self.task("mine", due: .allDay(Self.tomorrow))
        #expect(
            await lists.undo.perform(
                .complete(mine, at: Fixtures.referenceDate), action: .completed(title: mine.title)))
        #expect(await eventually { upcoming.tasks.map(\.id) == ["theirs", "planned"] })
        #expect(upcoming.stripDays.first?.taskCount == 1)
    }

    @Test("A reader of rows that were built already is still told of the next change")
    func observesWhenBuilt() async throws {
        let (lists, run) = await loaded()
        defer { run.cancel() }
        readAll(lists.upcoming)
        let changed = Mutex(false)
        withObservationTracking {
            _ = lists.upcoming.sections
        } onChange: {
            changed.withLock { $0 = true }
        }
        _ = try await repository.perform(.create(id: "add-new", task: Self.task("new", due: .allDay(Self.tomorrow))))
        #expect(await eventually { changed.withLock { $0 } })
        #expect(await eventually { lists.upcoming.sections.first?.tasks.count == 2 })
    }
}
