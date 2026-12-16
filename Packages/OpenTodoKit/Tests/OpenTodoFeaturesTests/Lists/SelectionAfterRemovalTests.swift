import Testing
@testable import OpenTodoFeatures
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoRepository

/// The Mac's selection after Delete and Move to Project take whole subtrees out of the list:
/// the next key press must reach a row that is still there.
@Suite("Selection after a removal")
struct SelectionAfterRemovalTests {
    @Test("The rule on plain rows", arguments: RuleCase.all)
    func rule(_ example: RuleCase) {
        #expect(
            TaskSelection.afterRemoval(of: example.removed, from: example.selection, in: example.rows)
                == example.expected)
    }

    /// Runs the real action on an expanded outline: what it removed is what
    /// `tasksRemoved` said, and the selection is the next surviving row.
    @Test("Delete, Move and Complete hand over to the next surviving row", arguments: RemovalAction.allCases, OutlineCase.all)
    @MainActor
    func expandedOutline(_ action: RemovalAction, _ example: OutlineCase) async throws {
        let repository = FixtureRepository(
            projects: [Project(id: destination, name: "Destination", position: 1)], tasks: outline,
            calendar: Fixtures.referenceCalendar, now: { Fixtures.referenceDate })
        let lists = TaskLists(
            repository: repository, toastDuration: .seconds(60), now: { Fixtures.referenceDate },
            calendar: Fixtures.referenceCalendar)
        lists.tree.update(outline)
        for id in ["parent", "child", "lastParent"] as [TaskID] { lists.tree.toggle(id) }
        let rows = lists.tree.rows(outline)
        try #require(
            rows.map(\.id)
                == ["first", "parent", "child", "grandchild", "middle", "lastParent", "lastChild"])
        let selected = BulkSelection(example.selection, in: rows.map(\.task)).tasks

        let removed: Set<TaskID>
        switch action {
        case .delete:
            removed = await lists.tasksRemoved(byDeleting: selected)
            if selected.count == 1 {
                #expect(await lists.delete(selected[0]))
            } else {
                #expect(await lists.deleteAll(selected).succeeded)
            }
        case .complete:
            var completed: Set<TaskID> = []
            if selected.count == 1 {
                let stored = await lists.undo.toggleCompletion(of: selected[0], playsFeedback: false) { completed = $0 }
                #expect(stored)
            } else {
                let result = await lists.completeAll(selected) { completed = $0 }
                #expect(result.succeeded)
            }
            removed = completed
        case .move:
            removed = await lists.tasksRemoved(byMoving: selected)
            if selected.count == 1 {
                #expect(await lists.move(selected[0], toProject: destination))
            } else {
                #expect(await lists.moveAll(selected, toProject: destination).succeeded)
            }
        }

        var gone: Set<TaskID> = []
        for row in rows {
            let stored = try #require(await repository.task(row.id))
            if stored.isDeleted || stored.isCompleted || stored.projectID == destination { gone.insert(row.id) }
        }
        #expect(removed == gone)
        let next = TaskSelection.afterRemoval(of: removed, from: example.selection, in: rows.map(\.id))
        #expect(next == example.expected)
    }

    @Test("A descendant this client cannot delete is not counted as removed")
    @MainActor
    func undeletableDescendantStays() async throws {
        var record = outlineTask("record", parent: "parent", position: 2)
        record.completedAt = Fixtures.referenceDate
        record.serverFacts.seriesID = "series"
        record.serverFacts.occurrenceDate = CalendarDay(Fixtures.referenceDate, in: Fixtures.referenceCalendar)
        try #require(!record.canDelete)
        let parent = outlineTask("parent", position: 1)
        let child = outlineTask("child", parent: "parent", position: 3)
        let repository = FixtureRepository(
            projects: [], tasks: [parent, record, child], calendar: Fixtures.referenceCalendar,
            now: { Fixtures.referenceDate })
        let lists = TaskLists(
            repository: repository, toastDuration: .seconds(60), now: { Fixtures.referenceDate },
            calendar: Fixtures.referenceCalendar)
        #expect(await lists.tasksRemoved(byDeleting: [parent]) == ["parent", "child"])
        #expect(await lists.tasksRemoved(byMoving: [parent]) == ["parent", "record", "child"])
    }
}

