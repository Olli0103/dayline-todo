import Foundation
import OpenTodoModel

/// When the Watch sends a command again.
///
/// - A command the iPhone has not confirmed ("Saved on Watch") goes out at once, then
///   again after ``firstRetry``, doubling up to ``maximumRetry``. Every send also
///   happens at launch and when the iPhone becomes reachable. The transport keeps at
///   most one queued `transferUserInfo` of commands, so retries do not pile up.
/// - A command the iPhone has confirmed but not reported synced ("Sent to iPhone", or
///   "Not synced") is asked about again every ``statusQueryInterval``, only by
///   immediate message: the iPhone answers a repeated command ID with its current ack.
///   That repairs acks lost on the way.
/// - Synced and rejected commands are final and never sent again (when they leave the
///   queue: ``WatchCommandQueue/prune(now:calendar:snapshot:maximumFinalChanges:)``).
public struct WatchResendPolicy: Hashable, Sendable, Codable {
    public var firstRetry: TimeInterval
    public var maximumRetry: TimeInterval
    public var statusQueryInterval: TimeInterval
    /// The most commands in one message (oldest first; the rest follow once these are
    /// confirmed).
    public var maximumBatchSize: Int

    public init(
        firstRetry: TimeInterval = 30,
        maximumRetry: TimeInterval = 15 * 60,
        statusQueryInterval: TimeInterval = 10 * 60,
        maximumBatchSize: Int = 8
    ) {
        self.firstRetry = firstRetry
        self.maximumRetry = maximumRetry
        self.statusQueryInterval = statusQueryInterval
        self.maximumBatchSize = maximumBatchSize
    }

    public static let standard = WatchResendPolicy()

    /// The wait after the `sendCount`-th send of an unconfirmed command (1-based).
    public func retryDelay(afterSend sendCount: Int) -> TimeInterval {
        let exponent = Double(max(0, sendCount - 1))
        return min(maximumRetry, firstRetry * pow(2, exponent))
    }
}

/// Changes the Watch dropped without sending them, because the iPhone app signed out or
/// another account signed in (issue #149). The Watch says so until the user dismisses it:
/// "2 changes not sent".
public struct WatchDiscardedChanges: Hashable, Sendable, Codable {
    /// How many changes were dropped while still "Saved on Watch".
    public var count: Int
    /// When the last of them was dropped, by the Watch's clock.
    public var discardedAt: Date

    public init(count: Int, discardedAt: Date) {
        self.count = count
        self.discardedAt = discardedAt
    }
}

/// What the Watch hands to its link in one go.
public struct WatchDelivery: Hashable, Sendable {
    /// Commands in queue order: every unconfirmed command (up to the batch size),
    /// plus confirmed ones whose status is due to be asked again.
    public var commands: [WatchCommand]
    /// The commands that still need receipt, excluding status queries in the same delivery.
    public var unconfirmedCommandIDs: [CommandID]
    /// `true` when the batch holds an unconfirmed command: it must also go through the
    /// guaranteed, queued channel (`transferUserInfo`, replacing any earlier queued
    /// batch). Status queries alone go only as immediate messages.
    public var needsGuaranteedDelivery: Bool { !unconfirmedCommandIDs.isEmpty }

    public init(commands: [WatchCommand], unconfirmedCommandIDs: [CommandID]) {
        self.commands = commands
        self.unconfirmedCommandIDs = unconfirmedCommandIDs
    }
}

