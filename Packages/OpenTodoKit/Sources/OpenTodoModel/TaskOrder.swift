import Foundation

/// The manual order of tasks in a list (issue #336): the rows of one heading of a project
/// ("No section" or a section) and the Inbox, as they show in their `(position, id)` order.
///
/// The arithmetic is ``ManualOrder``'s, upstream's (docs/server-contract.md, "Ordering";
/// upstream web/src/lib/ordering.ts v1.15.0): a move writes the moved task's new
/// `position`, the midpoint between its new neighbours, or 1,000 before the first or after
/// the last; when no distinct number fits between them, the smallest window of neighbours
/// is renumbered with it. Tasks the user may not write (a viewer's tasks of a shared
/// project: "Viewers of shared projects write no positions") are never rewritten.
///
/// A list here is what the screen shows: subtasks are rows of their heading like any task,
/// so the order is the one of those rows.
public enum TaskOrder {
    /// The writes that move `task` one step, to an edge or to an index among the other
    /// rows of `list`; `nil` when it is not in the list, already there, or cannot be placed.
    /// The moved task's change comes first.
    public static func plan(
        moving task: TaskID, in list: [TaskItem], _ step: ManualOrder.Step,
        isWritable: (TaskItem) -> Bool = { _ in true }
    ) -> [ManualOrder.Change]? {
        ManualOrder.plan(items(list, isWritable: isWritable), moving: task.rawValue, step)
    }

    /// The writes that put `task`, which is not in `list` (it comes from another heading),
    /// at `index` among the rows of `list`: at the end, the last position plus 1,000 (an
    /// empty list: `fallback`, the creation time in milliseconds as for a new task);
    /// otherwise between its new neighbours as ``plan(moving:in:_:isWritable:)`` does.
    /// `nil` when it cannot be placed. The moved task's change comes first.
    public static func placing(
        _ task: TaskID, at index: Int, in list: [TaskItem], fallback: Double,
        isWritable: (TaskItem) -> Bool = { _ in true }
    ) -> [ManualOrder.Change]? {
        let others = items(list.filter { $0.id != task }, isWritable: isWritable)
        let target = min(max(index, 0), others.count)
        guard target < others.count else {
            let end = ManualOrder.positionAtEnd(others, fallback: fallback)
            return [ManualOrder.Change(id: task.rawValue, position: end)]
        }
        // The task joins the list last, then moves to its place among the others: the
        // writes are the same as for a task of the list.
        let joined = others + [ManualOrder.Item(id: task.rawValue, position: .infinity)]
        return ManualOrder.plan(joined, moving: task.rawValue, .index(target))
    }

    /// The index among the other rows of `list` that a drop at `index` names. A drop
    /// reports where the dragged row goes in the list as shown, which still holds the row
    /// when it comes from this list: a place after it counts one row less.
    public static func insertionIndex(_ index: Int, moving task: TaskID, in list: [TaskItem]) -> Int {
        guard let from = list.firstIndex(where: { $0.id == task }), from < index else { return index }
        return index - 1
    }

    /// `tasks` as ``ManualOrder`` items.
    static func items(_ tasks: [TaskItem], isWritable: (TaskItem) -> Bool) -> [ManualOrder.Item] {
        tasks.map { ManualOrder.Item(id: $0.id.rawValue, position: $0.position, isWritable: isWritable($0)) }
    }
}
