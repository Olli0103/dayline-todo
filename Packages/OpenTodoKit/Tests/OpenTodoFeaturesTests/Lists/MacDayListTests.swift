import Foundation
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoRepository
import Testing
@testable import OpenTodoFeatures

/// What one pass of a Mac window's bodies over Today or Upcoming takes (App/macOS/MacTaskList.swift,
/// App/macOS/MacRootView.swift): the rows the list column shows, the column's own rows and the
/// window's rows.
struct MacWindowPass: Equatable {
    /// The rows the list column shows, group after group.
    var shown: [TaskID]
    /// `MacTaskListColumn.visibleRows`: the list's selection, ⌘C, ⌫ and the context menu, the
    /// reveal of the selected row, the list's animation and a drag.
    var column: [TaskID]
    /// `MacShell.visibleTasks`: the Task menu, Services, the inspector's task and count, and
    /// the selection after a removal.
    var window: [TaskID]

    /// `true` when the column and the window take the rows the list shows, in its order, each
    /// row once.
    var agrees: Bool { column == shown && window == shown && Set(shown).count == shown.count }
}

/// The reads of one pass of a Mac window over Today and Upcoming, before and since the Mac
/// takes the window's outline: one evaluation of `MacTaskListColumn.body` and one of
/// `MacShell.body`, with one row selected, the inspector open, no banner and no search.
///
/// The column reads its rows for the reveal of the selected row (`onChange` of their IDs),
/// for each group's rows, for the list's animation and for Edit › Copy and Edit › Delete
/// (`selectedTasks`). The window reads them for the inspector's task and count, the column's
/// `menuTasks`, the menu bar (`windowMenu`), and in Upcoming for the subtitle.
@MainActor
enum MacWindowReads {
    // MARK: Before

    /// Today as the Mac read it before (fa88bbbb): ``TaskLists/todayRows`` for every read of
    /// the rows, each with a new set of Today's IDs and every group's outline, and each group's
    /// outline once more, with another set, for its rows.
    static func legacyToday(_ lists: TaskLists, selection: Set<TaskID>) -> MacWindowPass {
        // The column.
        let revealed = lists.todayRows.map(\.id)
        var shown: [TaskTree.Row] = []
        for section in lists.today.sections {
            shown += lists.dayRows(section.tasks, among: Set(lists.today.tasks.map(\.id)))
        }
        _ = lists.todayRows.map(\.id)  // The list's animation.
        _ = BulkSelection(selection, in: lists.todayRows)  // Edit › Copy.
        _ = BulkSelection(selection, in: lists.todayRows)  // Edit › Delete.
        // The window.
        _ = lists.todayRows.first { selection.contains($0.id) }  // The inspector's task.
        _ = BulkSelection(selection, in: lists.todayRows).count  // The inspector's count.
        _ = BulkSelection(selection, in: lists.todayRows)  // The column's menuTasks.
        let window = lists.todayRows  // The menu bar.
        return MacWindowPass(shown: shown.map(\.id), column: revealed, window: window.map(\.id))
    }

    /// Upcoming as the Mac read it before (fa88bbbb), without calendar events:
    /// ``TaskLists/upcomingRows`` for every read of the rows (every day's outline and both
    /// halves of every planned group, its available tasks and its waiting ones, whichever it
    /// shows), and each group's outline once more for its rows.
    static func legacyUpcoming(
        _ lists: TaskLists, showingWaiting: Set<SectorPlan.Group>, selection: Set<TaskID>
    ) -> MacWindowPass {
        let model = lists.upcoming
        // The column.
        let revealed = lists.upcomingRows.map(\.id)
        var shown: [TaskTree.Row] = []
        for section in model.sections(addingEventDays: []) where !section.tasks.isEmpty {
            shown += lists.dayRows(section.tasks, among: model.listedIDs)
        }
        for group in model.planned {
            shown += lists.dayRows(
                showingWaiting.contains(group.group) ? group.waiting : group.tasks, among: model.listedIDs)
        }
        _ = lists.upcomingRows.map(\.id)  // The list's animation.
        _ = BulkSelection(selection, in: lists.upcomingRows)  // Edit › Copy.
        _ = BulkSelection(selection, in: lists.upcomingRows)  // Edit › Delete.
        // The window.
        _ = lists.upcomingRows.first { selection.contains($0.id) }  // The inspector's task.
        _ = BulkSelection(selection, in: lists.upcomingRows).count  // The inspector's count.
        _ = lists.upcomingRows.count  // The subtitle.
        _ = BulkSelection(selection, in: lists.upcomingRows)  // The column's menuTasks.
        let window = lists.upcomingRows  // The menu bar.
        return MacWindowPass(shown: shown.map(\.id), column: revealed, window: window.map(\.id))
    }

