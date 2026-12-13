import Foundation
import Testing
import OpenTodoFeatures
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoRepository

private let now = Fixtures.referenceDate
private let calendar = Fixtures.referenceCalendar
private let today = CalendarDay(now, in: calendar)

/// "late" is overdue; "a", "b", "c" are due today (in that due order, by position); "e1"
/// and "e2" are This Evening; "done" was due today and is completed.
private func dataset() -> [TaskItem] {
    func task(_ id: TaskID, due: CalendarDay = today, evening: Bool = false, at position: Double) -> TaskItem {
        var task = TaskItem(id: id, title: id.rawValue, due: .allDay(due), createdAt: now, position: position)
        task.evening = evening
        return task
    }
    var done = task("done", at: 500)
    done.completedAt = now
    return [
        task("late", due: today.adding(days: -2), at: 100),
        task("a", at: 1_000), task("b", at: 2_000), task("c", at: 3_000),
        task("e1", evening: true, at: 4_000), task("e2", evening: true, at: 5_000),
        done,
    ]
}

/// The day order with nothing placed yet, as the web app's Manual order stores it.
private let manual = DayOrderSettings(sortBy: "position", sortDirection: "asc")

/// Today's order by hand (issue #390): Move Up, Move Down and a drop among the day's rows
/// write the account's day order (never a task's position), as one undo step. Until
/// then Today follows the order the account chose; the first move under another order
/// switches to the day order, as the web app does.
@Suite("Today's order by hand")
@MainActor
struct DayOrderingTests {
    private let repository = FixtureRepository(tasks: dataset(), calendar: calendar, now: { now })

    /// The lists, with the account's Today in `order` (the day order by default).
    private func lists(_ order: DayOrderSettings = manual) async -> (TaskLists, Task<Void, Never>) {
        await repository.setDayOrder(order)
        let lists = TaskLists(repository: repository, toastDuration: .seconds(60), now: { now }, calendar: calendar)
        let run = Task { await lists.run() }
        #expect(await eventually { lists.today.hasLoaded && lists.today.dayOrder == order })
        return (lists, run)
    }

    private func ids(_ tasks: [TaskItem]) -> [TaskID] { tasks.map(\.id) }

    private func task(_ id: TaskID, in lists: TaskLists) throws -> TaskItem {
        try #require(lists.today.tasks.first { $0.id == id })
    }

    @Test("In the due order Today offers the moves; the first move switches to the day order, and undo restores the due order")
    func dueOrder() async throws {
        let (lists, run) = await lists(.none)
        defer { run.cancel() }
        #expect(ids(lists.today.buckets.today) == ["a", "b", "c"])
        let c = try task("c", in: lists)
        #expect(lists.canReorderInDay(c, .up) && !lists.canReorderInDay(c, .down))
        #expect(await lists.reorderInDay(c, .up))
        // Seeded with the rows as shown through the moved task and its new neighbour.
        #expect(await repository.dayOrderSnapshot() == DayOrderSettings(sortBy: "position", sortDirection: "asc", order: ["a", "c", "b"]))
        #expect(await eventually { ids(lists.today.buckets.today) == ["a", "c", "b"] && lists.today.dayOrder.isManual })
        #expect(lists.undo.toast?.action == .reordered)

        await lists.undo.undo()
        #expect(await repository.dayOrderSnapshot() == .none, "One undo step restores the sort too")
        #expect(await eventually { ids(lists.today.buckets.today) == ["a", "b", "c"] && !lists.today.dayOrder.isManual })
    }

    @Test("Under another sort the first move keeps the rows as shown and switches to the day order; undo restores the sort")
    func otherSort() async throws {
        var p1 = TaskItem(id: "p1", title: "p1", due: .allDay(today), createdAt: now, position: 6_000)
        p1.priority = 1
        _ = try await repository.perform(.create(id: .generate(), task: p1))
        let byPriority = DayOrderSettings(sortBy: "priority", sortDirection: "desc")
        let (lists, run) = await lists(byPriority)
        defer { run.cancel() }
        #expect(await eventually { ids(lists.today.buckets.today) == ["p1", "a", "b", "c"] })
        #expect(!lists.canReorderInDay(try task("p1", in: lists), .up), "First as shown")
        #expect(await lists.dropInDay(try task("b", in: lists), at: 0, in: lists.today.buckets.today))
        #expect(await repository.dayOrderSnapshot() == DayOrderSettings(sortBy: "position", sortDirection: "asc", order: ["b", "p1", "a"]))
        #expect(await eventually { ids(lists.today.buckets.today) == ["b", "p1", "a", "c"] })

        await lists.undo.undo()
        #expect(await repository.dayOrderSnapshot() == byPriority)
        #expect(await eventually { ids(lists.today.buckets.today) == ["p1", "a", "b", "c"] })
    }

