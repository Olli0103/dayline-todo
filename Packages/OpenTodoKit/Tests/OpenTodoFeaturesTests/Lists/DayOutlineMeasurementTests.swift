import Foundation
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoRepository
import Testing
@testable import OpenTodoFeatures

/// Today and Upcoming with subtasks wherever an outline meets them (U6): open, completed and
/// nested subtasks, a subtask listed by itself on its own date, tasks assigned to someone
/// else, days in and after the fixed week, and planned tasks, some of them waiting.
enum DayOutlineFixture {
    static let calendar = Fixtures.referenceCalendar
    static let now = Fixtures.referenceDate
    /// Wednesday 11 March 2026 (ISO week 11).
    static let today = CalendarDay(Fixtures.referenceDate, in: Fixtures.referenceCalendar)
    /// The user; some tasks of Today and of Upcoming's days are assigned to `other`.
    static let me: UserID = "me"

    /// `count` tasks for Today (every tenth overdue, some in the evening), `count` on the ten
    /// days after today and `max(count / 2, 3)` planned by a time sector (every fourth one
    /// waiting), each fourth one with subtasks.
    static func tasks(count: Int) -> [TaskItem] {
        var tasks: [TaskItem] = []
        func add(
            _ id: String, due: Due? = nil, evening: Bool = false, start: StartValue? = nil, sector: String? = nil,
            parent: String? = nil, completed: Bool = false, assignee: UserID? = nil, position: Int
        ) {
            tasks.append(
                TaskItem(
                    id: TaskID(id), title: id, due: due, start: start, evening: evening,
                    sector: sector.flatMap(TimeSector.init(wireValue:)), completedAt: completed ? now : nil,
                    parentID: parent.map { TaskID($0) }, assigneeID: assignee, createdAt: now,
                    position: Double(position)))
        }
        for index in 0..<count {
            let id = "today-\(index)"
            let day = index.isMultiple(of: 10) ? today.adding(days: -1) : today
            add(id, due: .allDay(day), evening: index % 7 == 3, assignee: index % 5 == 4 ? "other" : nil, position: index)
            if index.isMultiple(of: 4) {
                add("\(id)-open", parent: id, position: 0)
                add("\(id)-done", parent: id, completed: true, position: 1)
                add("\(id)-nested", parent: id, position: 2)
                add("\(id)-nested-child", parent: "\(id)-nested", position: 0)
            }
            if index.isMultiple(of: 8) {
                // Its own date lists it by itself, never under its parent as well.
                add("\(id)-dated", due: .allDay(today), parent: id, position: 3)
            }
        }
        for index in 0..<count {
            let id = "upcoming-\(index)"
            add(
                id, due: .allDay(today.adding(days: 1 + index % 10)), assignee: index % 7 == 6 ? "other" : nil,
                position: index)
            if index.isMultiple(of: 4) {
                add("\(id)-open", parent: id, position: 0)
                add("\(id)-done", parent: id, completed: true, position: 1)
            }
        }
        let sectors = ["2026-W11", "2026-W12", "2026-03"]
        for index in 0..<max(count / 2, 3) {
            let id = "planned-\(index)"
            add(id, start: index % 4 == 3 ? .someday : nil, sector: sectors[index % sectors.count], position: index)
            if index.isMultiple(of: 4) { add("\(id)-open", parent: id, position: 0) }
        }
        return tasks
    }

    /// The branches a window has open: a Today task down to its grandchild, an Upcoming
    /// day's task and a planned task.
    static let expanded: [TaskID] = ["today-0", "today-0-nested", "today-4", "upcoming-0", "planned-0"]

    static func repository(count: Int) async -> FixtureRepository {
        let repository = FixtureRepository(tasks: tasks(count: count), calendar: calendar, now: { now })
        await repository.setTeam(Team(me: me, memberships: []))
        return repository
    }

    /// `true` once a window shows everything of the fixture: Today, Upcoming's days and
    /// planned part, the team, and the subtasks.
    @MainActor
    static func isLoaded(_ lists: TaskLists) -> Bool {
        guard lists.today.hasLoaded, lists.upcoming.hasLoaded, lists.team.team.me == me,
            !lists.upcoming.planned.isEmpty, lists.upcoming.sections.contains(where: { !$0.tasks.isEmpty }),
            let parent = lists.today.tasks.first(where: { $0.id == "today-0" })
        else { return false }
        return lists.tree.rows([parent]).first?.total == 4
    }
}

/// What the screen showed and offered in one pass of its body: the rows on screen, the rows
/// Select mode and the iPad's selection take, and the row IDs of the scroll position, the
/// focus given back after a detail and the list's animation.
struct DayOutlinePass: Equatable {
    var shown: [TaskID]
    var selection: [TaskID]
    var rowIDs: [String]
}

/// How much outline work one pass of the Today and Upcoming screens' bodies does, on the same
/// fixture each time (U6). Counts are exact; `DAYLINE_LARGE_ACCOUNT=1` uses 500 tasks per
/// list and also prints the time of a pass on this machine (a test process in a debug build,
/// not a frame time).
@Suite("Today and Upcoming: outline work per screen pass")
@MainActor
struct DayOutlineMeasurementTests {
    private let large = ProcessInfo.processInfo.environment["DAYLINE_LARGE_ACCOUNT"] == "1"

    /// One window on the fixture, loaded, with ``DayOutlineFixture/expanded`` open, and then
    /// cut off from the repository so that nothing arrives between the passes.
    static func loadedLists(count: Int) async throws -> TaskLists {
        let (lists, run) = makeLists(await DayOutlineFixture.repository(count: count))
        let loaded = await eventually { DayOutlineFixture.isLoaded(lists) }
        run.cancel()
        await run.value
        try #require(loaded)
        for id in DayOutlineFixture.expanded { lists.tree.toggle(id) }
        return lists
    }