    /// The rows ← and → looked up before (`outlineEntries`, read on a key press only).
    static func legacyKeyRows(
        _ lists: TaskLists, upcoming: Bool, showingWaiting: Set<SectorPlan.Group> = []
    ) -> [TaskTree.Row] {
        guard upcoming else {
            let ids = Set(lists.today.tasks.map(\.id))
            return lists.today.sections.flatMap { lists.dayRows($0.tasks, among: ids) }
        }
        let model = lists.upcoming
        let groups =
            model.sections.map(\.tasks)
            + model.planned.map { showingWaiting.contains($0.group) ? $0.waiting : $0.tasks }
        return groups.flatMap { lists.dayRows($0, among: model.listedIDs) }
    }

    // MARK: Since

    /// Today as the Mac reads it now: ``TaskLists/todayOutline`` for every read.
    static func today(_ lists: TaskLists, selection: Set<TaskID>) -> MacWindowPass {
        let revealed = lists.todayOutline.tasks.map(\.id)
        var shown: [TaskTree.Row] = []
        for section in lists.todayOutline.sections {
            shown += section.rows
        }
        _ = lists.todayOutline.tasks.map(\.id)
        _ = BulkSelection(selection, in: lists.todayOutline.tasks)
        _ = BulkSelection(selection, in: lists.todayOutline.tasks)
        _ = lists.todayOutline.tasks.first { selection.contains($0.id) }
        _ = BulkSelection(selection, in: lists.todayOutline.tasks).count
        _ = BulkSelection(selection, in: lists.todayOutline.tasks)
        let window = lists.todayOutline.tasks
        return MacWindowPass(shown: shown.map(\.id), column: revealed, window: window.map(\.id))
    }

    /// Upcoming as the Mac reads it now, without calendar events:
    /// ``TaskLists/upcomingOutline(showingWaiting:)`` with the window's waiting groups
    /// (`MacShownTasks.upcomingWaiting`) for every read.
    static func upcoming(
        _ lists: TaskLists, showingWaiting: Set<SectorPlan.Group>, selection: Set<TaskID>
    ) -> MacWindowPass {
        let model = lists.upcoming
        func outline() -> DayOutline<UpcomingOutlineGroup> { lists.upcomingOutline(showingWaiting: showingWaiting) }
        let revealed = outline().tasks.map(\.id)
        let rows = outline()
        var shown: [TaskTree.Row] = []
        for section in model.sections(addingEventDays: []) where !section.tasks.isEmpty {
            shown += rows.rows(of: .day(section.day))
        }
        for group in model.planned {
            shown += rows.rows(of: .planned(group.group))
        }
        _ = outline().tasks.map(\.id)
        _ = BulkSelection(selection, in: outline().tasks)
        _ = BulkSelection(selection, in: outline().tasks)
        _ = outline().tasks.first { selection.contains($0.id) }
        _ = BulkSelection(selection, in: outline().tasks).count
        _ = outline().tasks.count
        _ = BulkSelection(selection, in: outline().tasks)
        let window = outline().tasks
        return MacWindowPass(shown: shown.map(\.id), column: revealed, window: window.map(\.id))
    }
}

/// How much outline work one pass of a Mac window over Today and Upcoming does, on the fixture
/// of ``DayOutlineMeasurementTests`` (U6). Counts are exact; `DAYLINE_LARGE_ACCOUNT=1` uses 500
/// tasks per list and also prints the time of a pass on this machine (a test process in a debug
/// build, not a frame time).
@Suite("Mac Today and Upcoming: outline work per window pass")
@MainActor
struct MacDayListMeasurementTests {
    private let large = ProcessInfo.processInfo.environment["DAYLINE_LARGE_ACCOUNT"] == "1"