    @Test("Today follows the order chosen in the web app; ties stay in the due order")
    func sorts() async throws {
        var p1 = TaskItem(id: "p1", title: "Zebra", due: .allDay(today), createdAt: now.addingTimeInterval(-60), position: 6_000)
        p1.priority = 1
        p1.deadline = today.adding(days: 3)
        var p2 = TaskItem(id: "p2", title: "apple", due: .allDay(today), createdAt: now.addingTimeInterval(60), position: 7_000)
        p2.priority = 2
        p2.deadline = today.adding(days: 1)
        _ = try await repository.perform(.create(id: .generate(), task: p1))
        _ = try await repository.perform(.create(id: .generate(), task: p2))
        let (lists, run) = await lists(.none)
        defer { run.cancel() }
        #expect(await eventually { ids(lists.today.buckets.today) == ["a", "b", "c", "p1", "p2"] })
        func shows(_ sortBy: String, _ direction: String, _ expected: [TaskID]) async -> Bool {
            await repository.setDayOrder(DayOrderSettings(sortBy: sortBy, sortDirection: direction, order: ["c"]))
            return await eventually { ids(lists.today.buckets.today) == expected }
        }
        #expect(await shows("priority", "desc", ["p1", "p2", "a", "b", "c"]), "Priority 1 first")
        #expect(await shows("priority", "asc", ["a", "b", "c", "p2", "p1"]))
        #expect(await shows("created", "asc", ["p1", "a", "b", "c", "p2"]))
        #expect(await shows("created", "desc", ["p2", "a", "b", "c", "p1"]))
        #expect(await shows("deadline", "asc", ["p2", "p1", "a", "b", "c"]))
        #expect(await shows("deadline", "desc", ["p1", "p2", "a", "b", "c"]), "No deadline stays last")
        #expect(await shows("title", "asc", ["a", "p2", "b", "c", "p1"]), "Case is ignored")
        #expect(await shows("title", "desc", ["p1", "c", "b", "p2", "a"]))
        #expect(await shows("position", "desc", ["p2", "p1", "b", "a", "c"]), "The day order reversed")
        #expect(await shows("due", "desc", ["a", "b", "c", "p1", "p2"]), "All due at the same moment")
        #expect(await shows("urgency", "desc", ["a", "b", "c", "p1", "p2"]), "Not offered in Today: the due order")
        #expect(!lists.today.dayOrder.isManual)
        #expect(ids(lists.today.buckets.overdue) == ["late"])
        #expect(ids(lists.today.buckets.evening) == ["e1", "e2"])
        #expect(await shows("position", "asc", ["c", "a", "b", "p1", "p2"]))
        #expect(lists.today.dayOrder.isManual)
    }

    @Test("In the day order Today offers the moves a row has")
    func offers() async throws {
        let (lists, run) = await lists()
        defer { run.cancel() }
        #expect(ids(lists.today.buckets.today) == ["a", "b", "c"])
        #expect(ids(lists.today.buckets.evening) == ["e1", "e2"])
        #expect(ids(lists.today.dayOrderRows) == ["a", "b", "c", "e1", "e2"])
        #expect(!lists.canReorderInDay(try task("a", in: lists), .up), "First of its group")
        #expect(lists.canReorderInDay(try task("a", in: lists), .down))
        #expect(lists.canReorderInDay(try task("c", in: lists), .up))
        #expect(!lists.canReorderInDay(try task("c", in: lists), .down), "A step stops at the group's edge")
        #expect(lists.canReorderInDay(try task("e2", in: lists), .up))
        #expect(!lists.canReorderInDay(try task("e1", in: lists), .up), "This Evening is its own group")
        let late = try task("late", in: lists)
        #expect(!lists.canReorderInDay(late, .up) && !lists.canReorderInDay(late, .down), "Overdue keeps its order")
        #expect(lists.today.dayOrderGroup(of: late) == nil)
    }

    @Test("Move Up writes the day order and no task; undo restores it")
    func moveUp() async throws {
        let (lists, run) = await lists()
        defer { run.cancel() }
        #expect(await lists.reorderInDay(try task("c", in: lists), .up))
        #expect(await repository.dayOrderSnapshot() == DayOrderSettings(sortBy: "position", sortDirection: "asc", order: ["a", "c"]))
        #expect(await eventually { ids(lists.today.buckets.today) == ["a", "c", "b"] })
        #expect(ids(lists.today.buckets.evening) == ["e1", "e2"])
        #expect(ids(lists.today.buckets.overdue) == ["late"])
        #expect(await repository.task("c")?.position == 3_000, "The task's project position is not the day order")
        #expect(lists.undo.toast?.action == .reordered)

        await lists.undo.undo()
        #expect(await repository.dayOrderSnapshot() == manual)
        #expect(await eventually { ids(lists.today.buckets.today) == ["a", "b", "c"] })
    }

