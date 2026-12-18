import OpenTodoModel
import SwiftUI
import Testing
@testable import OpenTodo

/// ← and → on the selected row of a list's outline (audit F-6), as in Finder's list view: →
/// shows a task's subtasks, ← hides them, and ← on a subtask goes up to its task.
@Suite("Outline keys")
@MainActor
struct OutlineKeyTests {
    private static let parent = TaskID(rawValue: "parent")

    @Test("→ shows the subtasks of a closed task; nothing more on an open one")
    func expand() {
        #expect(OutlineKeyAction(forward: true, hasOpenSubtasks: true, isExpanded: false, parent: nil) == .expand)
        #expect(OutlineKeyAction(forward: true, hasOpenSubtasks: true, isExpanded: true, parent: nil) == nil)
        #expect(OutlineKeyAction(forward: true, hasOpenSubtasks: false, isExpanded: false, parent: nil) == nil)
        #expect(OutlineKeyAction(forward: true, hasOpenSubtasks: false, isExpanded: false, parent: Self.parent) == nil)
    }

    @Test("← hides the subtasks of an open task, else selects the task above it")
    func collapse() {
        #expect(OutlineKeyAction(forward: false, hasOpenSubtasks: true, isExpanded: true, parent: Self.parent) == .collapse)
        #expect(
            OutlineKeyAction(forward: false, hasOpenSubtasks: true, isExpanded: false, parent: Self.parent)
                == .select(Self.parent))
        #expect(
            OutlineKeyAction(forward: false, hasOpenSubtasks: false, isExpanded: false, parent: Self.parent)
                == .select(Self.parent))
        #expect(OutlineKeyAction(forward: false, hasOpenSubtasks: false, isExpanded: false, parent: nil) == nil)
    }

    @Test("Right to left, ← is the forward key")
    func rightToLeft() {
        #expect(OutlineKeyAction.isForward(.rightArrow, layoutDirection: .leftToRight))
        #expect(!OutlineKeyAction.isForward(.leftArrow, layoutDirection: .leftToRight))
        #expect(OutlineKeyAction.isForward(.leftArrow, layoutDirection: .rightToLeft))
        #expect(!OutlineKeyAction.isForward(.rightArrow, layoutDirection: .rightToLeft))
    }
}
