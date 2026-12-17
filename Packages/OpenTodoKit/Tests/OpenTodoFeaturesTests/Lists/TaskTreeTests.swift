import OpenTodoFixtures
import OpenTodoModel
import Testing
@testable import OpenTodoFeatures

@MainActor
struct TaskTreeTests {
    private func task(_ id: TaskID, parent: TaskID? = nil) -> TaskItem {
        TaskItem(id: id, title: id.rawValue, parentID: parent, createdAt: Fixtures.referenceDate, position: 0)
    }

    @Test func nestedProgressAndSelectionOrder() {
        let tree = TaskTree()
        let parent = task("p")
        let child = task("c", parent: "p")
        let grandchild = task("g", parent: "c")
        var done = task("d", parent: "p")
        done.completedAt = Fixtures.referenceDate
        tree.update([child, done, grandchild])
        let today = [grandchild, parent, task("other")]
        let collapsed = tree.rows(today)
        #expect(collapsed.map(\.id) == ["p", "other"])
        #expect(collapsed.first?.done == 1)
        #expect(collapsed.first?.total == 2)
        tree.toggle(parent.id)
        #expect(tree.rows(today).map(\.id) == ["p", "c", "other"])
        tree.toggle(child.id)
        let expanded = tree.rows(today)
        #expect(expanded.map(\.id) == ["p", "c", "g", "other"])
        #expect(expanded.map(\.depth) == [0, 1, 2, 0])
        #expect(expanded.insertionIndex(3, in: today) == 2)
        tree.toggle(parent.id)
        #expect(tree.rows(today).map(\.id) == ["p", "other"])
        tree.toggle(parent.id)
        #expect(tree.rows(today).map(\.id) == expanded.map(\.id))
    }

    /// File › Print on the Mac prints every open subtask, whichever the window shows (audit
    /// F-20), without changing what the window shows.
    @Test func printingExpandsEveryBranchAndKeepsTheWindowsOutline() {
        let tree = TaskTree()
        let parent = task("p")
        let child = task("c", parent: "p")
        let grandchild = task("g", parent: "c")
        var done = task("d", parent: "p")
        done.completedAt = Fixtures.referenceDate
        tree.update([child, done, grandchild])
        let today = [parent, task("other")]
        let all = tree.rows(today, expandingAll: true)
        #expect(all.map(\.id) == ["p", "c", "g", "other"])
        #expect(all.map(\.depth) == [0, 1, 2, 0])
        #expect(tree.rows(today).map(\.id) == ["p", "other"])
    }

    @Test func missingParentsAndSeparateDays() {
        let tree = TaskTree()
        let parent = task("p")
        let child = task("c", parent: "p")
        tree.update([child])
        tree.toggle(parent.id)
        #expect(tree.rows([child]).first?.depth == 0)
        #expect(tree.rows([parent], reserving: ["c"]).map(\.id) == ["p"])
        #expect(tree.rows([parent, child]).map(\.id) == ["p", "c"])
        var finished = child
        finished.completedAt = Fixtures.referenceDate
        tree.update([finished])
        #expect(tree.rows([parent]).first?.done == 1)
        #expect(tree.rows([parent]).count == 1)
    }

    @Test func cycleDoesNotLoseOrRepeatTasks() {
        let tree = TaskTree()
        let tasks = [task("a", parent: "b"), task("b", parent: "a")]
        tree.update(tasks)
        tree.toggle("a")
        tree.toggle("b")
        #expect(tree.rows(tasks).map(\.id) == ["a", "b"])
    }
}