// MARK: - Cases

struct RuleCase: Sendable, CustomTestStringConvertible {
    let testDescription: String
    let rows: [TaskID]
    let selection: Set<TaskID>
    let removed: Set<TaskID>
    let expected: Set<TaskID>

    static let all = [
        RuleCase(
            testDescription: "The subtask below its parent is skipped",
            rows: ["p", "c", "next"], selection: ["p"], removed: ["p", "c"], expected: ["next"]),
        RuleCase(
            testDescription: "Nothing left below: the nearest row above",
            rows: ["a", "b", "p", "c"], selection: ["p"], removed: ["p", "c"], expected: ["b"]),
        RuleCase(
            testDescription: "Nothing left at all",
            rows: ["p", "c"], selection: ["p"], removed: ["p", "c"], expected: []),
        RuleCase(
            testDescription: "A descendant in a later section does not move the search down",
            rows: ["p", "next", "x", "c", "y"], selection: ["p"], removed: ["p", "c"], expected: ["next"]),
        RuleCase(
            testDescription: "A descendant listed above its parent is skipped too",
            rows: ["a", "c", "p"], selection: ["p"], removed: ["p", "c"], expected: ["a"]),
        RuleCase(
            testDescription: "Several: below the last selected one",
            rows: ["a", "b", "p", "c", "next"], selection: ["a", "p"], removed: ["a", "p", "c"],
            expected: ["next"]),
        RuleCase(
            testDescription: "Several at the end: the unselected row between them",
            rows: ["a", "b", "p", "c"], selection: ["a", "p"], removed: ["a", "p", "c"], expected: ["b"]),
        RuleCase(
            testDescription: "Another task was removed (context menu): the selection stays",
            rows: ["a", "p", "c"], selection: ["a"], removed: ["p", "c"], expected: ["a"]),
        RuleCase(
            testDescription: "The selected subtask went with a parent that was not selected",
            rows: ["a", "p", "c", "next"], selection: ["c"], removed: ["p", "c"], expected: ["next"]),
        RuleCase(
            testDescription: "Some selected rows are left",
            rows: ["a", "p", "c"], selection: ["a", "c"], removed: ["p", "c"], expected: ["a"]),
        RuleCase(
            testDescription: "A selected task the list no longer shows is not kept",
            rows: ["a", "p"], selection: ["hidden", "p"], removed: ["p"], expected: ["a"]),
    ]
}

enum RemovalAction: CaseIterable, Sendable { case delete, move, complete }

struct OutlineCase: Sendable, CustomTestStringConvertible {
    let testDescription: String
    let selection: Set<TaskID>
    let expected: Set<TaskID>

    static let all = [
        OutlineCase(testDescription: "Expanded parent", selection: ["parent"], expected: ["middle"]),
        OutlineCase(testDescription: "Expanded subtask", selection: ["child"], expected: ["middle"]),
        OutlineCase(testDescription: "Last expanded parent", selection: ["lastParent"], expected: ["middle"]),
        OutlineCase(testDescription: "Several, the last one expanded", selection: ["first", "parent"], expected: ["middle"]),
        OutlineCase(
            testDescription: "Several up to the end", selection: ["parent", "lastParent"], expected: ["middle"]),
        OutlineCase(testDescription: "A parent with its own subtask", selection: ["parent", "child"], expected: ["middle"]),
        OutlineCase(
            testDescription: "Every top-level row", selection: ["first", "parent", "middle", "lastParent"], expected: []),
    ]
}

private let destination: ProjectID = "destination"

private func outlineTask(_ id: TaskID, parent: TaskID? = nil, position: Double) -> TaskItem {
    TaskItem(
        id: id, title: id.rawValue, parentID: parent, createdAt: Fixtures.referenceDate, position: position)
}

/// The Inbox in order: "parent" holds "child", which holds "grandchild"; "lastParent", the
/// last top-level row, holds "lastChild".
private let outline = [
    outlineTask("first", position: 1),
    outlineTask("parent", position: 2),
    outlineTask("child", parent: "parent", position: 3),
    outlineTask("grandchild", parent: "child", position: 4),
    outlineTask("middle", position: 5),
    outlineTask("lastParent", position: 6),
    outlineTask("lastChild", parent: "lastParent", position: 7),
]
