import Foundation
import GRDB
import OpenTodoModel

// MARK: - Entities and ops

/// The kind of a synced entity (`entity` in a sync op, server-contract.md "Operation
/// format"). Open-ended: pulled ops for entities this client does not model (views,
/// reminders, …) are kept, not dropped.
public struct EntityKind: RawRepresentable, Hashable, Sendable, Codable, Comparable,
    ExpressibleByStringLiteral, CustomStringConvertible
{
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public init(stringLiteral value: String) { self.rawValue = value }

    public static let task: EntityKind = "task"
    public static let project: EntityKind = "project"
    /// A project's section (WP-27).
    public static let section: EntityKind = "section"
    /// A label (WP-27).
    public static let label: EntityKind = "label"
    /// A saved location (WP-45). Read-only in this client.
    public static let place: EntityKind = "place"
    /// A reminder of a task (WP-45).
    public static let reminder: EntityKind = "reminder"
    /// A comment on a task (issue #159).
    public static let comment: EntityKind = "comment"

    public var description: String { rawValue }
    public static func < (a: EntityKind, b: EntityKind) -> Bool { a.rawValue < b.rawValue }
}

/// One synced entity: its kind and its opaque ID (`entity`, `entityId`).
public struct EntityRef: Hashable, Sendable, Codable, Comparable, CustomStringConvertible {
    public var kind: EntityKind
    public var id: String

    public init(kind: EntityKind, id: String) {
        self.kind = kind
        self.id = id
    }

    public static func task(_ id: TaskID) -> EntityRef { EntityRef(kind: .task, id: id.rawValue) }
    public static func project(_ id: ProjectID) -> EntityRef { EntityRef(kind: .project, id: id.rawValue) }
    public static func section(_ id: SectionID) -> EntityRef { EntityRef(kind: .section, id: id.rawValue) }
    public static func label(_ id: LabelID) -> EntityRef { EntityRef(kind: .label, id: id.rawValue) }
    public static func place(_ id: PlaceID) -> EntityRef { EntityRef(kind: .place, id: id.rawValue) }
    public static func reminder(_ id: ReminderID) -> EntityRef { EntityRef(kind: .reminder, id: id.rawValue) }
    public static func comment(_ id: CommentID) -> EntityRef { EntityRef(kind: .comment, id: id.rawValue) }

    public var description: String { "\(kind.rawValue):\(id)" }
    public static func < (a: EntityRef, b: EntityRef) -> Bool { (a.kind, a.id) < (b.kind, b.id) }
}

/// Phantom tag for ``OpID``.
public enum OpTag {}

/// The ID of one sync op. A lowercase UUID v4 string, generated once by the client
/// (``Identifier/generate()``) and never changed, so the server can deduplicate a
/// resend (server-contract.md, "Client ids and idempotency").
public typealias OpID = Identifier<OpTag>

/// A field change made on this device, before it is stored in the outbox.
///
/// The store adds the timestamp (one hybrid-logical-clock tick per ``LocalChange``),
/// the device ID and the outbox order when it enqueues the op.
public struct LocalOp: Hashable, Sendable {
    /// Generated once here and kept for the op's whole life.
    public var id: OpID
    public var entity: EntityRef
    /// The wire field name, for example `title` or `completed_at`.
    public var field: String
    /// The wire value as raw JSON (`"Buy milk"`, `null`, `{"date":"2026-03-11"}`).
    public var value: Data

    public init(id: OpID = .generate(), entity: EntityRef, field: String, value: Data) {
        self.id = id
        self.entity = entity
        self.field = field
        self.value = value
    }
}

/// Where an outbox op stands.
public enum PendingOpStatus: Hashable, Sendable {
    /// Waiting to be sent (or re-sent).
    case pending
    /// The last attempt failed with a transient or sign-in error. Kept, and sent again
    /// after ``LocalStoreTransaction/retryFailedOps()``.
    case failed(AppError)
    /// The server refused the op for good (`rejected` with a reason code). Never sent
    /// again; kept until removed, so the UI can show the refusal.
    case rejected(reason: String)

    /// `true` for ops the sync engine should send.
    public var isSendable: Bool { self == .pending }

    /// `true` for ``failed(_:)``.
    public var isFailed: Bool {
        if case .failed = self { return true }
        return false
    }

    /// `true` for ``rejected(reason:)``.
    public var isRejected: Bool {
        if case .rejected = self { return true }
        return false
    }
}

