#if os(macOS)
import OpenTodoFeatures
import OpenTodoModel
import Testing
@testable import OpenTodo

/// Where the Task menu's commands go on the Mac. Invented data only.
@Suite("Mac selection keys")
@MainActor
struct MacSelectionKeysTests {
    /// Audit F-13: ⌘⌫ in a text field deletes text there, as everywhere on the Mac, but Task ›
    /// Delete chosen with the pointer means the selected tasks, not the field's text.
    @Test("Delete: the key stays in a text field, a click on the menu item deletes the tasks")
    func deleteRoute() {
        #expect(MacSelectionKeys.deleteRoute(isEditingText: true, isCovered: false, isKeyEquivalent: true) == .textField)
        #expect(MacSelectionKeys.deleteRoute(isEditingText: true, isCovered: false, isKeyEquivalent: false) == .selection)
        #expect(MacSelectionKeys.deleteRoute(isEditingText: false, isCovered: false, isKeyEquivalent: true) == .selection)
        // Never under a sheet, a popover or Quick Entry.
        #expect(MacSelectionKeys.deleteRoute(isEditingText: true, isCovered: true, isKeyEquivalent: false) == .none)
        #expect(MacSelectionKeys.deleteRoute(isEditingText: false, isCovered: true, isKeyEquivalent: true) == .none)
    }

    /// Audit F-3: Upcoming's "2 Waiting" switches a group to its waiting tasks. The tasks it
    /// hides leave the selection, so the Task menu never acts on a task that isn't shown.
    @Test("Switching a planned group to its waiting tasks deselects the hidden ones")
    func waitingSwitch() {
        func task(_ id: String) -> TaskItem { TaskItem(id: TaskID(rawValue: id), title: id, createdAt: .distantPast) }
        let available = [task("a"), task("b")]
        let selection: Set<TaskID> = ["a", "other"]
        #expect(MacTaskListColumn.selection(selection, hiding: available) == ["other"])
        #expect(MacTaskListColumn.selection(selection, hiding: []) == selection)
    }
}
#endif