    @Test("Today: outline projections per window pass of an unchanged list")
    func todayPasses() async throws {
        let count = large ? 500 : 40
        let passes = large ? 1_000 : 20
        let lists = try await DayOutlineMeasurementTests.loadedLists(count: count)
        let groups = lists.today.sections.count
        try #require(groups == 3)
        let selection: Set<TaskID> = ["today-1"]

        let before = try measure(lists, passes) { _ in MacWindowReads.legacyToday(lists, selection: selection) }
        // Eight reads of the rows, each every group's outline, and each group's rows.
        let reads = 8
        print(
            "PERF U6 Mac Today before, \(count) tasks, \(groups) groups, \(before.rows) rows, \(passes) passes: "
                + "\(before.projections) outline projections, \(passes * (reads + groups)) sets of Today's IDs"
                + (large ? ", \(before.elapsed / passes) per pass" : ""))
        #expect(before.projections == passes * (reads + 1) * groups)

        let builds = lists.outlines.builds
        let after = try measure(lists, passes) { _ in MacWindowReads.today(lists, selection: selection) }
        print(
            "PERF U6 Mac Today after, \(count) tasks, \(groups) groups, \(after.rows) rows, \(passes) passes: "
                + "\(after.projections) outline projections, \(lists.outlines.builds - builds) set of Today's IDs"
                + (large ? ", \(after.elapsed / passes) per pass" : ""))
        #expect(after.projections == groups)
        #expect(lists.outlines.builds - builds == 1)
        #expect(after.last == before.last, "Today showed and offered the rows it shows")
        #expect(after.last.agrees)
    }

    @Test("Upcoming: outline projections per window pass of an unchanged list")
    func upcomingPasses() async throws {
        let count = large ? 500 : 40
        let passes = large ? 1_000 : 20
        let lists = try await DayOutlineMeasurementTests.loadedLists(count: count)
        let days = lists.upcoming.sections.count
        let daysWithTasks = lists.upcoming.sections.filter { !$0.tasks.isEmpty }.count
        let groups = lists.upcoming.planned.count
        try #require(days == 10 && daysWithTasks == 10 && groups == 3)
        let selection: Set<TaskID> = ["upcoming-1"]

        let before = try measure(lists, passes) { _ in
            MacWindowReads.legacyUpcoming(lists, showingWaiting: [], selection: selection)
        }
        // Nine reads of the rows, each every day's outline and both halves of every planned
        // group, and each group's rows.
        let reads = 9
        print(
            "PERF U6 Mac Upcoming before, \(count) tasks a day list, \(days) days, \(groups) planned groups, "
                + "\(before.rows) rows, \(passes) passes: \(before.projections) outline projections"
                + (large ? ", \(before.elapsed / passes) per pass" : ""))
        #expect(before.projections == passes * (reads * (days + 2 * groups) + daysWithTasks + groups))

        let builds = lists.outlines.builds
        let after = try measure(lists, passes) { _ in
            MacWindowReads.upcoming(lists, showingWaiting: [], selection: selection)
        }
        print(
            "PERF U6 Mac Upcoming after, \(count) tasks a day list, \(days) days, \(groups) planned groups, "
                + "\(after.rows) rows, \(passes) passes: \(after.projections) outline projections"
                + (large ? ", \(after.elapsed / passes) per pass" : ""))
        #expect(after.projections == daysWithTasks + groups)
        #expect(lists.outlines.builds - builds == 1)
        #expect(after.last.shown == before.last.shown, "The list shows the rows it showed")
        #expect(after.last.agrees)
        // Before, the column and the window took the waiting tasks no group shows as rows.
        let hidden = Set(before.last.window).subtracting(before.last.shown)
        print("PERF U6 Mac Upcoming before: \(hidden.count) rows the column and the window took but the list hides")
        #expect(!before.last.agrees)
        #expect(hidden == Set(lists.upcoming.planned.flatMap(\.waiting).map(\.id)))
    }