/// The Watch's queue of its own changes, oldest first, and the state machine that
/// moves each change through "Saved on Watch" → "Sent to iPhone" → "Synced"
/// (docs/design.md, Platform layouts › Watch). `Codable`, so ``WatchCommandOutbox`` can
/// keep it on disk.
///
/// Acks can arrive twice, late or out of order (transferUserInfo plus sendMessage).
/// The rules:
/// - A change never moves backwards: `received` after `synced` is ignored.
/// - `synced` and `rejected` are final; `synced` wins from any other state, including
///   `failed` (the iPhone retried).
/// - Acks for unknown command IDs are ignored.
/// - Enqueuing the same command ID twice keeps the first.
///
/// Ordering: every send carries all unconfirmed commands in queue order
/// (``delivery(now:isPhoneReachable:force:policy:)``), so any message holding a
/// command also holds every older command the iPhone may not have yet. The iPhone
/// applies a batch in order and skips IDs it already has, so it applies the Watch's
/// commands in the order they were made.
public struct WatchCommandQueue: Hashable, Sendable, Codable {
    /// One change made on the Watch and how far it got.
    public struct Change: Identifiable, Hashable, Sendable, Codable {
        public let command: WatchCommand
        /// Always one of ``SyncState/savedOnWatch``, ``SyncState/sentToPhone``,
        /// ``SyncState/synced``, ``SyncState/failed(_:)`` or ``SyncState/rejected(reason:)``.
        public internal(set) var state: SyncState
        /// How often the command was handed to the link.
        public internal(set) var sendCount: Int
        /// When it is next due to be sent (or its status asked); `nil` once final.
        public internal(set) var nextAttemptAt: Date?
        /// When it became final (synced or rejected), by the Watch's clock; `nil` before
        /// that. Optional on disk: queues saved before WP-33 have none.
        public internal(set) var settledAt: Date?

        public var id: CommandID { command.id }
        public var taskID: TaskID { command.taskID }

        public init(
            command: WatchCommand, state: SyncState, sendCount: Int = 0, nextAttemptAt: Date? = nil,
            settledAt: Date? = nil
        ) {
            self.command = command
            self.state = state
            self.sendCount = sendCount
            self.nextAttemptAt = nextAttemptAt
            self.settledAt = settledAt
        }

        /// A task dictated before the Watch knew which account it is for ("Not assigned
        /// yet"): it stays on the Watch until the user adds it to an account
        /// (``WatchTodayStore/assign(_:)``) or deletes it.
        public var isUnassigned: Bool {
            command.accountKey == nil && command.kind == .createFromDictation && state == .savedOnWatch
        }

        /// Synced or rejected: nothing more will happen.
        public var isFinal: Bool {
            switch state {
            case .synced, .rejected: true
            default: false
            }
        }
    }

    public private(set) var changes: [Change]

    /// Changes the Watch dropped, unsent, because the iPhone app signed out or another
    /// account signed in (``discardChanges(notFor:now:)``), until the user dismisses the
    /// notice. Optional on disk: queues saved before issue #149 have none.
    public private(set) var discarded: WatchDiscardedChanges?

    /// When the stored queue could not be read and was set aside (``WatchCommandOutbox``),
    /// until its changes were recovered or the user dismisses the notice. Optional on disk.
    public internal(set) var unreadableSince: Date?

    public init(changes: [Change] = []) {
        self.changes = changes
    }

    /// Adds a change in the "Saved on Watch" state, due to be sent at once. Returns
    /// `false` for a duplicate ID.
    @discardableResult
    public mutating func enqueue(_ command: WatchCommand, now: Date = Date()) -> Bool {
        guard !changes.contains(where: { $0.id == command.id }) else { return false }
        changes.append(Change(command: command, state: .savedOnWatch, nextAttemptAt: now))
        return true
    }

    /// Applies an acknowledgement from the iPhone. Returns `true` when a state changed.
    @discardableResult
    public mutating func apply(
        _ ack: Ack, now: Date = Date(), policy: WatchResendPolicy = .standard
    ) -> Bool {
        guard let index = changes.firstIndex(where: { $0.id == ack.id }) else { return false }
        let current = changes[index].state
        let next = Self.transition(from: current, on: ack)
        guard next != current else { return false }
        changes[index].state = next
        if current == .savedOnWatch {
            // Make the next unsent change eligible as soon as the head of the queue advances.
            if let nextIndex = changes.firstIndex(where: { $0.state == .savedOnWatch && $0.sendCount == 0 }) {
                changes[nextIndex].nextAttemptAt = now
            }
        }
        if changes[index].isFinal {
            changes[index].nextAttemptAt = nil
            changes[index].settledAt = now
        } else {
            changes[index].nextAttemptAt = now.addingTimeInterval(policy.statusQueryInterval)
        }
        return true
    }

