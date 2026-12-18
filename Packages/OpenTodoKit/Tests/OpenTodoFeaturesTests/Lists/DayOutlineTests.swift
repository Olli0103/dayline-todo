import Foundation
import Observation
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoRepository
import Synchronization
import Testing
@testable import OpenTodoFeatures

/// Today's and Upcoming's outlines (``TaskLists/todayOutline``,
/// ``TaskLists/upcomingOutline(showingWaiting:)``, U6): worked out once per state, they show
/// and offer the rows the screens did before, in the same order, through every change, and in
/// each window by itself.
@Suite("Today and Upcoming: one outline per state")
@MainActor
struct DayOutlineTests {
    private typealias Measured = DayOutlineMeasurementTests

    /// A window on the fixture, observing, with nothing open yet.
    private func loaded(_ repository: FixtureRepository) async throws -> (TaskLists, Task<Void, Never>) {
        let (lists, run) = makeLists(repository)
        let loaded = await eventually { DayOutlineFixture.isLoaded(lists) }
        if !loaded { run.cancel() }
        try #require(loaded)
        return (lists, run)
    }

    /// Today and Upcoming (with `showingWaiting`) show and offer what they did before U6, the
    /// rows, the selection, the iPad's keys and the focus in one order, and the Mac's rows
    /// (``TaskLists/todayRows``) are the same.
    private func expectSameRows(
        _ lists: TaskLists, showingWaiting: Set<SectorPlan.Group> = [], _ comment: Comment,
        sourceLocation: SourceLocation = #_sourceLocation
    ) {
        let today = Measured.todayPass(lists)
        #expect(today == Measured.legacyTodayPass(lists), comment, sourceLocation: sourceLocation)
        #expect(today.agrees, comment, sourceLocation: sourceLocation)
        #expect(lists.todayOutline.taskIDs == lists.todayRows.map(\.id), comment, sourceLocation: sourceLocation)
        let upcoming = Measured.upcomingPass(lists, showingWaiting: showingWaiting)
        #expect(
            upcoming == Measured.legacyUpcomingPass(lists, showingWaiting: showingWaiting), comment,
            sourceLocation: sourceLocation)
        #expect(upcoming.agrees, comment, sourceLocation: sourceLocation)
    }

    @Test("Reading again works nothing out; each part of the state works it out once more")
    func buildsOncePerState() async throws {
        let (lists, run) = try await loaded(await DayOutlineFixture.repository(count: 12))
        run.cancel()
        await run.value
        _ = (lists.todayOutline, lists.upcomingOutline(showingWaiting: []))
        var builds = lists.outlines.builds
        for _ in 0..<5 { _ = (lists.todayOutline, lists.upcomingOutline(showingWaiting: [])) }
        #expect(lists.outlines.builds == builds)

        // A branch opened: both lists, once each.
        lists.tree.toggle("today-0")
        for _ in 0..<5 { _ = (lists.todayOutline, lists.upcomingOutline(showingWaiting: [])) }
        #expect(lists.outlines.builds == builds + 2)
        builds = lists.outlines.builds

        // The waiting tasks of a group: Upcoming only.
        for _ in 0..<5 { _ = (lists.todayOutline, lists.upcomingOutline(showingWaiting: [.thisWeek])) }
        #expect(lists.outlines.builds == builds + 1)
        builds = lists.outlines.builds

        // "Show tasks assigned to others", at once: both lists.
        let shows = lists.team.setShowsOthersTasks(true)
        for _ in 0..<5 { _ = (lists.todayOutline, lists.upcomingOutline(showingWaiting: [.thisWeek])) }
        #expect(lists.outlines.builds == builds + 2)
        await shows.value
    }

    @Test("Subtasks opened and closed, completed, a sort, a move and a sync give the rows of before")
    func sameRowsThroughChanges() async throws {
        let repository = await DayOutlineFixture.repository(count: 24)
        let (lists, run) = try await loaded(repository)
        defer { run.cancel() }
        expectSameRows(lists, "collapsed")

        // Open down to a grandchild, in Today, on a day and in the planned part.
        for id in DayOutlineFixture.expanded { lists.tree.toggle(id) }
        expectSameRows(lists, "expanded")
        #expect(lists.todayOutline.taskIDs.contains("today-0-nested-child"))
        #expect(lists.todayOutline.taskIDs.filter { $0 == "today-0-dated" }.count == 1, "Listed once, by itself")
        #expect(lists.upcomingOutline(showingWaiting: []).taskIDs.contains("planned-0-open"))
        // The waiting tasks of each group.
        for group in lists.upcoming.planned.map(\.group) {
            expectSameRows(lists, showingWaiting: [group], "waiting tasks of \(group)")
        }

        // Closed again: the subtasks leave every part.
        lists.tree.toggle("today-0")
        expectSameRows(lists, "closed")
        #expect(!lists.todayOutline.taskIDs.contains("today-0-open"))

        // A subtask completed: it leaves the rows, its parent counts it.
        lists.tree.toggle("today-0")
        let open = try #require(await repository.task("today-0-open"))
        #expect(
            await lists.undo.perform(.complete(open, at: DayOutlineFixture.now), action: .completed(title: open.title)))
        #expect(
            await eventually { lists.todayOutline.sections.flatMap(\.rows).first { $0.id == "today-0" }?.done == 2 })
        #expect(!lists.todayOutline.taskIDs.contains("today-0-open"))
        expectSameRows(lists, "a subtask completed")

        // Another order, chosen on another device.
        let order = lists.todayOutline.taskIDs
        await repository.setDayOrder(
            DayOrderSettings(
                sortBy: "title", sortDirection: "desc", upcomingSortBy: "title", upcomingSortDirection: "desc"))
        #expect(await eventually { lists.todayOutline.taskIDs != order })
        expectSameRows(lists, "sorted by title, descending")

        // A task moved to another day, here and by a sync.
        let moved = try #require(lists.upcoming.sections.first?.tasks.first)
        let day = DayOutlineFixture.today.adding(days: 3)
        #expect(await lists.drop(moved, onDay: day))
        #expect(
            await eventually {
                lists.upcomingOutline(showingWaiting: []).rows(of: .day(day)).contains { $0.id == moved.id }
            })
        expectSameRows(lists, "moved to another day")
        var synced = try #require(await repository.task("upcoming-0"))
        synced.due = .allDay(DayOutlineFixture.today)
        await repository.receiveRevision(synced)
        // Today and Upcoming each observe the store: one can hear of the sync before the other.
        #expect(
            await eventually {
                lists.todayOutline.taskIDs.contains("upcoming-0")
                    && !lists.upcomingOutline(showingWaiting: []).taskIDs.contains("upcoming-0")
            })
        expectSameRows(lists, "moved to today by a sync")

        // Others' tasks shown, and hidden again.
        await lists.team.setShowsOthersTasks(true).value
        #expect(lists.todayOutline.taskIDs.contains("today-4"))
        expectSameRows(lists, "others' tasks shown")
        await lists.team.setShowsOthersTasks(false).value
        #expect(!lists.todayOutline.taskIDs.contains("today-4"))
        expectSameRows(lists, "others' tasks hidden")
    }

    @Test(
        "A view that reads a kept outline is told of the next change of what it shows",
        arguments: OutlineChange.allCases)
    func observesWhenKept(_ change: OutlineChange) async throws {
        let repository = await DayOutlineFixture.repository(count: 12)
        let (lists, run) = try await loaded(repository)
        defer { run.cancel() }
        _ = (lists.todayOutline, lists.upcomingOutline(showingWaiting: []))
        let builds = lists.outlines.builds
        let changed = Mutex((today: false, upcoming: false))
        // Both kept: the read works nothing out, and must still follow what they show.
        withObservationTracking {
            _ = lists.todayOutline
        } onChange: {
            changed.withLock { $0.today = true }
        }
        withObservationTracking {
            _ = lists.upcomingOutline(showingWaiting: [])
        } onChange: {
            changed.withLock { $0.upcoming = true }
        }
        #expect(lists.outlines.builds == builds)

        func rename(_ id: TaskID) async throws {
            var task = try #require(await repository.task(id))
            task.title = "Renamed on another device"
            await repository.receiveRevision(task)
        }
        switch change {
        case .branch:
            lists.tree.toggle("today-0")
        case .subtasks:
            // The subtasks alone, as their observation delivers them: no list changes with them.
            let subtasks = DayOutlineFixture.tasks(count: 12).filter { $0.parentID != nil }.map { task in
                var task = task
                if task.id == "today-0-open" { task.title = "Renamed on another device" }
                return task
            }
            lists.tree.update(subtasks)
        case .todayTask:
            try await rename("today-1")
        case .dayTask:
            try await rename("upcoming-1")
        case .plannedTask:
            try await rename("planned-1")
        case .othersTasks:
            lists.team.setShowsOthersTasks(true)
        }
        #expect(
            await eventually {
                changed.withLock { $0.today == change.changesToday && $0.upcoming == change.changesUpcoming }
            })
        // Nothing else follows; a list that did not change is not told.
        #expect(
            await staysTrue {
                changed.withLock { $0.today == change.changesToday && $0.upcoming == change.changesUpcoming }
            })
    }

    enum OutlineChange: CaseIterable {
        /// A branch opened in this window.
        case branch
        /// A subtask's title changed, and nothing else.
        case subtasks
        /// A task of Today renamed by a sync.
        case todayTask
        /// A task on a day of Upcoming renamed by a sync.
        case dayTask
        /// A planned task renamed by a sync: Upcoming's days stay as they are.
        case plannedTask
        /// "Show tasks assigned to others".
        case othersTasks

        var changesToday: Bool { self != .dayTask && self != .plannedTask }
        var changesUpcoming: Bool { self != .todayTask }
    }

    @Test("Upcoming's planned part and listed IDs follow a change of the planned tasks alone")
    func plannedChangeAlone() async throws {
        let repository = await DayOutlineFixture.repository(count: 12)
        let (lists, run) = try await loaded(repository)
        defer { run.cancel() }
        let upcoming = lists.upcoming
        _ = (upcoming.planned, upcoming.listedIDs)
        let changed = Mutex((planned: false, listed: false))
        withObservationTracking {
            _ = upcoming.planned
        } onChange: {
            changed.withLock { $0.planned = true }
        }
        withObservationTracking {
            _ = upcoming.listedIDs
        } onChange: {
            changed.withLock { $0.listed = true }
        }
        let added = TaskItem(
            id: "planned-added", title: "Planned", sector: TimeSector(wireValue: "2026-W11"),
            createdAt: DayOutlineFixture.now, position: 100)
        _ = try await repository.perform(.create(id: "create-planned", task: added))
        #expect(await eventually { changed.withLock { $0.planned && $0.listed } })
        #expect(await eventually { upcoming.planned.contains { $0.tasks.contains { $0.id == "planned-added" } } })
        #expect(upcoming.listedIDs.contains("planned-added"))
        #expect(lists.upcomingOutline(showingWaiting: []).taskIDs.contains("planned-added"))
    }

    @Test("Each window keeps its own outline; a change reaches both")
    func twoWindows() async throws {
        let repository = await DayOutlineFixture.repository(count: 12)
        let (first, firstRun) = try await loaded(repository)
        defer { firstRun.cancel() }
        let (second, secondRun) = try await loaded(repository)
        defer { secondRun.cancel() }

        first.tree.toggle("today-0")
        first.tree.toggle("upcoming-0")
        let secondBuilds = second.outlines.builds
        _ = (second.todayOutline, second.upcomingOutline(showingWaiting: []))
        #expect(first.todayOutline.taskIDs.contains("today-0-open"))
        #expect(!second.todayOutline.taskIDs.contains("today-0-open"))
        #expect(first.upcomingOutline(showingWaiting: []).taskIDs.contains("upcoming-0-open"))
        #expect(!second.upcomingOutline(showingWaiting: []).taskIDs.contains("upcoming-0-open"))
        expectSameRows(first, "first window")
        expectSameRows(second, "second window")
        // Opening a branch in the first window works nothing out in the second.
        first.tree.toggle("today-4")
        _ = (second.todayOutline, second.upcomingOutline(showingWaiting: []))
        #expect(second.outlines.builds == secondBuilds + 2)

        // A sync renames a task and adds one: both windows show it, each with its own branches.
        var renamed = try #require(await repository.task("today-1"))
        renamed.title = "Renamed on another device"
        await repository.receiveRevision(renamed)
        let added = TaskItem(
            id: "added", title: "Added", due: .allDay(DayOutlineFixture.today), createdAt: DayOutlineFixture.now)
        _ = try await repository.perform(.create(id: "create-added", task: added))
        for lists in [first, second] {
            #expect(
                await eventually {
                    lists.todayOutline.taskIDs.contains("added")
                        && lists.todayOutline.tasks.contains { $0.title == "Renamed on another device" }
                })
            expectSameRows(lists, "after the sync")
        }
        #expect(first.todayOutline.taskIDs.contains("today-0-open"))
        #expect(!second.todayOutline.taskIDs.contains("today-0-open"))
    }
}