/// An op in the outbox (`pending_ops`), in the wire's op shape plus local bookkeeping.
public struct PendingOp: Hashable, Sendable, Identifiable {
    /// `id`: UUID v4, generated once by the client.
    public var id: OpID
    /// The command that produced the op, if any. Used to cancel the ops of an unsent
    /// command (undo) and to count changes rather than ops.
    public var commandID: CommandID?
    /// `entity` and `entityId`.
    public var entity: EntityRef
    /// `field`.
    public var field: String
    /// `value`, raw JSON.
    public var value: Data
    /// `ts`: hybrid logical clock, Unix milliseconds.
    public var ts: Int64
    /// `device`: the installation's device ID (or another device's, for ops re-emitted
    /// after a generation change).
    public var device: String
    /// Outbox order, assigned by the store; strictly increasing, never reused.
    public var sequence: Int64
    public var status: PendingOpStatus
    /// How often the op was handed to the network (``LocalStoreTransaction/markOpsSent(_:)``).
    /// An op with `attempts > 0` may already be applied on the server and can no
    /// longer be cancelled.
    public var attempts: Int
    /// When the op was enqueued.
    public var createdAt: Date

    public init(
        id: OpID,
        commandID: CommandID? = nil,
        entity: EntityRef,
        field: String,
        value: Data,
        ts: Int64,
        device: String,
        sequence: Int64 = 0,
        status: PendingOpStatus = .pending,
        attempts: Int = 0,
        createdAt: Date
    ) {
        self.id = id
        self.commandID = commandID
        self.entity = entity
        self.field = field
        self.value = value
        self.ts = ts
        self.device = device
        self.sequence = sequence
        self.status = status
        self.attempts = attempts
        self.createdAt = createdAt.millisecondPrecision
    }

    /// The register this op writes.
    public var register: FieldRegister {
        FieldRegister(entity: entity, field: field, value: value, ts: ts, device: device)
    }
}

/// Which outbox ops to list. Results are always in outbox order.
public enum PendingOpFilter: Hashable, Sendable {
    /// Ops to send now: status ``PendingOpStatus/pending``.
    case sendable
    /// Every op, whatever its status.
    case all
    /// The ops of one command.
    case command(CommandID)
    /// The ops of one entity.
    case entity(EntityRef)
}

/// Indexed outbox reads when the store supports seeking by sequence and entity.
package protocol SendableOutboxPaging {
    /// Distinct sendable entities in order of their first op in the given sequence prefix.
    func sendableEntities(prefixLimit: Int) throws -> [EntityRef]
    /// Visits the sendable ops of one entity in sequence order until `visit` returns false.
    func visitSendableOps(of entity: EntityRef, _ visit: (PendingOp) -> Bool) throws
}

/// An op pulled from the server (or the server's value of a refused field).
public struct ReceivedOp: Hashable, Sendable {
    public var id: OpID
    public var entity: EntityRef
    public var field: String
    /// Raw JSON.
    public var value: Data
    public var ts: Int64
    public var device: String

    public init(id: OpID, entity: EntityRef, field: String, value: Data, ts: Int64, device: String) {
        self.id = id
        self.entity = entity
        self.field = field
        self.value = value
        self.ts = ts
        self.device = device
    }

    public var register: FieldRegister {
        FieldRegister(entity: entity, field: field, value: value, ts: ts, device: device)
    }
}

/// The last known winning write of one field (`field_registers`): value, clock and
/// device, as the server's last-writer-wins register holds it.
///
/// Holds what the server has confirmed or sent: pulled ops and acknowledged local
/// ops. Unacknowledged local ops live only in the outbox. After a generation change
/// (server restored from a backup) every register is re-emitted as a new op with its
/// stored clock (server-contract.md, "Cursor semantics").
public struct FieldRegister: Hashable, Sendable, Codable {
    public var entity: EntityRef
    public var field: String
    public var value: Data
    public var ts: Int64
    public var device: String

    public init(entity: EntityRef, field: String, value: Data, ts: Int64, device: String) {
        self.entity = entity
        self.field = field
        self.value = value
        self.ts = ts
        self.device = device
    }

    /// The server's winner rule: `ts` greater, or equal `ts` and greater `device`
    /// (bytewise) (server-contract.md, "Conflict behaviour").
    public func wins(over other: FieldRegister) -> Bool {
        ts > other.ts || (ts == other.ts && other.device.utf8.lexicographicallyPrecedes(device.utf8))
    }
}

// MARK: - Sync state