    /// The state a change moves to when `ack` arrives in state `current`.
    public static func transition(from current: SyncState, on ack: Ack) -> SyncState {
        switch (current, ack.stage) {
        case (.synced, _), (.rejected, _):
            current
        case (_, .synced), (_, .rejected), (_, .failed):
            ack.syncState
        case (.savedOnWatch, .received):
            .sentToPhone
        case (_, .received):
            current
        }
    }

    // MARK: Sending

    /// What to send at `now`, or `nil` when nothing is due. Marks what it returns as
    /// sent and schedules the next attempt.
    ///
    /// - Parameters:
    ///   - isPhoneReachable: status queries need an immediate message, so they are only
    ///     included while the iPhone is reachable.
    ///   - force: send every unconfirmed command now, even before its retry is due
    ///     (new command, launch, iPhone became reachable).
    public mutating func delivery(
        now: Date, isPhoneReachable: Bool, force: Bool = false, policy: WatchResendPolicy = .standard,
        forAccount accountKey: String? = nil
    ) -> WatchDelivery? {
        let allowed = changes.indices.filter { index in
            let command = changes[index].command
            return command.fitsWireLimits && accountKey.map(command.belongs(toAccount:)) != false
        }
        let limit = max(1, min(policy.maximumBatchSize, WatchSchema.maximumCommandCount))
        let head = allowed.filter { changes[$0].state == .savedOnWatch }.prefix(limit)
        let unconfirmedDue = force || head.contains { changes[$0].nextAttemptAt.map { $0 <= now } ?? true }
        var picked: [Int] = unconfirmedDue ? Array(head) : []
        if isPhoneReachable, picked.count < limit {
            let queries = allowed.filter { index in
                let change = changes[index]
                guard !change.isFinal, change.state != .savedOnWatch else { return false }
                return change.nextAttemptAt.map { $0 <= now } ?? false
            }
            picked.append(contentsOf: queries.prefix(limit - picked.count))
            picked.sort()
        }
        guard !picked.isEmpty else { return nil }
        var unconfirmedIDs: [CommandID] = []
        for index in picked {
            changes[index].sendCount += 1
            if changes[index].state == .savedOnWatch {
                unconfirmedIDs.append(changes[index].id)
                changes[index].nextAttemptAt = now.addingTimeInterval(
                    policy.retryDelay(afterSend: changes[index].sendCount))
            } else {
                changes[index].nextAttemptAt = now.addingTimeInterval(policy.statusQueryInterval)
            }
        }
        return WatchDelivery(
            commands: picked.map { changes[$0].command }, unconfirmedCommandIDs: unconfirmedIDs)
    }

    /// The next retry of a change this account can deliver.
    func nextAttemptAt(forAccount key: String, isPhoneReachable: Bool, policy: WatchResendPolicy) -> Date? {
        let eligible = changes.filter { $0.command.belongs(toAccount: key) && $0.command.fitsWireLimits }
        let head = eligible.lazy.filter { $0.state == .savedOnWatch }
            .prefix(max(1, min(policy.maximumBatchSize, WatchSchema.maximumCommandCount)))
        let statusDates = eligible.lazy.filter { isPhoneReachable && $0.state != .savedOnWatch }.compactMap(\.nextAttemptAt)
        return [head.compactMap(\.nextAttemptAt).min(), statusDates.min()].compactMap { $0 }.min()
    }

    public var nextAttemptAt: Date? { changes.compactMap(\.nextAttemptAt).min() }

    // MARK: Pruning

    /// How long a final change is kept at most, also when no snapshot ever shows it.
    public static let maximumFinalChangeAge: TimeInterval = 7 * 24 * 3_600

