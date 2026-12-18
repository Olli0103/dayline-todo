import OpenTodoModel

/// Which task a wide window opens after its open task was completed, moved or deleted from
/// the keyboard: the row that took its place, as on the Mac, so the next key acts on the
/// next task.
///
/// The list on screen reports its task rows. A row leaves a moment after the command (a
/// completed one stays until its circle has filled), and in some lists it doesn't leave at
/// all (Search, Completed); only a row that was announced and then left within ``window``
/// hands over. A row that leaves later, for another reason, leaves the open task alone
/// (audit E-12).
@MainActor
public final class OpenTaskHandOver {
    /// How long after the command its row may leave and hand over.
    public static let window: Duration = .seconds(5)

    /// The task rows of the list on screen, in display order.
    public private(set) var rows: [TaskID] = []
    /// The open task's command ran and its row may leave the list until `until`.
    private var leaving: (task: TaskID, until: ContinuousClock.Instant)?
    private let now: @MainActor () -> ContinuousClock.Instant

    public init(now: @escaping @MainActor () -> ContinuousClock.Instant = { .now }) {
        self.now = now
    }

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
        leaving = rows.contains(task) ? (task, now() + Self.window) : nil
        return leaving != nil
    }

    /// The list on screen shows `new` rows.
    /// - Returns: The task to open when the announced one left: the next surviving row, or
    ///   `.some(nil)` when none is left. `nil` when nothing is handed over.
    public func rowsChanged(to new: [TaskID]) -> TaskID?? {
        let old = rows
        rows = new
        guard let (task, until) = leaving else { return nil }
        guard now() < until else {
            leaving = nil
            return nil
        }
        guard !new.contains(task) else { return nil }
        leaving = nil
        let next = TaskSelection.afterRemoval(of: Set(old).subtracting(new), from: [task], in: old).first
        return .some(next)
    }
}
