import OpenTodoModel
import OpenTodoRepository

extension TaskSelection {
    /// The selection once `removed` have left `rows` (a Delete or a Move with whole subtrees).
    ///
    /// - None of `selection` was removed: it stays as it is.
    /// - Some of the selected rows are left: those.
    /// - Otherwise the first surviving row below the last selected one, or the nearest
    ///   surviving one above it when nothing is left below. Empty when no row is left.
    ///
    /// A removed descendant is never chosen: the row below an expanded parent is its own
    /// subtask, which goes with it. The search starts at the selection, not at the last
    /// removed row, since a descendant can be listed far below its parent (in another
    /// section of a project, or on another day).
    ///
    /// - Parameters:
    ///   - removed: Every task that left, descendants included
    ///     (``TaskLists/tasksRemoved(byDeleting:)``, ``TaskLists/tasksRemoved(byMoving:)``).
    ///   - rows: The rows as shown before the removal, in display order.
    public static func afterRemoval(
        of removed: Set<TaskID>, from selection: Set<TaskID>, in rows: [TaskID]
    ) -> Set<TaskID> {
        guard !selection.isDisjoint(with: removed) else { return selection }
        let left = Set(rows.filter { selection.contains($0) && !removed.contains($0) })
        guard left.isEmpty else { return left }
        guard let last = rows.lastIndex(where: { selection.contains($0) }) else { return [] }
        let below = rows[(last + 1)...].first { !removed.contains($0) }
        guard let next = below ?? rows[..<last].last(where: { !removed.contains($0) }) else { return [] }
        return [next]
    }
}

extension TaskLists {
    /// The tasks that deleting `tasks` deletes, as stored now: each with its subtree, less
    /// the descendants this client cannot delete, which stay (``SubtreeDelete``). Read it
    /// before the deletion.
    public func tasksRemoved(byDeleting tasks: [TaskItem]) async -> Set<TaskID> {
        var removed: Set<TaskID> = []
        for task in tasks {
            let subtree = await storedSubtree(of: task)
            removed.formUnion(SubtreeDelete.commands(deleting: task, subtree: subtree, at: now()).map(\.taskID))
        }
        return removed
    }

    /// The tasks that leave a list when `tasks` move out of it to another project, as stored
    /// now: each with its whole subtree (``SubtreeMove``). Read it before the move.
    public func tasksRemoved(byMoving tasks: [TaskItem]) async -> Set<TaskID> {
        var removed: Set<TaskID> = []
        for task in tasks {
            removed.insert(task.id)
            removed.formUnion(await storedSubtree(of: task).map(\.id))
        }
        return removed
    }

    /// Empty when the read is cancelled; the action that follows then fails for the same
    /// reason and the selection stays.
    private func storedSubtree(of task: TaskItem) async -> [TaskItem] {
        (try? await repository.subtree(of: task.id)) ?? []
    }
}