    /// Drops the final changes the Watch no longer needs, so the file stays small.
    /// Returns `true` when something was dropped.
    ///
    /// When a change leaves the queue (docs/architecture.md, "Watch"):
    /// - A change that is not final ("Saved on Watch", "Sent to iPhone", "Not synced"
    ///   after a failure) never leaves: it is still on its way.
    /// - A final change stays for the rest of its day (the later of when it was made and
    ///   when it became final), so the row keeps saying "Synced" or "Not synced". Days are
    ///   the account's, turning at `snapshot`'s ``TodaySnapshot/dayStartMinutes``.
    /// - After that day, a rejected change leaves (it never took effect, so nothing
    ///   depends on it). A synced change leaves once `snapshot` reflects it: its ID is in
    ///   ``TodaySnapshot/appliedCommandIDs``, or the snapshot was built after it became
    ///   final. Until then the Watch still needs it to show its effect over an older
    ///   snapshot (the iPhone app may not have published since).
    /// - Any final change leaves after ``maximumFinalChangeAge``, and beyond
    ///   `maximumFinalChanges` the oldest final changes leave.
    @discardableResult
    public mutating func prune(
        now: Date, calendar: Calendar, snapshot: TodaySnapshot, maximumFinalChanges: Int = 50
    ) -> Bool {
        let today = snapshot.accountDay(now, in: calendar)
        let applied = Set(snapshot.appliedCommandIDs)
        let before = changes.count
        changes.removeAll { change in
            guard change.isFinal else { return false }
            let issuedAt = change.command.issuedAt
            let settledAt = change.settledAt ?? issuedAt
            if now.timeIntervalSince(max(issuedAt, settledAt)) > Self.maximumFinalChangeAge { return true }
            guard snapshot.accountDay(max(issuedAt, settledAt), in: calendar) < today else { return false }
            if case .rejected = change.state { return true }
            return applied.contains(change.id)
                || (change.settledAt.map { snapshot.generatedAt >= $0 } ?? false)
        }
        let final = changes.filter(\.isFinal)
        if final.count > maximumFinalChanges {
            let dropped = Set(final.prefix(final.count - maximumFinalChanges).map(\.id))
            changes.removeAll { dropped.contains($0.id) }
        }
        return changes.count != before
    }

    // MARK: Account

    /// Drops every change that is not for `account`, the account the iPhone app has open
    /// now (issue #149), so no change ever reaches another account:
    /// - signed out: account-tagged changes leave (the iPhone deleted the account's local data);
    /// - another account: every change tagged with another account's key leaves.
    ///   Unassigned captures remain local in both cases; an arriving snapshot never adopts them.
    /// - unknown: tagged changes are kept until an account is known.
    ///   Old unassigned task completions or reopens leave in every state because
    ///   they cannot be shown over any account's task list.
    ///
    /// A task dictated for the account left that the iPhone never confirmed ("Saved on Watch")
    /// does not leave: it exists nowhere else, so it becomes one for no account, kept until the
    /// user adds it to an account or deletes it, like a capture made before any account was
    /// known (audit G-12). Its IDs stay. Nothing sends it unasked.
    ///
    /// Other changes the iPhone never confirmed are counted in ``discarded``, so the Watch can
    /// say they were not sent: a completion or reopen is about the old account's task. The
    /// others reached the iPhone, whose sign-out warned about unsent changes. Returns `true`
    /// when something was dropped or kept for no account.
    @discardableResult
    public mutating func discardChanges(notFor account: WatchPhoneAccount, now: Date) -> Bool {
        let leaves: (Change) -> Bool = { change in
            guard let owner = change.command.accountKey else { return change.command.kind != .createFromDictation }
            switch account {
            case .unknown: return false
            case .signedOut: return true
            case let .account(key): return owner != key
            }
        }
        var kept = false
        for index in changes.indices where leaves(changes[index]) {
            let change = changes[index]
            guard change.command.kind == .createFromDictation, change.state == .savedOnWatch else { continue }
            changes[index] = Change(command: change.command.assigned(toAccount: nil), state: .savedOnWatch)
            kept = true
        }
        let dropped = changes.filter(leaves)
        guard !dropped.isEmpty else { return kept }
        changes.removeAll(where: leaves)
        let unsent = dropped.count { $0.state == .savedOnWatch }
        if unsent > 0 {
            discarded = WatchDiscardedChanges(count: (discarded?.count ?? 0) + unsent, discardedAt: now)
        }
        return true
    }

    /// The user read the notice about dropped changes. Returns `true` when there was one.
    @discardableResult
    public mutating func dismissDiscarded() -> Bool {
        guard discarded != nil else { return false }
        discarded = nil
        return true
    }

    // MARK: Unassigned captures

    /// The dictated tasks that are for no account yet, oldest first.
    public var unassigned: [Change] { changes.filter(\.isUnassigned) }