/// The hybrid logical clock of this device (server-contract.md, "Operation format"):
/// `ts = max(now + offset, last + 1)`, and `last = max(last, ts)` for every received
/// op. Both values are persisted in `sync_state`. Adopting the offset from the
/// server's time is the sync engine's job (WP-30).
public struct HybridClock: Hashable, Sendable {
    /// The highest timestamp issued or seen, Unix milliseconds.
    public var last: Int64
    /// Correction added to the device clock, milliseconds.
    public var offset: Int64

    public init(last: Int64 = 0, offset: Int64 = 0) {
        self.last = last
        self.offset = offset
    }

    /// Issues the next timestamp for a local write at `now`.
    public mutating func tick(now: Date) -> Int64 {
        let ts = max(now.unixMilliseconds + offset, last + 1)
        last = ts
        return ts
    }

    /// Records a timestamp received from the server.
    public mutating func observe(_ ts: Int64) {
        last = max(last, ts)
    }
}

/// Sync bookkeeping of this installation (`sync_state`, one row).
///
/// Named `SyncCheckpoint` because ``SyncState`` is the per-task UI state.
public struct SyncCheckpoint: Hashable, Sendable {
    /// One ID per installation, created with the store and kept for its lifetime.
    public var deviceID: String
    /// The last cursor the server returned (0 for a first copy).
    public var cursor: Int64
    /// The server's log generation, once seen. A different generation means the
    /// server was restored from a backup.
    public var generation: String?
    public var clock: HybridClock
    /// The end of the last successful exchange.
    public var lastSyncedAt: Date?

    public init(
        deviceID: String,
        cursor: Int64 = 0,
        generation: String? = nil,
        clock: HybridClock = HybridClock(),
        lastSyncedAt: Date? = nil
    ) {
        self.deviceID = deviceID
        self.cursor = cursor
        self.generation = generation
        self.clock = clock
        self.lastSyncedAt = lastSyncedAt?.millisecondPrecision
    }

    /// A new device ID: `opentodo-apple:<uuid v4>` (51 ASCII characters). It carries
    /// no personal data and uses no reserved prefix (server-contract.md, "Request").
    public static func makeDeviceID() -> String {
        "opentodo-apple:" + UUID().uuidString.lowercased()
    }
}

/// Outbox counts for the sync status (pending-changes count, error banner).
///
/// "Changes" count commands: all ops with the same ``PendingOp/commandID`` count once;
/// an op without a command counts on its own.
public struct OutboxSummary: Hashable, Sendable {
    /// Changes not yet confirmed: ops that are pending or failed.
    public var pendingChangeCount: Int
    /// Changes with at least one failed op.
    public var failedChangeCount: Int
    /// Changes with at least one op the server refused for good.
    public var rejectedChangeCount: Int
    /// Ops waiting to be sent (status pending).
    public var sendableOpCount: Int
    /// From ``SyncCheckpoint/lastSyncedAt``.
    public var lastSyncedAt: Date?

    public init(
        pendingChangeCount: Int = 0,
        failedChangeCount: Int = 0,
        rejectedChangeCount: Int = 0,
        sendableOpCount: Int = 0,
        lastSyncedAt: Date? = nil
    ) {
        self.pendingChangeCount = pendingChangeCount
        self.failedChangeCount = failedChangeCount
        self.rejectedChangeCount = rejectedChangeCount
        self.sendableOpCount = sendableOpCount
        self.lastSyncedAt = lastSyncedAt
    }
}

// MARK: - Drafts

/// Phantom tag for ``DraftID``.
public enum DraftTag {}
/// Identifies an unsent draft.
public typealias DraftID = Identifier<DraftTag>

/// What a draft holds.
public struct DraftKind: RawRepresentable, Hashable, Sendable, Codable, ExpressibleByStringLiteral {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public init(stringLiteral value: String) { self.rawValue = value }

    /// Quick Add input: a JSON-encoded ``TaskDraft``.
    public static let quickAdd: DraftKind = "quick_add"
    /// A Ramble change set kept before review (format decided by the Ramble work).
    public static let ramble: DraftKind = "ramble"
}

/// Input that has not become a task yet (Quick Add, Ramble), stored so that it is
/// never lost: not on a crash, not on a failed save (docs/design.md, "errors never
/// lose input").
public struct Draft: Hashable, Sendable, Identifiable {
    public var id: DraftID
    public var kind: DraftKind
    /// Opaque to the store, usually JSON.
    public var payload: Data
    public var createdAt: Date
    public var updatedAt: Date

