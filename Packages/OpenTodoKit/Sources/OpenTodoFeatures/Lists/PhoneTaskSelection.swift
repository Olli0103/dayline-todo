import Observation
import OpenTodoModel

/// Tap selection on one iPhone list. The set follows task identities while the list
/// reorders and drops IDs as soon as the list stops showing them.
@Observable
@MainActor
public final class PhoneTaskSelection {
    public private(set) var isActive = false
    public private(set) var isApplying = false
    public private(set) var ids: Set<TaskID> = []
    private var rows: [TaskItem] = []

    public init() {}

    public var selection: BulkSelection { BulkSelection(ids, in: rows) }

    public func updateRows(_ rows: [TaskItem]) {
        self.rows = rows
        ids.formIntersection(rows.lazy.map(\.id))
    }

    /// Select mode can start from the list's menu: the list shows a task and no batch
    /// is being applied or already open.
    public var canBegin: Bool { !isActive && !isApplying && !rows.isEmpty }

    /// Starts Select mode with what is selected so far: nothing from the list's menu, the
    /// pressed row right after from its long-press menu.
    public func begin() {
        guard !isApplying else { return }
        isActive = true
    }

    public func end() {
        isActive = false
        ids.removeAll()
    }

    public func toggle(_ id: TaskID) {
        guard isActive, !isApplying, rows.contains(where: { $0.id == id }) else { return }
        if !ids.insert(id).inserted { ids.remove(id) }
    }

    public func commands(in team: Team) -> Set<BulkCommand> {
        let selection = selection
        guard isActive, !isApplying, selection.isWritable(in: team) else { return [] }
        return selection.commands.intersection([.complete, .when, .move, .delete])
    }

    /// Rechecks the current selection and permissions when the user commits an action,
    /// including after a picker has been open. Holds off other actions until it finishes.
    public func start(_ command: BulkCommand, in team: Team) -> BulkSelection? {
        guard commands(in: team).contains(command) else { return nil }
        isApplying = true
        return selection
    }

    public func finish() {
        end()
        isApplying = false
    }
}
