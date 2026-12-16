import OpenTodoModel
import OpenTodoRepository

/// Whether a completed task can be marked as not done: the one rule for the circle, the
/// swipe, the keyboard, the menus and the accessibility action of the Completed list and of
/// a project's completed tasks, on iPhone and Mac, and for the write itself.
///
/// The rows decide with the window's team (``TeamModel/reopenDecision(for:)``). What they
/// show can be older than the local copy, so ``UndoCoordinator`` decides again from the
/// stored task, role and archive state right before it writes
/// (``check(_:in:)``). Opening the task's detail never depends on this.
public enum ReopenDecision: Hashable, Sendable {
    case allowed
    /// The task is open or deleted: there is nothing to reopen.
    case notCompleted
    /// The user may only view the task's project, or the project is archived.
    case readOnly
    /// This client does not make the write (``TaskItem/unsupportedWrite(for:)``).
    case unsupported(UnsupportedWrite)

    /// - Parameter team: The user's roles, with the archived projects
    ///   (``Team/archivedProjects``).
    public init(for task: TaskItem, in team: Team) {
        guard !task.isDeleted, let command = Command.uncomplete(task) else {
            self = .notCompleted
            return
        }
        if team.isReadOnly(task) {
            self = .readOnly
        } else if let refusal = task.unsupportedWrite(for: command) {
            self = .unsupported(refusal)
        } else {
            self = .allowed
        }
    }

    public var isAllowed: Bool { self == .allowed }

    /// What a row says under its title. A read-only row says nothing, like an open task's:
    /// its project has the note.
    public var explanation: UnsupportedWrite? {
        guard case let .unsupported(write) = self else { return nil }
        return write
    }

    /// Decides again from what `repository` stores now, for a write that reopens `taskID`.
    ///
    /// The live repository checks the role and archive state again in its write transaction.
    /// - Throws: ``CommandError/unsupported(_:_:)`` when the project is read-only or this
    ///   client does not make the write; ``CommandError/taskNotFound(_:)`` when the task is
    ///   gone, as after the user lost access to its project; the local copy's error when it
    ///   cannot be read.
    static func check(_ taskID: TaskID, in repository: any Repository) async throws {
        // Every project of the account, not only those of the chosen workspace.
        let repository = repository.unscoped
        var team = await repository.currentTeam()
        team.archivedProjects = Set(try await repository.currentProjects().archived.map(\.id))
        // Last, so that a task that moved meanwhile is judged by where it is now.
        let stored = try await repository.currentTask(taskID)
        // A cancelled read ends early and would look like a project without restrictions.
        try Task.checkCancellation()
        guard let stored else { throw CommandError.taskNotFound(taskID) }
        switch ReopenDecision(for: stored, in: team) {
        case .readOnly: throw CommandError.unsupported(taskID, .readOnlyProject)
        case let .unsupported(write): throw CommandError.unsupported(taskID, write)
        // Already open: the repository answers as for every write that no longer fits.
        case .allowed, .notCompleted: return
        }
    }
}

extension TeamModel {
    /// Whether `task` can be marked as not done, as this window knows the user's role and
    /// the project's archive state.
    public func reopenDecision(for task: TaskItem) -> ReopenDecision {
        ReopenDecision(for: task, in: team)
    }
}
