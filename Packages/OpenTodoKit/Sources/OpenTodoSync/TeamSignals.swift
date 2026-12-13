import Foundation
import OpenTodoAPI
import OpenTodoModel
import OpenTodoPersistence
import Synchronization

/// A change someone made to a shared task, read from one exchange's pulled ops, with what
/// the device knows about the task once the answer is applied (issue #159, T5). The app
/// decides from it, with the signed-in account's ID and the user's switches, whether a
/// local notification is due (`TeamNotificationRules` in OpenTodoFeatures).
///
/// Upstream sends no push to native apps for these ("The iPhone and Android apps don't
/// receive these pushes yet", docs/assignment-notifications.md v1.15.0), so the client
/// derives them from the ops it pulls (owner decision 2026-12-10, option b). It never asks
/// another route.
public struct TeamSignal: Hashable, Sendable {
    public enum Change: Hashable, Sendable {
        /// A winning `task.assignee_id` op naming this account ID.
        case assigned(to: String)
        /// A winning `task.completed_at` op with a time.
        case completed
        /// A winning `task.completed_at` op with `null`.
        case reopened
        /// The `created_at` op of a comment that is not deleted.
        case commented(CommentID)
    }

    public var change: Change
    public var taskID: TaskID
    /// The op's `actor`: "the author's account id" (docs/sync.md v1.15.0, "Operation";
    /// served ops only). `nil` from a server that does not send it.
    public var actor: String?
    /// The op's clock (`ts`).
    public var at: Date
    /// The task's `assignee_id` once the answer is applied (its register, or this device's
    /// unconfirmed change).
    public var assigneeID: String?
    /// Who created the task, from the `actor` of its pulled `created_at` op
    /// (``LocalStoreTransaction/taskAuthor(_:)``).
    public var creatorID: String?
    /// The task's `created_at` was written by this installation (its register names this
    /// device), so the signed-in account created it.
    public var createdOnThisDevice: Bool
    /// The task's title as stored (possibly end-to-end encrypted).
    public var taskTitle: String

    public init(
        change: Change, taskID: TaskID, actor: String?, at: Date, assigneeID: String? = nil, creatorID: String? = nil,
        createdOnThisDevice: Bool = false, taskTitle: String = ""
    ) {
        self.change = change
        self.taskID = taskID
        self.actor = actor
        self.at = at
        self.assigneeID = assigneeID
        self.creatorID = creatorID
        self.createdOnThisDevice = createdOnThisDevice
        self.taskTitle = taskTitle
    }
}

/// Reads ``TeamSignal``s and task authors from the ops of one answer, inside the
/// transaction that applied it.
enum TeamSignals {
    /// `task.assignee_id` (docs/sync.md v1.15.0, "Schema (v1)"), read from the registers.
    private static let assigneeField = "assignee_id"

    /// Records the author of every task whose `created_at` op was pulled with an `actor`.
    /// Runs on every answer, a first copy and a catch-up page included, so the authors of
    /// existing tasks become known.
    static func recordAuthors(_ ops: [SyncOp], in tx: any LocalStoreTransaction) throws {
        for op in ops
        where op.entity == EntityKind.task.rawValue && op.field == TaskField.createdAt.rawValue {
            guard let actor = op.actor, !actor.isEmpty else { continue }
            try tx.setTaskAuthor(TaskID(op.entityId), actor)
        }
    }

    /// The signals of `ops`, after they were applied. An op that lost to a newer value, an
    /// op of this device, and anything about a task this device does not hold (or holds
    /// deleted) give none.
    static func collect(_ ops: [SyncOp], deviceID: String, in tx: any LocalStoreTransaction) throws -> [TeamSignal] {
        var signals: [TeamSignal] = []
        for op in ops where op.device != deviceID {
            let change: TeamSignal.Change
            let taskID: TaskID
            switch (op.entity, op.field) {
            case (EntityKind.task.rawValue, assigneeField):
                guard try isWinner(op, in: tx), case let .string(assignee) = op.value, !assignee.isEmpty else {
                    continue
                }
                change = .assigned(to: assignee)
                taskID = TaskID(op.entityId)
            case (EntityKind.task.rawValue, TaskField.completedAt.rawValue):
                guard try isWinner(op, in: tx) else { continue }
                switch op.value {
                case .null: change = .reopened
                case .number: change = .completed
                default: continue
                }
                taskID = TaskID(op.entityId)
            case (EntityKind.comment.rawValue, CommentField.createdAt.rawValue):
                let id = CommentID(op.entityId)
                guard try isWinner(op, in: tx), let comment = try tx.comment(id), !comment.isDeleted else { continue }
                change = .commented(id)
                taskID = comment.taskID
            default:
                continue
            }
            guard let task = try tx.task(taskID), !task.isDeleted else { continue }
            signals.append(
                TeamSignal(
                    change: change, taskID: taskID, actor: op.actor,
                    at: Date(timeIntervalSince1970: Double(op.ts) / 1_000),
                    assigneeID: try assignee(of: taskID, in: tx), creatorID: try tx.taskAuthor(taskID),
                    createdOnThisDevice: try tx.fieldRegister(.task(taskID), field: TaskField.createdAt.rawValue)?
                        .device == deviceID,
                    taskTitle: task.title))
        }
        return signals
    }

    /// The register holds this very op: it won.
    private static func isWinner(_ op: SyncOp, in tx: any LocalStoreTransaction) throws -> Bool {
        let entity = EntityRef(kind: EntityKind(rawValue: op.entity), id: op.entityId)
        guard let register = try tx.fieldRegister(entity, field: op.field) else { return false }
        return register.ts == op.ts && register.device == op.device
    }

    /// `task.assignee_id`: "string (account id) or null" (docs/sync.md v1.15.0, "Schema
    /// (v1)"), the winner of its register and this device's unconfirmed ops.
    private static func assignee(of taskID: TaskID, in tx: any LocalStoreTransaction) throws -> String? {
        let entity = EntityRef.task(taskID)
        let winners = SyncedRows.winners(
            registers: try tx.fieldRegister(entity, field: assigneeField).map { [$0] } ?? [],
            pending: try tx.pendingOps(.entity(entity), limit: nil).filter { $0.field == assigneeField })
        guard let value = winners[assigneeField]?.value else { return nil }
        return (try? JSONDecoder().decode(String?.self, from: value)) ?? nil
    }
}

/// Hands every exchange's ``TeamSignal``s to whoever listens (the app's team
/// notifications). A listener gets the signals of exchanges after it subscribed.
final class TeamSignalBroadcast: Sendable {
    private let subscribers = Mutex<[UUID: AsyncStream<[TeamSignal]>.Continuation]>([:])

    func send(_ signals: [TeamSignal]) {
        guard !signals.isEmpty else { return }
        for subscriber in subscribers.withLock({ Array($0.values) }) { subscriber.yield(signals) }
    }

    func stream() -> AsyncStream<[TeamSignal]> {
        let (stream, continuation) = AsyncStream.makeStream(
            of: [TeamSignal].self, bufferingPolicy: .bufferingNewest(64))
        let token = UUID()
        subscribers.withLock { $0[token] = continuation }
        continuation.onTermination = { [weak self] _ in
            self?.subscribers.withLock { _ = $0.removeValue(forKey: token) }
        }
        return stream
    }
}
