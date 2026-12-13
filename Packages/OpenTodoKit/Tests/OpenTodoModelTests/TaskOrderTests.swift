import Foundation
import Testing
import OpenTodoModel

private let t0 = Date(timeIntervalSince1970: 1_773_223_200)

/// Tasks with these IDs and positions, in this order.
private func list(_ rows: [(String, Double)]) -> [TaskItem] {
    rows.map { TaskItem(id: TaskID($0.0), title: $0.0, createdAt: t0, position: $0.1) }
}

/// `id: position` of each change, in order.
private func written(_ changes: [ManualOrder.Change]?) -> [String] {
    (changes ?? []).map { "\($0.id): \($0.position)" }
}

/// The position maths of a task's manual order (issue #336; docs/server-contract.md,
/// "Ordering"): the midpoint between the new neighbours, 1,000 past an edge, and a renumbered
/// window when no distinct number fits.
@Suite("Task order")
struct TaskOrderTests {
    private let rows = list([("a", 1_000), ("b", 2_000), ("c", 3_000), ("d", 4_000)])

    @Test("A move writes the midpoint between its new neighbours")
    func midpoint() {
        #expect(written(TaskOrder.plan(moving: "d", in: rows, .index(1))) == ["d: 1500.0"])
        #expect(written(TaskOrder.plan(moving: "a", in: rows, .down)) == ["a: 2500.0"])
        #expect(written(TaskOrder.plan(moving: "c", in: rows, .up)) == ["c: 1500.0"])
    }

    @Test("At an edge: 1,000 before the first or after the last")
    func edges() {
        #expect(written(TaskOrder.plan(moving: "c", in: rows, .top)) == ["c: 0.0"])
        #expect(written(TaskOrder.plan(moving: "b", in: rows, .bottom)) == ["b: 5000.0"])
        #expect(written(TaskOrder.plan(moving: "b", in: rows, .index(99))) == ["b: 5000.0"])
    }

    @Test("Nothing to write: already there, past an edge, or not in the list")
    func nothing() {
        #expect(TaskOrder.plan(moving: "a", in: rows, .up) == nil)
        #expect(TaskOrder.plan(moving: "d", in: rows, .down) == nil)
        #expect(TaskOrder.plan(moving: "b", in: rows, .index(1)) == nil)
        #expect(TaskOrder.plan(moving: "x", in: rows, .top) == nil)
    }

    @Test("The list is read in (position, id) order, whatever order it comes in")
    func sortOrder() {
        let tied = list([("c", 1_000), ("a", 1_000), ("b", 2_000)])
        // Shown as a, c, b: c moves above a, between nothing and 1,000.
        #expect(written(TaskOrder.plan(moving: "c", in: tied, .up)) == ["c: 0.0"])
    }

    @Test("When no distinct number fits, the smallest window of neighbours is renumbered")
    func crowded() throws {
        let crowded = list([("a", 1), ("b", 1.000_000_000_000_000_2), ("c", 3_000)])
        let plan = try #require(TaskOrder.plan(moving: "c", in: crowded, .index(1)))
        #expect(plan.first?.id == "c", "The moved task's change comes first")
        #expect(plan.count > 1)
        var positions = Dictionary(uniqueKeysWithValues: crowded.map { ($0.id.rawValue, $0.position) })
        for change in plan { positions[change.id] = change.position }
        let order = positions.sorted { $0.value < $1.value }.map(\.key)
        #expect(order == ["a", "c", "b"])
        #expect(Set(positions.values).count == 3)
    }

    @Test("Tasks the user may not write are never rewritten; nil when the move needs them")
    func readOnly() {
        let crowded = list([("a", 1), ("b", 1.000_000_000_000_000_2), ("c", 3_000)])
        let plan = TaskOrder.plan(moving: "c", in: crowded, .index(1), isWritable: { $0.id == "c" })
        #expect(plan == nil)
        // A midpoint touches only the moved task, so a read-only neighbour does not matter.
        #expect(
            written(TaskOrder.plan(moving: "d", in: rows, .index(1), isWritable: { $0.id == "d" })) == ["d: 1500.0"])
    }

    @Test("A task from another heading lands at its place, at the end, or in an empty heading")
    func placing() {
        #expect(written(TaskOrder.placing("x", at: 1, in: rows, fallback: 42)) == ["x: 1500.0"])
        #expect(written(TaskOrder.placing("x", at: 0, in: rows, fallback: 42)) == ["x: 0.0"])
        #expect(written(TaskOrder.placing("x", at: 4, in: rows, fallback: 42)) == ["x: 5000.0"])
        #expect(written(TaskOrder.placing("x", at: 9, in: rows, fallback: 42)) == ["x: 5000.0"])
        #expect(written(TaskOrder.placing("x", at: 0, in: [], fallback: 42)) == ["x: 42.0"])
    }

    @Test("A drop index after the dragged row of the same list counts one row less")
    func insertionIndex() {
        // Dragging "a" (row 0) to between "c" and "d": the list reports 3.
        #expect(TaskOrder.insertionIndex(3, moving: "a", in: rows) == 2)
        #expect(written(TaskOrder.plan(moving: "a", in: rows, .index(2))) == ["a: 3500.0"])
        // Dragging "d" up to between "a" and "b": 1, unchanged.
        #expect(TaskOrder.insertionIndex(1, moving: "d", in: rows) == 1)
        // A row from elsewhere: unchanged.
        #expect(TaskOrder.insertionIndex(3, moving: "x", in: rows) == 3)
    }

    @Test("A move with a position writes it with the placement; its undo writes the old one")
    func moveWithPosition() throws {
        let task = TaskItem(
            id: "t", title: "T", projectID: "p", sectionID: "s1", parentID: "parent", createdAt: t0, position: 7)
        let command = try #require(
            Command.move(task, to: TaskPlacement(projectID: "p", sectionID: "s2", position: 2_500), id: "m"))
        let moved = try command.apply(to: task, at: t0)
        #expect(moved.sectionID == "s2")
        #expect(moved.parentID == nil)
        #expect(moved.position == 2_500)
        let back = try command.inverse.apply(to: moved, at: t0)
        #expect(back.placement == task.placement)
        #expect(back.position == 7)
        // A placement without a position keeps the task's position.
        let plain = try #require(Command.move(task, to: TaskPlacement(projectID: "q")))
        #expect(try plain.apply(to: task, at: t0).position == 7)
        // The same place and position: nothing to do.
        #expect(
            Command.move(
                task, to: TaskPlacement(projectID: "p", sectionID: "s1", parentID: "parent", position: 7)) == nil)
    }
}