    @Test("A branch opened or closed with ← and →, or the waiting tasks switched, works it out once more")
    func passesAfterChanges() async throws {
        let lists = try await DayOutlineMeasurementTests.loadedLists(count: 40)
        let groups = lists.today.sections.count
        let selection: Set<TaskID> = ["today-8"]
        // → and ← on a task with subtasks, twice each, with three passes after each key.
        let keys = 4
        let before = try measure(lists, keys * 3) { pass in
            if pass.isMultiple(of: 3) { lists.tree.toggle("today-8") }
            return MacWindowReads.legacyToday(lists, selection: selection)
        }
        let after = try measure(lists, keys * 3) { pass in
            if pass.isMultiple(of: 3) { lists.tree.toggle("today-8") }
            return MacWindowReads.today(lists, selection: selection)
        }
        print(
            "PERF U6 Mac Today, \(keys) branches opened or closed, 3 passes after each: "
                + "\(before.projections) outline projections before, \(after.projections) after")
        #expect(before.projections == keys * 3 * 9 * groups)
        #expect(after.projections == keys * groups)

        // "2 Waiting" and "Show the Available Tasks" in each planned group, three passes after each.
        let planned = lists.upcoming.planned.map(\.group)
        var waiting: Set<SectorPlan.Group> = []
        let switches = planned.count * 2
        let builds = lists.outlines.builds
        let switched = try measure(lists, switches * 3) { pass in
            if pass.isMultiple(of: 3) {
                let group = planned[(pass / 3) % planned.count]
                if !waiting.insert(group).inserted { waiting.remove(group) }
            }
            return MacWindowReads.upcoming(lists, showingWaiting: waiting, selection: ["upcoming-1"])
        }
        print(
            "PERF U6 Mac Upcoming, \(switches) waiting switches, 3 passes after each: "
                + "\(lists.outlines.builds - builds) outlines, \(switched.projections) outline projections")
        #expect(lists.outlines.builds - builds == switches)
        #expect(switched.last.agrees)
    }

    private struct Measurement {
        /// The outline projections of the passes (``TaskTree/rowsBuilt``).
        var projections: Int
        var elapsed: Duration
        /// What the last pass showed and offered.
        var last: MacWindowPass
        var rows: Int { last.shown.count }
    }

    /// `passes` passes of `pass` (given the pass's index) in `lists`, with the outline
    /// projections they made and their time.
    private func measure(
        _ lists: TaskLists, _ passes: Int, _ pass: (Int) -> MacWindowPass
    ) throws -> Measurement {
        let built = lists.tree.rowsBuilt
        let start = ContinuousClock.now
        var last: MacWindowPass?
        for index in 0..<passes { last = pass(index) }
        let elapsed = start.duration(to: .now)
        return Measurement(projections: lists.tree.rowsBuilt - built, elapsed: elapsed, last: try #require(last))
    }
}

/// The Mac's Today and Upcoming take the window's outline (U6): the rows the list column shows,
/// its selection, ← and →, the window's Task menu and the selection after a removal agree on
/// every row, through Today's groups, Upcoming's days and planned groups with their waiting
/// tasks switched, the keys, a sync, and in each window by itself. File › Print still shows
/// every open subtask.
@Suite("Mac Today and Upcoming: the window takes the rows the list shows")
@MainActor
struct MacDayListTests {
    /// A window on the fixture, observing, with ``DayOutlineFixture/expanded`` open.
    private func window(_ repository: FixtureRepository) async throws -> (TaskLists, Task<Void, Never>) {
        let (lists, run) = makeLists(repository)
        let loaded = await eventually { DayOutlineFixture.isLoaded(lists) }
        if !loaded { run.cancel() }
        try #require(loaded)
        for id in DayOutlineFixture.expanded { lists.tree.toggle(id) }
        return (lists, run)
    }