    public init(id: DraftID = .generate(), kind: DraftKind, payload: Data, createdAt: Date, updatedAt: Date? = nil) {
        self.id = id
        self.kind = kind
        self.payload = payload
        self.createdAt = createdAt.millisecondPrecision
        self.updatedAt = (updatedAt ?? createdAt).millisecondPrecision
    }

    /// A Quick Add draft holding `draft` as JSON.
    public static func quickAdd(_ draft: TaskDraft, id: DraftID = .generate(), at date: Date) throws -> Draft {
        Draft(id: id, kind: .quickAdd, payload: try JSONEncoder().encode(draft), createdAt: date)
    }

    /// The ``TaskDraft`` of a Quick Add draft.
    public func taskDraft() throws -> TaskDraft {
        try JSONDecoder().decode(TaskDraft.self, from: payload)
    }
}

// MARK: - Change sets

/// A change made on this device: rows plus the ops that send it, written in one
/// transaction by ``LocalStoreTransaction/applyLocalChange(_:)``.
public struct LocalChange: Sendable {
    /// The command, if the change comes from one; stored with every op.
    public var commandID: CommandID?
    /// Task rows to insert or replace (tombstones included).
    public var tasks: [TaskItem]
    /// Project rows to insert or replace.
    public var projects: [Project]
    /// Reminder rows to insert or replace, tombstones included (WP-45).
    public var reminders: [Reminder]
    /// Comment rows to insert or replace, tombstones included (issue #159).
    public var comments: [TaskComment]
    /// Ops to enqueue, in this order. They share one clock tick.
    public var ops: [LocalOp]
    /// Undo of an unsent command: its ops are removed in the same transaction. Fails
    /// with ``LocalStoreError/commandNotCancellable(_:)`` (and changes nothing) if the
    /// command has no ops left or any of them may have been sent; then enqueue the
    /// inverse command instead.
    public var cancelling: CommandID?
    /// Drafts the change consumes (a saved Quick Add), removed in the same transaction.
    public var removingDrafts: [DraftID]
    /// The device time, for the clock tick and `createdAt`.
    public var now: Date

    public init(
        commandID: CommandID? = nil,
        tasks: [TaskItem] = [],
        projects: [Project] = [],
        reminders: [Reminder] = [],
        comments: [TaskComment] = [],
        ops: [LocalOp] = [],
        cancelling: CommandID? = nil,
        removingDrafts: [DraftID] = [],
        now: Date
    ) {
        self.commandID = commandID
        self.tasks = tasks
        self.projects = projects
        self.reminders = reminders
        self.comments = comments
        self.ops = ops
        self.cancelling = cancelling
        self.removingDrafts = removingDrafts
        self.now = now
    }
}

/// A server refusal of one outbox op.
public struct OpRejection: Hashable, Sendable {
    public var opID: OpID
    /// The server's reason code (`forbidden`, `invalid`, …).
    public var reason: String

    public init(opID: OpID, reason: String) {
        self.opID = opID
        self.reason = reason
    }
}

/// A project's tombstone (`deleted_at`); `nil` restores the project. ``Project`` does
/// not model `deleted_at` yet, so it travels separately.
public struct ProjectTombstone: Hashable, Sendable {
    public var projectID: ProjectID
    public var deletedAt: Date?

    public init(projectID: ProjectID, deletedAt: Date?) {
        self.projectID = projectID
        self.deletedAt = deletedAt
    }
}

/// The result of one sync exchange, written in one transaction by
/// ``LocalStoreTransaction/applyServerChanges(_:)``.
///
/// Rows are given as merged by the caller: the store does not map wire values to
/// model fields (WP-20/WP-30). A caller that must merge against the current local
/// state reads it inside the same ``LocalStore/write(_:)`` transaction.
public struct ServerChanges: Sendable {
    /// Outbox ops the server applied (or counted as duplicates): removed from the
    /// outbox, their values recorded as registers.
    public var acknowledged: [OpID]
    /// Outbox ops the server refused for good: marked rejected.
    public var rejected: [OpRejection]
    /// Pulled ops: recorded as registers by the winner rule; the clock observes them.
    public var ops: [ReceivedOp]
    /// Task rows to insert or replace.
    public var tasks: [TaskItem]
    /// Project rows to insert or replace.
    public var projects: [Project]
    /// Project tombstones to set or clear.
    public var projectTombstones: [ProjectTombstone]
    /// Section rows to insert or replace, tombstone (`deletedAt`) included (WP-27).
    public var sections: [ProjectSection]
    /// Label rows to insert or replace, tombstone (`deletedAt`) included (WP-27).
    public var labels: [TaskLabel]
    /// Saved-location rows to insert or replace, tombstones included (WP-45).
    public var places: [Place]
    /// Reminder rows to insert or replace, tombstones included (WP-45).
    public var reminders: [Reminder]
    /// Entities to remove for good, with their registers and outbox ops
    /// (server-contract.md, "Tombstones and purge").
    public var purged: [EntityRef]
    /// The returned cursor. Must not be lower than the stored one.
    public var cursor: Int64
    /// The returned generation. Adopted when none is stored; a different one fails
    /// with ``LocalStoreError/generationChanged(stored:received:)``: call
    /// ``LocalStoreTransaction/resetForNewGeneration(_:now:)`` first.
    public var generation: String?
    /// Stored as ``SyncCheckpoint/lastSyncedAt`` when set.
    public var syncedAt: Date?