    // MARK: The screens before U6

    /// What one evaluation of `TodayScreen.body` read before U6 (App/iOS/ListScreens.swift):
    /// ``TaskLists/todayRows`` for the scaffold's row IDs and again for Select mode, then each
    /// group's outline with a new set of Today's IDs for the rows.
    static func legacyTodayPass(_ lists: TaskLists) -> DayOutlinePass {
        let model = lists.today
        _ = model.phase
        let rowIDs = lists.todayRows.map(\.id.rawValue)
        let selection = lists.todayRows
        var shown: [TaskTree.Row] = []
        for section in model.sections {
            shown += lists.dayRows(section.tasks, among: Set(model.tasks.map(\.id)))
        }
        return DayOutlinePass(shown: shown.map(\.id), selection: selection.map(\.id), rowIDs: rowIDs)
    }

    /// What one evaluation of `UpcomingScreen.body` and of `UpcomingPlannedSections.body`
    /// read before U6, without calendar events: every day's and every planned group's
    /// outline for the selection, then again for the rows.
    static func legacyUpcomingPass(
        _ lists: TaskLists, showingWaiting: Set<SectorPlan.Group> = []
    ) -> DayOutlinePass {
        let model = lists.upcoming
        func visible(_ group: SectorPlanGroup) -> [TaskItem] {
            showingWaiting.contains(group.group) ? group.waiting : group.tasks
        }
        let sections = model.sections(addingEventDays: [])
        let selectable =
            sections.flatMap { lists.dayRows($0.tasks, among: model.listedIDs).map(\.task) }
            + model.planned.flatMap { lists.dayRows(visible($0), among: model.listedIDs).map(\.task) }
        _ = model.phase
        var shown: [TaskTree.Row] = []
        for section in sections where !section.tasks.isEmpty {
            shown += lists.dayRows(section.tasks, among: model.listedIDs)
        }
        for group in model.planned {
            shown += lists.dayRows(visible(group), among: model.listedIDs)
        }
        return DayOutlinePass(
            shown: shown.map(\.id), selection: selectable.map(\.id), rowIDs: selectable.map(\.id.rawValue))
    }

    // MARK: Measurements

    @Test("Today: outline projections per pass of an unchanged list")
    func todayPasses() async throws {
        let count = large ? 500 : 40
        let passes = large ? 1_000 : 20
        let lists = try await Self.loadedLists(count: count)
        let groups = lists.today.sections.count
        try #require(groups == 3)

        let built = lists.tree.rowsBuilt
        let start = ContinuousClock.now
        var last: DayOutlinePass?
        for _ in 0..<passes { last = Self.legacyTodayPass(lists) }
        let elapsed = start.duration(to: .now)
        let projections = lists.tree.rowsBuilt - built
        let rows = try #require(last).shown.count
        print(
            "PERF U6 Today before, \(count) tasks, \(groups) groups, \(rows) rows, \(passes) passes: "
                + "\(projections) outline projections, \(passes * (groups + 2)) sets of Today's IDs"
                + (large ? ", \(elapsed / passes) per pass" : ""))
        #expect(projections == passes * 3 * groups)
    }

    @Test("Upcoming: outline projections per pass of an unchanged list")
    func upcomingPasses() async throws {
        let count = large ? 500 : 40
        let passes = large ? 1_000 : 20
        let lists = try await Self.loadedLists(count: count)
        let days = lists.upcoming.sections.count
        let daysWithTasks = lists.upcoming.sections.filter { !$0.tasks.isEmpty }.count
        let groups = lists.upcoming.planned.count
        try #require(days == 10 && daysWithTasks == 10 && groups == 3)

        let built = lists.tree.rowsBuilt
        let start = ContinuousClock.now
        var last: DayOutlinePass?
        for _ in 0..<passes { last = Self.legacyUpcomingPass(lists) }
        let elapsed = start.duration(to: .now)
        let projections = lists.tree.rowsBuilt - built
        let rows = try #require(last).shown.count
        print(
            "PERF U6 Upcoming before, \(count) tasks a day list, \(days) days, \(groups) planned groups, "
                + "\(rows) rows, \(passes) passes: \(projections) outline projections"
                + (large ? ", \(elapsed / passes) per pass" : ""))
        #expect(projections == passes * (days + daysWithTasks + 2 * groups))
    }

    @Test("Upcoming: its listed IDs while another list is on screen")
    func listedIDsWhileNotRead() async throws {
        let repository = await DayOutlineFixture.repository(count: 40)
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }
        try #require(await eventually { DayOutlineFixture.isLoaded(lists) })
        let builds = lists.upcoming.listedIDsBuilds
        // Changes as a sync's pages bring them, each one awaited, while only Today is read.
        let changes = 10
        for index in 0..<changes {
            let id = TaskID("added-\(index)")
            let task = TaskItem(
                id: id, title: id.rawValue, due: .allDay(DayOutlineFixture.today), createdAt: DayOutlineFixture.now)
            _ = try await repository.perform(.create(id: CommandID("create-\(index)"), task: task))
            try #require(await eventually { lists.today.tasks.contains { $0.id == id } })
        }
        _ = await staysTrue { true }
        let built = lists.upcoming.listedIDsBuilds - builds
        print("PERF U6 Upcoming before, \(changes) changes while Upcoming is not read: \(built) sets of listed IDs")
        #expect(built > 0)
    }
}
