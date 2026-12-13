import Foundation
import OpenTodoModel
import OpenTodoRepository

extension UndoAction {
    /// Whether this action deleted `item`, so that its Undo would bring `item` back
    /// (issue #393): the deletion of a task with that title, of several tasks (which ones
    /// is not recorded, so any task counts), or of a project with that name.
    public func isDeletion(of item: TrashItem) -> Bool {
        switch (self, item.id) {
        case let (.deleted(title), .task):
            title == item.title
        case (.deletedTasks, .task):
            true
        case let (.structure(change), .project):
            change.kind == .project && change.change == .deleted
                && change.name == item.title.trimmingCharacters(in: .whitespacesAndNewlines)
        default:
            false
        }
    }
}

extension TaskLists {
    /// Restores `item` from the Trash (``Repository/restore(_:)``). The Undo of that
    /// item's deletion is withdrawn: the item is back, so there is nothing left for it to
    /// undo (issue #393). That is the visible Undo when it is the one on offer, and the
    /// step in the system's undo stack either way (Edit › Undo, ⌘Z, Shake to Undo;
    /// ``UndoCoordinator/withdrawUndo(where:)``).
    public func restoreFromTrash(_ item: TrashItem) async throws {
        try await repository.restore(item.id)
        undo.withdrawUndo { $0.isDeletion(of: item) }
    }
}