    public init(
        acknowledged: [OpID] = [],
        rejected: [OpRejection] = [],
        ops: [ReceivedOp] = [],
        tasks: [TaskItem] = [],
        projects: [Project] = [],
        projectTombstones: [ProjectTombstone] = [],
        sections: [ProjectSection] = [],
        labels: [TaskLabel] = [],
        places: [Place] = [],
        reminders: [Reminder] = [],
        purged: [EntityRef] = [],
        cursor: Int64,
        generation: String? = nil,
        syncedAt: Date? = nil
    ) {
        self.acknowledged = acknowledged
        self.rejected = rejected
        self.ops = ops
        self.tasks = tasks
        self.projects = projects
        self.projectTombstones = projectTombstones
        self.sections = sections
        self.labels = labels
        self.places = places
        self.reminders = reminders
        self.purged = purged
        self.cursor = cursor
        self.generation = generation
        self.syncedAt = syncedAt
    }
}

// MARK: - Errors and steps

/// Errors of the local store itself. Errors of the underlying database pass through.
public enum LocalStoreError: Error, Hashable, Sendable {
    /// An op with this ID is already in the outbox. IDs are generated once; a second
    /// edit is always a new op.
    case duplicateOpID(OpID)
    /// The command has no ops left in the outbox, or one of them may have been sent.
    case commandNotCancellable(CommandID)
    /// The server returned a cursor below the stored one within the same generation.
    case cursorRegressed(stored: Int64, received: Int64)
    /// The server's generation differs from the stored one (restored from a backup).
    case generationChanged(stored: String, received: String)
    /// A stored value could not be decoded.
    case corruptValue(String)

    /// `true` when `error` means that the database itself could not be read or written (a
    /// full disk, an I/O error, a damaged value), not that a change no longer fits.
    public static func isStorageFailure(_ error: any Error) -> Bool {
        if case LocalStoreError.corruptValue = error { return true }
        return error is DatabaseError
    }
}

/// Named points inside the composite write operations. A test can make the store
/// fail at one of them to simulate a crash in the middle of a transaction.
public enum WriteStep: String, Hashable, Sendable, CaseIterable {
    /// ``LocalStoreTransaction/applyLocalChange(_:)``: rows written, ops not enqueued.
    case localRowsWritten
    /// ``LocalStoreTransaction/applyLocalChange(_:)``: ops enqueued, drafts not removed.
    case localOpsEnqueued
    /// The account database's Watch command receipt was written but has not committed.
    case watchReceiptWritten
    /// ``LocalStoreTransaction/applyServerChanges(_:)``: acks and refusals applied.
    case serverAcksApplied
    /// ``LocalStoreTransaction/applyServerChanges(_:)``: registers and rows written,
    /// purges not applied.
    case serverRowsWritten
    /// ``LocalStoreTransaction/applyServerChanges(_:)``: purges applied, cursor not
    /// advanced.
    case serverPurgesApplied
    /// ``LocalStoreTransaction/applyServerChanges(_:)``: cursor advanced, not committed.
    case serverCursorAdvanced
}

// MARK: - Helpers

extension Date {
    /// Unix milliseconds, the precision the server and the SQLite store keep.
    var unixMilliseconds: Int64 {
        Int64((timeIntervalSince1970 * 1_000).rounded())
    }

    /// The date at `unixMilliseconds`.
    init(unixMilliseconds ms: Int64) {
        self.init(timeIntervalSince1970: Double(ms) / 1_000)
    }

    /// This date rounded to whole milliseconds. Every store keeps dates at this
    /// precision, so values read back compare equal across implementations.
    var millisecondPrecision: Date { Date(unixMilliseconds: unixMilliseconds) }
}
