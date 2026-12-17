import Foundation
import OpenTodoModel
import OpenTodoRepository

/// A change of a task that its subtree follows (``SubtreeCompletion``, ``SubtreeDelete``,
/// ``SubtreeMove``), before the subtree was read. Kept for Retry when the subtree could not
/// be read (``WriteFailure/Operation/subtrees(_:units:_:)``): writing the task alone would
/// leave its subtasks behind.
public enum SubtreeChange: Hashable, Sendable {
    case complete(TaskItem, at: Date)
    case delete(TaskItem, at: Date)
    /// To the top level of a project, or out of every project (`nil`).
    case move(TaskItem, toProject: ProjectID?)

    public var task: TaskItem {
        switch self {
        case let .complete(task, _), let .delete(task, _), let .move(task, _): task
        }
    }
}

/// Subtree changes with the subtrees as stored now: the commands to perform, and the
/// changes whose subtree could not be read.
struct SubtreePlan: Sendable {
    /// One unit per change, the task's own command first. A task that another's cascade
    /// writes, or takes along, has none (``BulkPlan``).
    var units: [(task: TaskItem, commands: [Command])] = []
    /// How many changes were read, with or without a unit.
    var readCount = 0
    /// Changes of which nothing is written.
    var unread: [SubtreeChange] = []
    /// Why the first of ``unread`` could not be read.
    var unreadReason: WriteFailure.Reason?
    /// Changes not read because the calling task was cancelled.
    var cancelled = 0

    /// Reads what `changes`, all of one kind, need and plans their commands.
    static func read(_ changes: [SubtreeChange], from repository: any Repository) async -> SubtreePlan {
        var plan = SubtreePlan()
        var subtrees: [TaskID: [TaskItem]] = [:]
        var commands: [TaskID: [Command]] = [:]
        var read: [TaskItem] = []
        var team: Team?
        for change in changes {
            let task = change.task
            do {
                switch change {
                case let .complete(_, date):
                    commands[task.id] = try await SubtreeCompletion.commands(
                        completing: task, at: date, repository: repository)
                case let .delete(_, date):
                    let subtree = try await repository.subtree(of: task.id)
                    subtrees[task.id] = subtree
                    commands[task.id] = SubtreeDelete.commands(deleting: task, subtree: subtree, at: date)
                case let .move(_, projectID):
                    // Within its project a task moves alone. With several, its subtree still
                    // tells which of the others it already takes along.
                    let subtree =
                        task.projectID != projectID || changes.count > 1
                        ? try await repository.subtree(of: task.id) : []
                    subtrees[task.id] = subtree
                    if team == nil { team = await repository.currentTeam() }
                    commands[task.id] = SubtreeMove.commands(
                        moving: task, toProject: projectID, subtree: subtree, team: team ?? .none)
                }
                read.append(task)
            } catch is CancellationError {
                plan.cancelled += 1
            } catch {
                plan.unread.append(change)
                plan.unreadReason = plan.unreadReason ?? WriteFailure.Reason(error)
            }
        }
        plan.readCount = read.count
        let skipped = BulkPlan.covered(read, subtrees: subtrees)
        // A completion that another's cascade makes comes after it, so it counts with it.
        let cascaded = Set(read.flatMap { (commands[$0.id] ?? []).dropFirst().map(\.taskID) })
        let ordered = read.filter { !cascaded.contains($0.id) } + read.filter { cascaded.contains($0.id) }
        plan.units = BulkPlan.units(for: ordered, skipping: skipped) { commands[$0.id] ?? [] }
        return plan
    }
}
