#if os(macOS)
import Foundation
import OpenTodoModel
import Testing
@testable import OpenTodo

/// The tasks the Task menu acts on beyond the window's own lists (audit F-1): a task that
/// Reporting opened, or a subtask under a collapsed task, is selected and in the inspector,
/// but no list shows its row. Invented data only.
@Suite("Tasks the Mac window shows outside its lists")
@MainActor
struct MacShownTasksTests {
    private static func task(_ id: String) -> TaskItem {
        TaskItem(id: TaskID(rawValue: id), title: id, createdAt: .distantPast)
    }

    private static let rows = [task("a"), task("b")]

    @Test("The inspected task joins the rows when it is the one selected task no row shows")
    func inspectedTask() {
        let shown = MacShownTasks()
        shown.inspected = Self.task("report")
        #expect(shown.menuRows(Self.rows, selection: ["report"]).map(\.id) == ["a", "b", "report"])
    }

    @Test("A selection the rows show, several tasks or another inspected task change nothing")
    func rowsAsTheyAre() {
        let shown = MacShownTasks()
        shown.inspected = Self.task("report")
        #expect(shown.menuRows(Self.rows, selection: ["a"]).map(\.id) == ["a", "b"])
        #expect(shown.menuRows(Self.rows, selection: ["report", "a"]).map(\.id) == ["a", "b"])
        #expect(shown.menuRows(Self.rows, selection: ["other"]).map(\.id) == ["a", "b"])
        shown.inspected = nil
        #expect(shown.menuRows(Self.rows, selection: ["report"]).map(\.id) == ["a", "b"])
    }

    @Test("A closed inspector lets go of its task, a newer one stays")
    func inspectorClosed() {
        let shown = MacShownTasks()
        shown.inspected = Self.task("new")
        shown.inspectorClosed("old")
        #expect(shown.inspected?.id == "new")
        shown.inspectorClosed("new")
        #expect(shown.inspected == nil)
    }
}
#endif