    @Test("A second move writes only the list, and tasks below the moved one stay unplaced")
    func secondMove() async throws {
        let (lists, run) = await lists()
        defer { run.cancel() }
        #expect(await lists.reorderInDay(try task("b", in: lists), .up))
        #expect(await repository.dayOrderSnapshot().order == ["b"])
        #expect(await eventually { ids(lists.today.buckets.today) == ["b", "a", "c"] })
        #expect(await lists.reorderInDay(try task("e2", in: lists), .up))
        #expect(await repository.dayOrderSnapshot().order == ["b", "a", "c", "e2"])
        #expect(await eventually { ids(lists.today.buckets.evening) == ["e2", "e1"] })
        #expect(ids(lists.today.buckets.today) == ["b", "a", "c"])
    }

    @Test("A drop among the day's rows lands where it was dropped; dropping it back writes nothing")
    func drop() async throws {
        let (lists, run) = await lists()
        defer { run.cancel() }
        let rows = lists.today.buckets.today
        // Before "a": the list reports index 0.
        #expect(await lists.dropInDay(try task("c", in: lists), at: 0, in: rows))
        #expect(await eventually { ids(lists.today.buckets.today) == ["c", "a", "b"] })
        let stored = await repository.dayOrderSnapshot()
        #expect(stored.order == ["c"] && stored.isManual)

        lists.undo.dismissToast()
        #expect(await lists.dropInDay(try task("c", in: lists), at: 1, in: lists.today.buckets.today))
        #expect(await repository.dayOrderSnapshot() == stored, "Already there")
        #expect(lists.undo.toast == nil)
    }

    @Test("A task of another group, a completed task and an Overdue task take no drop")
    func refusedDrops() async throws {
        let (lists, run) = await lists()
        defer { run.cancel() }
        let rows = lists.today.buckets.today
        #expect(await lists.dropInDay(try task("e1", in: lists), at: 0, in: rows) == false)
        #expect(await lists.dropInDay(try task("late", in: lists), at: 0, in: rows) == false)
        let done = try #require(await repository.task("done"))
        #expect(await lists.dropInDay(done, at: 0, in: rows) == false)
        #expect(await repository.dayOrderSnapshot() == manual)
    }

    @Test("An order made on another device shows; reversed it shows reversed")
    func remoteOrder() async throws {
        let (lists, run) = await lists()
        defer { run.cancel() }
        await repository.setDayOrder(DayOrderSettings(sortBy: "position", sortDirection: "asc", order: ["e2", "c", "gone"]))
        #expect(await eventually { ids(lists.today.buckets.today) == ["c", "a", "b"] })
        #expect(ids(lists.today.buckets.evening) == ["e2", "e1"])
        #expect(ids(lists.today.tasks) == ["late", "c", "a", "b", "e2", "e1"])

        await repository.setDayOrder(DayOrderSettings(sortBy: "position", sortDirection: "desc", order: ["e2", "c"]))
        #expect(await eventually { ids(lists.today.buckets.today) == ["b", "a", "c"] })
        #expect(ids(lists.today.buckets.evening) == ["e1", "e2"])
        await repository.setDayOrder(DayOrderSettings(sortBy: "priority", sortDirection: "", order: ["e2", "c"]))
        #expect(await eventually { lists.today.dayOrder.sortBy == "priority" })
        #expect(ids(lists.today.buckets.today) == ["a", "b", "c"], "All of the same priority: the due order")
    }

    @Test("With day parts on a task moves among the tasks of its part of the day")
    func dayParts() async throws {
        var morning = TaskItem(id: "m1", title: "m1", due: .allDay(today), createdAt: now, position: 6_000)
        morning.dayPart = .morning
        var morning2 = morning
        morning2.id = "m2"
        morning2.position = 7_000
        _ = try await repository.perform(.create(id: .generate(), task: morning))
        _ = try await repository.perform(.create(id: .generate(), task: morning2))
        await repository.setGroupsTodayByDayPart(true)
        let (lists, run) = await lists()
        defer { run.cancel() }
        #expect(await eventually { lists.today.usesDayParts && ids(lists.today.buckets.today) == ["a", "b", "c", "m1", "m2"] })
        #expect(ids(lists.today.dayOrderGroup(of: try task("m1", in: lists)) ?? []) == ["m1", "m2"])
        #expect(!lists.canReorderInDay(try task("m1", in: lists), .up), "\"c\" above it is in another part")
        #expect(!lists.canReorderInDay(try task("c", in: lists), .down))
        #expect(await lists.reorderInDay(try task("m2", in: lists), .up))
        #expect(await eventually { ids(lists.today.buckets.today) == ["a", "b", "c", "m2", "m1"] })
        // A drop among the rows of another part lands at the edge of its own part.
        #expect(await lists.dropInDay(try task("m1", in: lists), at: 0, in: lists.today.buckets.today))
        #expect(await eventually { ids(lists.today.buckets.today) == ["a", "b", "c", "m1", "m2"] })
    }
}
