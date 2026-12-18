import Foundation
import OpenTodoModel

/// How far the iPhone's Repository got with a command, as far as it can tell.
public enum CommandProgress: Hashable, Sendable {
    /// Stored on the iPhone; the server has not confirmed it yet (offline, or not sent).
    case pending
    /// The server confirmed it.
    case synced
    /// Sending failed; the change is kept and retried ("Not synced" with Retry).
    case failed(AppError)
    /// Refused for good.
    case rejected(reason: String)

    /// The progress of a command from what a repository with a per-task sync state and
    /// a per-command outbox can tell (`FixtureRepository`):
    /// - still queued: `pending`, or `failed` when the task's sync failed;
    /// - no longer queued: `rejected` when the task's state says so, otherwise `synced`.
    public init(isQueued: Bool, taskState: SyncState?) {
        switch (isQueued, taskState) {
        case let (true, .failed(error)?): self = .failed(error)
        case (true, _): self = .pending
        case let (false, .rejected(reason)?): self = .rejected(reason: reason)
        case (false, _): self = .synced
        }
    }

    /// The progress of a command from the Repository's per-command sync state (issue #75):
    /// `synced` only for ``CommandSyncState/confirmed``, the server's acknowledgement of
    /// every op of the command. `nil` when the repository cannot tell
    /// (``CommandSyncState/unknown``) and for a command undone before it was sent
    /// (``CommandSyncState/cancelled``; the iPhone offers no undo of Watch commands), so
    /// the Watch is never told "Synced" without that acknowledgement.
    public init?(_ state: CommandSyncState) {
        switch state {
        case .pending, .sent: self = .pending
        case .confirmed: self = .synced
        case let .failed(error): self = .failed(error)
        case let .rejected(reason): self = .rejected(reason: reason)
        case .unknown, .cancelled: return nil
        }
    }
}

/// The iPhone's record of every Watch command it has taken in, kept on disk so that
/// duplicates are recognised after a restart, and so that "synced" acks still go out
/// for commands received before the restart.
struct PhoneCommandLedger: Hashable, Sendable, Codable {
    enum Stage: Hashable, Sendable, Codable {
        case received
        case failed(AppError)
        case synced
        case rejected(reason: String)

        var isFinal: Bool {
            switch self {
            case .synced, .rejected: true
            case .received, .failed: false
            }
        }
    }

    struct Entry: Hashable, Sendable, Codable {
        var commandID: CommandID
        var taskID: TaskID
        var kind: WatchCommand.Kind
        var issuedAt: Date
        var receivedAt: Date
        var stage: Stage
        /// For another delivery of a dictated task this account already took in (audit 2): the
        /// command ID of the delivery the Repository performed, whose progress this entry
        /// reports. `nil` for an entry performed itself. Optional on disk: ledgers saved before
        /// audit 2 have none.
        var progressID: CommandID?

        /// The Repository command whose progress this entry follows.
        var trackedID: CommandID { progressID ?? commandID }

        /// The ack that tells the Watch the current stage.
        var ack: Ack {
            switch stage {
            case .received: .received(commandID)
            case let .failed(error): .failed(commandID, error)
            case .synced: .synced(commandID)
            case let .rejected(reason): .rejected(commandID, reason: reason)
            }
        }
    }

    /// In the order the commands were taken in.
    private(set) var entries: [Entry] = []

    func entry(_ id: CommandID) -> Entry? {
        entries.last { $0.commandID == id }
    }

    /// The latest entry of the dictated task `taskID`: a delivery of it this account took in
    /// before, under another command ID (audit 2). Task IDs of dictations are generated on the
    /// Watch, one per task.
    func dictation(of taskID: TaskID) -> Entry? {
        entries.last { $0.kind == .createFromDictation && $0.taskID == taskID }
    }

    mutating func record(_ entry: Entry) {
        if let index = entries.firstIndex(where: { $0.commandID == entry.commandID }) {
            entries[index] = entry
        } else {
            entries.append(entry)
        }
    }

    mutating func setStage(_ stage: Stage, of id: CommandID) {
        guard let index = entries.firstIndex(where: { $0.commandID == id }) else { return }
        entries[index].stage = stage
    }

    /// Entries still waiting for the server, in intake order.
    var outstanding: [Entry] {
        entries.filter { !$0.stage.isFinal }
    }

    /// When the task was last completed by a Watch command, for the inverse data of a
    /// later `uncomplete`.
    func lastCompletion(of taskID: TaskID) -> Date? {
        entries.last { $0.taskID == taskID && $0.kind == .complete }?.issuedAt
    }

    /// Forgets final entries older than `maximumAge`, and the oldest final entries
    /// beyond `maximumCount`. Outstanding entries are kept.
    mutating func prune(now: Date, maximumAge: TimeInterval = 14 * 24 * 3_600, maximumCount: Int = 1_000) {
        entries.removeAll { $0.stage.isFinal && now.timeIntervalSince($0.receivedAt) > maximumAge }
        let final = entries.filter(\.stage.isFinal)
        if final.count > maximumCount {
            let dropped = Set(final.prefix(final.count - maximumCount).map(\.commandID))
            entries.removeAll { dropped.contains($0.commandID) }
        }
    }
}