    /// Both lists of the window with the waiting groups `waiting`: the column, the keys and the
    /// window take the rows the list shows, and the list shows what it showed before.
    private func expectAgreement(
        _ lists: TaskLists, waiting: Set<SectorPlan.Group> = [], _ comment: Comment,
        sourceLocation: SourceLocation = #_sourceLocation
    ) {
        let today = MacWindowReads.today(lists, selection: [])
        #expect(today.agrees, comment, sourceLocation: sourceLocation)
        #expect(
            today == MacWindowReads.legacyToday(lists, selection: []), comment, sourceLocation: sourceLocation)
        #expect(lists.todayOutline.rows.map(\.id) == today.shown, comment, sourceLocation: sourceLocation)
        #expect(
            MacWindowReads.legacyKeyRows(lists, upcoming: false).map(\.id) == today.shown, comment,
            sourceLocation: sourceLocation)

        let upcoming = MacWindowReads.upcoming(lists, showingWaiting: waiting, selection: [])
        #expect(upcoming.agrees, comment, sourceLocation: sourceLocation)
        let legacy = MacWindowReads.legacyUpcoming(lists, showingWaiting: waiting, selection: [])
        #expect(upcoming.shown == legacy.shown, comment, sourceLocation: sourceLocation)
        let keys = lists.upcomingOutline(showingWaiting: waiting).rows.map(\.id)
        #expect(keys == upcoming.shown, comment, sourceLocation: sourceLocation)
        #expect(
            MacWindowReads.legacyKeyRows(lists, upcoming: true, showingWaiting: waiting).map(\.id) == keys, comment,
            sourceLocation: sourceLocation)
    }

    @Test(
        "Today's groups, Upcoming's days and each planned group with its waiting tasks or not",
        arguments: [nil] + SectorPlan.Group.allCases.map(Optional.some))
    func groups(_ waitingGroup: SectorPlan.Group?) async throws {
        let (lists, run) = try await window(await DayOutlineFixture.repository(count: 40))
        defer { run.cancel() }
        let waiting: Set<SectorPlan.Group> = waitingGroup.map { [$0] } ?? []
        expectAgreement(lists, waiting: waiting, "waiting tasks of \(waiting)")
        #expect(lists.todayOutline.sections.map(\.group) == [.overdue, .today, .evening])

        let outline = lists.upcomingOutline(showingWaiting: waiting)
        for group in lists.upcoming.planned {
            let rows = outline.rows(of: .planned(group.group)).map(\.id)
            let shows = waiting.contains(group.group) ? group.waiting : group.tasks
            let hides = waiting.contains(group.group) ? group.tasks : group.waiting
            #expect(rows.filter { id in shows.contains { $0.id == id } } == shows.map(\.id), "\(group.group)")
            #expect(hides.allSatisfy { !outline.taskIDs.contains($0.id) }, "\(group.group) hides them everywhere")
        }
        // A later day with only calendar events has a heading and no rows.
        let eventDay = DayOutlineFixture.today.adding(days: 40)
        let built = lists.tree.rowsBuilt
        #expect(outline.rows(of: .day(eventDay)).isEmpty)
        #expect(lists.tree.rowsBuilt == built)
    }

    @Test("Switching a group to its waiting tasks deselects every row it hides, open subtasks included")
    func waitingSwitch() async throws {
        let (lists, run) = try await window(await DayOutlineFixture.repository(count: 40))
        defer { run.cancel() }
        let available = lists.upcomingOutline(showingWaiting: [])
        let rows = available.rows(of: .planned(.thisWeek))
        #expect(rows.map(\.id).starts(with: ["planned-0", "planned-0-open"]), "planned-0 is open")
        // `MacTaskListColumn.selection(_:hiding:)` with the rows the group shows.
        let selection: Set<TaskID> = ["planned-0-open", "planned-6", "upcoming-1"]
        let kept = selection.subtracting(rows.map(\.id))
        #expect(kept == ["upcoming-1"])
        // Before, the group's tasks without their subtasks: a hidden subtask stayed selected.
        let group = try #require(lists.upcoming.planned.first { $0.group == .thisWeek })
        #expect(selection.subtracting(group.tasks.map(\.id)) == ["planned-0-open", "upcoming-1"])

        // The window's rows follow the switch: the waiting tasks, not the available ones.
        let builds = lists.outlines.builds
        let pass = MacWindowReads.upcoming(lists, showingWaiting: [.thisWeek], selection: kept)
        #expect(pass.agrees)
        #expect(group.waiting.allSatisfy { pass.window.contains($0.id) })
        #expect(rows.allSatisfy { !pass.window.contains($0.id) })
        #expect(lists.outlines.builds == builds + 1)
        #expect(BulkSelection(kept, in: lists.upcomingOutline(showingWaiting: [.thisWeek]).tasks).count == 1)
    }

    @Test("Removing the last waiting task shows the available rows when the switch disappears")
    func lastWaitingTask() async throws {
        let (lists, run) = try await window(await DayOutlineFixture.repository(count: 40))
        defer { run.cancel() }
        let group = try #require(lists.upcoming.planned.first { !$0.waiting.isEmpty && !$0.tasks.isEmpty })
        let waiting: Set<SectorPlan.Group> = [group.group]
        let available = lists.upcomingOutline(showingWaiting: []).rows(of: .planned(group.group)).map(\.id)
        try #require(!available.isEmpty)
        for task in group.waiting {
            try #require(await lists.undo.toggleCompletion(of: task, playsFeedback: false))
        }
        try #require(
            await eventually {
                lists.upcoming.planned.first { $0.group == group.group }?.waiting.isEmpty == true
            })
        let outline = lists.upcomingOutline(showingWaiting: waiting)
        #expect(outline.rows(of: .planned(group.group)).map(\.id) == available)
        #expect(available.allSatisfy { outline.taskIDs.contains($0) })
    }

    @Test("Space and ⌫: the selection after a removal goes to a row the list shows")
    func selectionAfterRemoval() async throws {
        let repository = await DayOutlineFixture.repository(count: 40)
        let (lists, run) = try await window(repository)
        defer { run.cancel() }
        let outline = lists.upcomingOutline(showingWaiting: [])
        let planned = lists.upcoming.planned
        let index = try #require(planned.firstIndex { !$0.waiting.isEmpty && !$0.tasks.isEmpty })
        let last = try #require(outline.rows(of: .planned(planned[index].group)).last)
        let next = planned[(index + 1)...].lazy.compactMap { outline.rows(of: .planned($0.group)).first }.first

        // Before: the row below was the group's first waiting task, which the list hides.
        let legacyRows = lists.upcomingRows.map(\.id)
        let legacyNext = TaskSelection.afterRemoval(of: [last.id], from: [last.id], in: legacyRows)
        #expect(legacyNext == [planned[index].waiting[0].id])
        #expect(!outline.taskIDs.contains(planned[index].waiting[0].id))

        // Now: the next row the list shows, as `MacShell.handOverSelection` takes it.
        let rows = MacWindowReads.upcoming(lists, showingWaiting: [], selection: [last.id]).window
        let selected = TaskSelection.afterRemoval(of: [last.id], from: [last.id], in: rows)
        let expected = try #require(next ?? outline.rows(of: .planned(planned[index].group)).dropLast().last)
        #expect(selected == [expected.id])

        // Space: completed, the task leaves; the selected row stays on screen.
        let stored = await lists.undo.toggleCompletion(of: last.task, playsFeedback: false)
        #expect(stored)
        #expect(await eventually { !lists.upcomingOutline(showingWaiting: []).taskIDs.contains(last.id) })
        #expect(lists.upcomingOutline(showingWaiting: []).taskIDs.contains(expected.id))
        expectAgreement(lists, "after Space")
    }

    @Test("← and → act on the rows the list shows, across groups, and a hidden row takes no key")
    func keys() async throws {
        let (lists, run) = try await window(await DayOutlineFixture.repository(count: 40))
        defer { run.cancel() }
        let today = lists.todayOutline.rows
        for row in today {
            #expect(today.outlineKeyTarget(row.id)?.row.id == row.id)
        }
        // ← on a subtask goes up to its task, also in another group (Overdue above Today).
        #expect(today.outlineKeyTarget("today-0-nested-child")?.parent == "today-0-nested")
        #expect(today.outlineKeyTarget("today-0-dated")?.parent == "today-0")
        #expect(
            lists.todayOutline.sections.first { $0.rows.contains { $0.id == "today-0" } }?.group
                != lists.todayOutline.sections.first { $0.rows.contains { $0.id == "today-0-dated" } }?.group)
        // A task whose parent no row shows: ← does nothing.
        #expect(today.outlineKeyTarget("today-8")?.parent == nil)

        // → on a closed task with open subtasks: the Mac opens it in the window's tree, and
        // the rows, the keys and the window take its subtasks at once, worked out once.
        let closed = try #require(today.outlineKeyTarget("today-8")?.row)
        #expect(closed.total > closed.done && !closed.expanded)
        let builds = lists.outlines.builds
        lists.tree.toggle("today-8")
        let pass = MacWindowReads.today(lists, selection: ["today-8"])
        #expect(pass.agrees)
        #expect(pass.window.contains("today-8-open"))
        #expect(lists.todayOutline.rows.outlineKeyTarget("today-8")?.row.expanded == true)
        #expect(lists.todayOutline.rows.outlineKeyTarget("today-8-open")?.parent == "today-8")
        #expect(lists.outlines.builds == builds + 1)
        // ← closes it again.
        lists.tree.toggle("today-8")
        #expect(!MacWindowReads.today(lists, selection: ["today-8"]).window.contains("today-8-open"))

        // Upcoming: a waiting task the group hides takes no key until the group shows it.
        let waiting = try #require(lists.upcoming.planned.first { !$0.waiting.isEmpty })
        let hidden = waiting.waiting[0].id
        #expect(lists.upcomingOutline(showingWaiting: []).rows.outlineKeyTarget(hidden) == nil)
        #expect(lists.upcomingOutline(showingWaiting: [waiting.group]).rows.outlineKeyTarget(hidden) != nil)
        #expect(
            lists.upcomingOutline(showingWaiting: []).rows.outlineKeyTarget("planned-0-open")?.parent == "planned-0")
    }

    @Test("Two windows: each with its own branches and waiting tasks, a sync reaches both")
    func twoWindows() async throws {
        let repository = await DayOutlineFixture.repository(count: 40)
        let (first, firstRun) = try await window(repository)
        defer { firstRun.cancel() }
        let (second, secondRun) = try await window(repository)
        defer { secondRun.cancel() }
        // The first window shows This week's waiting tasks and has another branch open.
        let firstWaiting: Set<SectorPlan.Group> = [.thisWeek]
        first.tree.toggle("today-12")
        let group = try #require(first.upcoming.planned.first { $0.group == .thisWeek })
        let waitingID = try #require(group.waiting.first?.id)

        func passes() -> (MacWindowPass, MacWindowPass, MacWindowPass, MacWindowPass) {
            (
                MacWindowReads.today(first, selection: []),
                MacWindowReads.upcoming(first, showingWaiting: firstWaiting, selection: []),
                MacWindowReads.today(second, selection: []),
                MacWindowReads.upcoming(second, showingWaiting: [], selection: [])
            )
        }
        var (firstToday, firstUpcoming, secondToday, secondUpcoming) = passes()
        #expect([firstToday, firstUpcoming, secondToday, secondUpcoming].allSatisfy { $0.agrees })
        #expect(firstToday.window.contains("today-12-open") && !secondToday.window.contains("today-12-open"))
        #expect(firstUpcoming.window.contains(waitingID) && !secondUpcoming.window.contains(waitingID))

        // A key or a switch in the first window works nothing out in the second.
        let secondBuilds = second.outlines.builds
        first.tree.toggle("today-16")
        _ = (MacWindowReads.today(first, selection: []), MacWindowReads.today(second, selection: []))
        _ = MacWindowReads.upcoming(first, showingWaiting: [], selection: [])
        _ = MacWindowReads.upcoming(second, showingWaiting: [], selection: [])
        #expect(second.outlines.builds == secondBuilds)
        first.tree.toggle("today-16")

        // A sync parks an available task of This week (Someday): the first window lists it
        // among the waiting tasks it shows, the second no more.
        var parked = try #require(await repository.task("planned-6"))
        parked.start = .someday
        await repository.receiveRevision(parked)
        for lists in [first, second] {
            #expect(
                await eventually {
                    lists.upcoming.planned.first { $0.group == .thisWeek }?.waiting.contains { $0.id == "planned-6" }
                        == true
                })
        }
        (firstToday, firstUpcoming, secondToday, secondUpcoming) = passes()
        #expect([firstToday, firstUpcoming, secondToday, secondUpcoming].allSatisfy { $0.agrees })
        #expect(firstUpcoming.window.contains("planned-6"))
        #expect(!secondUpcoming.window.contains("planned-6") && !secondUpcoming.shown.contains("planned-6"))
    }

    @Test("A sync reaches the rows, the keys and the window together, worked out once per state")
    func sync() async throws {
        let repository = await DayOutlineFixture.repository(count: 40)
        let (lists, run) = try await window(repository)
        defer { run.cancel() }
        let waiting: Set<SectorPlan.Group> = [.thisWeek]

        // A subtask added on another device under an open task, and a task moved from Upcoming
        // to Today and renamed there.
        let subtask = TaskItem(
            id: "today-0-synced", title: "Synced", parentID: "today-0", createdAt: DayOutlineFixture.now, position: 9)
        _ = try await repository.perform(.create(id: "create-synced", task: subtask))
        var moved = try #require(await repository.task("upcoming-1"))
        moved.due = .allDay(DayOutlineFixture.today)
        moved.title = "Moved on another device"
        await repository.receiveRevision(moved)
        #expect(
            await eventually {
                lists.todayOutline.taskIDs.contains("today-0-synced")
                    && lists.todayOutline.tasks.contains { $0.title == "Moved on another device" }
                    && !lists.upcomingOutline(showingWaiting: waiting).taskIDs.contains("upcoming-1")
            })
        expectAgreement(lists, waiting: waiting, "after the sync")
        #expect(lists.todayOutline.rows.outlineKeyTarget("today-0-synced")?.parent == "today-0")

        // Once there, more passes work nothing out.
        _ = (lists.todayOutline, lists.upcomingOutline(showingWaiting: waiting))
        let builds = lists.outlines.builds
        let projections = lists.tree.rowsBuilt
        for _ in 0..<5 {
            _ = MacWindowReads.today(lists, selection: ["upcoming-1"])
            _ = MacWindowReads.upcoming(lists, showingWaiting: waiting, selection: ["upcoming-2"])
        }
        #expect(lists.outlines.builds == builds)
        #expect(lists.tree.rowsBuilt == projections)
    }

    @Test("File › Print shows every open subtask and leaves the window's outline as it is")
    func printout() async throws {
        let (lists, run) = try await window(await DayOutlineFixture.repository(count: 40))
        defer { run.cancel() }
        let today = lists.todayOutline
        let upcoming = lists.upcomingOutline(showingWaiting: [])
        let builds = lists.outlines.builds
        // What `MacListPrintout` reads: every group with all its open subtasks, the planned
        // groups with their waiting tasks.
        let ids = Set(lists.today.tasks.map(\.id))
        let printedToday = lists.today.sections.flatMap { lists.dayRows($0.tasks, among: ids, expandingAll: true) }
        let listed = lists.upcoming.listedIDs
        let printedUpcoming =
            lists.upcoming.sections.flatMap { lists.dayRows($0.tasks, among: listed, expandingAll: true) }
            + lists.upcoming.planned.flatMap { lists.dayRows($0.tasks + $0.waiting, among: listed, expandingAll: true) }
        #expect(printedToday.contains { $0.id == "today-12-open" } && !today.taskIDs.contains("today-12-open"))
        #expect(
            printedUpcoming.contains { $0.id == "upcoming-4-open" } && !upcoming.taskIDs.contains("upcoming-4-open"))
        #expect(printedUpcoming.contains { $0.id == "planned-3" })
        // The window keeps its outline and its branches.
        #expect(lists.outlines.builds == builds)
        #expect(lists.todayOutline.taskIDs == today.taskIDs)
        #expect(lists.upcomingOutline(showingWaiting: []).taskIDs == upcoming.taskIDs)
        #expect(lists.outlines.builds == builds)
    }
}
