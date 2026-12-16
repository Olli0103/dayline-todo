import OpenTodoModel

/// Which task a wide window opens after its open task was completed, moved or deleted from
/// the keyboard: the row that took its place, as on the Mac, so the next key acts on the
/// next task.
///
/// The list on screen reports its task rows. A row leaves a moment after the command (a
/// completed one stays until its circle has filled), and in some lists it doesn't leave at
/// all (Search, Completed); only a row that was announced and then left hands over.
@MainActor
public final class OpenTaskHandOver {
    /// The task rows of the list on screen, in display order.
    public private(set) var rows: [TaskID] = []
    /// The open task's command ran and its row may leave the list.
    private var leaving: TaskID?

    public init() {}

    /// Another list is on screen.
    public func listAppeared(with rows: [TaskID]) {
        self.rows = rows
        leaving = nil
    }

    /// The open task changed, or its command failed: nothing is handed over.
    public func cancel() {
        leaving = nil
    }

    /// A command is about to take `task` out of the list.
    /// - Returns: `false` when the list doesn't show it, so its row can't leave.
    @discardableResult
    public func expectRemoval(of task: TaskID) -> Bool {
        leaving = rows.contains(task) ? task : nil
        return leaving != nil
    }

    /// The list on screen shows `new` rows.
    /// - Returns: The task to open when the announced one left: the next surviving row, or
    ///   `.some(nil)` when none is left. `nil` when nothing is handed over.
    public func rowsChanged(to new: [TaskID]) -> TaskID?? {
        let old = rows
        rows = new
        guard let task = leaving, !new.contains(task) else { return nil }
        leaving = nil
        let next = TaskSelection.afterRemoval(of: Set(old).subtracting(new), from: [task], in: old).first
        return .some(next)
    }
}