    /// Makes the unassigned changes among `ids` changes of the account `key`, due to be sent
    /// at once; the user said so. Command and task IDs stay. Returns `true` when there were any.
    @discardableResult
    mutating func assign(_ ids: Set<CommandID>, toAccount key: String, now: Date) -> Bool {
        var assigned = false
        for index in changes.indices where changes[index].isUnassigned && ids.contains(changes[index].id) {
            changes[index] = Change(
                command: changes[index].command.assigned(toAccount: key), state: .savedOnWatch, nextAttemptAt: now)
            assigned = true
        }
        return assigned
    }

    /// Deletes an unassigned change. Others stay: they may have reached the iPhone.
    @discardableResult
    mutating func removeUnassigned(_ id: CommandID) -> Bool {
        let before = changes.count
        changes.removeAll { $0.isUnassigned && $0.id == id }
        return changes.count != before
    }

    // MARK: Recovery

    /// Takes over the changes of a queue stored earlier that could not be read until now. They
    /// go where their time puts them (``WatchCommand/issuedAt``), not simply in front: a copy
    /// read late may hold changes newer than some made meanwhile, and the order decides which
    /// change of a task wins and in which order the iPhone applies them (audit G-10). Each
    /// queue keeps its own order; at the same moment the earlier queue's change goes first. A
    /// command this queue has already stays as it is.
    mutating func merge(earlier: WatchCommandQueue) {
        let known = Set(changes.map(\.id))
        let restored = earlier.changes.filter { !known.contains($0.id) }
        var merged: [Change] = []
        merged.reserveCapacity(restored.count + changes.count)
        var next = (restored: restored.startIndex, current: changes.startIndex)
        while next.restored < restored.endIndex, next.current < changes.endIndex {
            if changes[next.current].command.issuedAt < restored[next.restored].command.issuedAt {
                merged.append(changes[next.current])
                next.current += 1
            } else {
                merged.append(restored[next.restored])
                next.restored += 1
            }
        }
        merged += restored[next.restored...]
        merged += changes[next.current...]
        changes = merged
        if let other = earlier.discarded {
            discarded = WatchDiscardedChanges(
                count: other.count + (discarded?.count ?? 0),
                discardedAt: max(other.discardedAt, discarded?.discardedAt ?? other.discardedAt))
        }
        unreadableSince = unreadableSince ?? earlier.unreadableSince
    }

    // MARK: Reading

    /// Changes the iPhone has not confirmed yet, oldest first.
    public var unconfirmed: [WatchCommand] {
        changes.filter { $0.state == .savedOnWatch }.map(\.command)
    }

    /// The most recent change for a task, whose state the row shows.
    public func latestChange(for taskID: TaskID) -> Change? {
        changes.last { $0.taskID == taskID }
    }

    /// Whether a task is completed once the Watch's own changes are applied on top
    /// of `base`, the value from the latest snapshot. Later changes win. Skipped:
    /// changes the snapshot already reflects (`applied`, from
    /// ``TodaySnapshot/appliedCommandIDs``; the snapshot is the truth for those, even
    /// if the task was changed again on the iPhone since), and rejected changes, which
    /// never took effect.
    public func isCompleted(_ taskID: TaskID, base: Bool, applied: Set<CommandID> = []) -> Bool {
        var completed = base
        for change in changes where change.taskID == taskID && !applied.contains(change.id) {
            if case .rejected = change.state { continue }
            switch change.command.kind {
            case .complete: completed = true
            case .uncomplete: completed = false
            case .createFromDictation: break
            }
        }
        return completed
    }

    /// Tasks created by dictation on this Watch for an account, oldest first, with the title
    /// each gets (``WatchCommand/dictatedTitle``: without the words of a recognised date) and
    /// that date (``WatchCommand/recognised``). Those for no account yet: ``unassigned``.
    public var dictated: [(taskID: TaskID, title: String, due: Due?)] {
        changes.filter { !$0.isUnassigned }.compactMap { change in
            guard case let .dictation(taskID, title) = change.command.payload else { return nil }
            return (taskID, change.command.dictatedTitle ?? title, change.command.recognised?.due)
        }
    }
}
