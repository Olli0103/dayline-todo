import Foundation
import OpenTodoFeatures
import OpenTodoModel
import OpenTodoRepository
import Testing
@testable import OpenTodo

/// Move Up and Move Down of a row (``TaskReorderActions``): a value that names what it
/// moves, so the row's menu, which reads it from the environment, is built again only
/// when the moves change. Invented data only.
@Suite("Move Up and Move Down of a row")
@MainActor
struct TaskReorderActionsTests {
    private static let tasks = (1...3).map { index in
        TaskItem(
            id: TaskID("task-\(index)"), title: "Synthetic task \(index)", createdAt: .distantPast,
            position: Double(index))
    }

    @Test("Built again for the same row, the moves compare equal")
    func sameRow() throws {
        let lists = TaskLists(repository: FixtureRepository(tasks: Self.tasks))
        let task = Self.tasks[1]
        let first = try #require(TaskReorderActions.list(task, in: Self.tasks, lists: lists))
        #expect(TaskReorderActions.list(task, in: Self.tasks, lists: lists) == first)
        #expect(first.canMoveUp && first.canMoveDown)
    }

    @Test("Another task, another order or another window's lists are other moves")
    func otherRow() throws {
        let lists = TaskLists(repository: FixtureRepository(tasks: Self.tasks))
        let first = try #require(TaskReorderActions.list(Self.tasks[1], in: Self.tasks, lists: lists))
        var renamed = Self.tasks[1]
        renamed.title = "Synthetic renamed"
        #expect(TaskReorderActions.list(Self.tasks[0], in: Self.tasks, lists: lists) != first)
        #expect(TaskReorderActions.list(renamed, in: Self.tasks, lists: lists) != first)
        #expect(TaskReorderActions.list(Self.tasks[1], in: Self.tasks.reversed(), lists: lists) != first)
        let other = TaskLists(repository: FixtureRepository(tasks: Self.tasks))
        #expect(TaskReorderActions.list(Self.tasks[1], in: Self.tasks, lists: other) != first)
    }

    @Test("Move Down moves the task one place in its list")
    func moveDown() async throws {
        let lists = TaskLists(repository: FixtureRepository(tasks: Self.tasks))
        let run = Task { await lists.inbox.run() }
        defer { run.cancel() }
        #expect(await eventually { lists.inbox.tasks.count == 3 })
        let rows = lists.inbox.tasks
        let actions = try #require(TaskReorderActions.list(rows[0], in: rows, lists: lists))
        #expect(!actions.canMoveUp && actions.canMoveDown)

        actions.move(.down)

        let moved = await eventually { lists.inbox.tasks.map(\.id) == ["task-2", "task-1", "task-3"] }
        #expect(moved, "\(lists.inbox.tasks.map(\.id))")
    }

    private func eventually(_ predicate: () -> Bool) async -> Bool {
        let end = ContinuousClock.now.advanced(by: .seconds(20))
        while !predicate() && ContinuousClock.now < end {
            try? await Task.sleep(for: .milliseconds(5))
        }
        return predicate()
    }
}
