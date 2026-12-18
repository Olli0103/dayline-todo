import Foundation
import OpenTodoModel

/// A window's local gestures, independent of toast coalescing and repository refreshes.
@MainActor
public final class TaskFeedback {
    public enum Cue: Hashable, Sendable {
        case completed, reopened, tomorrow, inboxZero, dayFinished
        case projectFinished(ProjectID)
    }

    public var play: ((Cue) -> Void)?
    /// The task this window's Quick Add has just saved, whose row comes in with a motion here
    /// and in no other window (audit U3).
    public let arrival = NewTaskArrival()
    public weak var project: (any FeedbackProject)?
    weak var today: TodayModel?
    weak var inbox: InboxModel?
    weak var upcoming: UpcomingModel?
    private var pending: Task<Void, Never>?

    func reversed(_ action: UndoAction, isRedo: Bool) {
        pending?.cancel()
        if action.isCompletion { play?(isRedo ? .completed : .reopened) }
    }

    /// Snapshot before the write. A repository observation can arrive on either side of
    /// perform's return. Only successfully stored commands may account for the last rows.
    struct Snapshot {
        var today: Set<TaskID>
        var inbox: Set<TaskID>
        var project: Set<TaskID>
        var projectID: ProjectID?

        static func candidates(_ tasks: [TaskItem], affected: Set<TaskID>) -> Set<TaskID> {
            guard tasks.count <= affected.count, tasks.allSatisfy({ affected.contains($0.id) }) else { return [] }
            return Set(tasks.map(\.id))
        }
    }

    func snapshot(_ commands: [Command]) -> Snapshot? {
        guard play != nil else { return nil }
        let ids = Set(commands.map(\.taskID))
        let completes = commands.contains { $0.kind == .complete }
        return Snapshot(
            today: completes ? Snapshot.candidates(today?.tasks ?? [], affected: ids) : [],
            inbox: Snapshot.candidates(inbox?.tasks ?? [], affected: ids),
            project: completes ? Snapshot.candidates(project?.tasks ?? [], affected: ids) : [],
            projectID: project?.projectID)
    }

    func stored(_ action: UndoAction, _ commands: [Command], before: Snapshot?) {
        guard let before, let play else { return }
        let completed = Set(commands.filter { $0.kind == .complete }.map(\.taskID))
        let day = action.isCompletion && !before.today.isEmpty && before.today.isSubset(of: completed)
        let end = action.isCompletion && !before.project.isEmpty && before.project.isSubset(of: completed)
        let empty = !before.inbox.isEmpty && before.inbox.isSubset(of: commands.map(\.taskID))
        switch action {
        case .reopened, .reopenedTasks:
            pending?.cancel()
            play(.reopened)
        case .dueChanged:
            if let tomorrow = upcoming?.today.adding(days: 1),
                commands.contains(where: { command in
                    guard case let .update(_, _, changes) = command, let due = changes.due else { return false }
                    return due.new?.date == tomorrow && due.old?.date != tomorrow
                })
            {
                play(.tomorrow)
            }
        case .scheduled(.tomorrow): play(.tomorrow)
        case .scheduled(.date(let day)) where day == upcoming?.today.adding(days: 1): play(.tomorrow)
        default: break
        }
        guard day || end || empty else {
            if action.isCompletion { play(.completed) }
            return
        }
        // Give the live lists a bounded chance to catch up. A repeating task may
        // still be due today, and an edit in Inbox need not take it out of Inbox.
        pending?.cancel()
        pending = Task { [weak self] in
            guard let self, !Task.isCancelled else { return }
            for _ in 0..<10 {
                if (!day || today?.tasks.isEmpty == true)
                    && (!end || project?.tasks.isEmpty == true)
                    && (!empty || inbox?.tasks.isEmpty == true)
                {
                    break
                }
                do { try await Task.sleep(for: .milliseconds(16)) } catch { return }
            }
            if empty, inbox?.tasks.isEmpty == true { play(.inboxZero) }
            if day, today?.tasks.isEmpty == true {
                play(.dayFinished)
            } else if end, let id = before.projectID, project?.projectID == id, project?.tasks.isEmpty == true {
                play(.projectFinished(id))
            } else if action.isCompletion {
                play(.completed)
            }
        }
    }
}

@MainActor
public protocol FeedbackProject: AnyObject {
    var projectID: ProjectID { get }
    var tasks: [TaskItem] { get }
}

extension ProjectModel: FeedbackProject {}
extension ProjectSectionsModel: FeedbackProject {}
