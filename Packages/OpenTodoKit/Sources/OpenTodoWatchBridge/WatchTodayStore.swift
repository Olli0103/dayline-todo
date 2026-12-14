import Foundation
import OpenTodoModel

/// Everything the Watch keeps for its Today screen, with the rules for changing it
/// (docs/architecture.md, "Watch"). The Watch app's model wraps one for SwiftUI and
/// hands the ``WatchDelivery`` values it asks for to the WatchConnectivity link; the
/// logic lives here so it is unit-tested on Linux.
///
/// - **Snapshot.** The latest ``TodaySnapshot`` from the iPhone, kept on disk, so a
///   restarted Watch shows the last Today at once (before WatchConnectivity has
///   activated, and also while the iPhone is unreachable or its app not running).
///   Older snapshots are ignored. ``TodaySnapshot/none`` until the first one arrives
///   ("Waiting for iPhone").
/// - **Changes.** The Watch's own commands in a ``WatchCommandOutbox`` (on disk),
///   moved through the three states by the iPhone's acks.
/// - **Compatibility.** Whether the iPhone app speaks this build's schema, from its
///   latest message (``updateNotice``).
/// - **Day.** The account's day on the Watch's clock: it turns at the day start the
///   snapshot carries (``TodaySnapshot/dayStartMinutes``), at midnight without one.
///   ``refreshDay()`` notices the change, so the list
///   re-buckets without new data.
/// - **Account** (issue #149). The snapshot says which account the iPhone app has open
///   (``TodaySnapshot/phoneAccount``). New changes are tagged with it, none are taken while
///   the iPhone app is signed out, and a snapshot of another account (or "signed out")
///   drops the changes kept for the previous one, so they never reach another account;
///   those never sent are counted for a notice (``discarded``). The snapshot itself is
///   replaced, so the previous account's Today is gone too.
@MainActor
public final class WatchTodayStore {
    /// The latest snapshot from the iPhone, as received (``content()``
    /// re-buckets it with the Watch's clock).
    public private(set) var snapshot: TodaySnapshot
    /// Whether the iPhone app speaks this build's message schema, from its latest
    /// message. Not stored: the system hands the last application context over again
    /// at every launch.
    public private(set) var phoneCompatibility: WatchPeerCompatibility = .unknown
    /// The account's current day on the Watch (it turns at the snapshot's day start), as of
    /// the last ``refreshDay()`` or new snapshot.
    public private(set) var day: CalendarDay
    /// `false` after the last snapshot save failed (it is still shown, and saved again
    /// with the next snapshot).
    public private(set) var isSnapshotPersisted = true

    public let calendar: Calendar

    private let outbox: WatchCommandOutbox
    private let snapshotStorage: any WatchBridgeStorage
    private let now: () -> Date

    /// Loads the last snapshot from `snapshotStorage` (a missing or damaged file shows
    /// "Waiting for iPhone") and drops changes the Watch no longer needs.
    public init(
        outbox: WatchCommandOutbox,
        snapshotStorage: any WatchBridgeStorage,
        calendar: Calendar = .autoupdatingCurrent,
        now: @escaping () -> Date = { Date() }
    ) {
        self.outbox = outbox
        self.snapshotStorage = snapshotStorage
        self.calendar = calendar
        self.now = now
        self.snapshot = snapshotStorage.loadValue(TodaySnapshot.self) ?? .none
        self.day = snapshot.accountDay(now(), in: calendar)
        outbox.discardChanges(notFor: snapshot.phoneAccount)
        outbox.prune(calendar: calendar, snapshot: snapshot)
    }

    /// The store of the Watch app: queue and snapshot in Application Support
    /// (`watch-outbox.json`, `watch-snapshot.json`). Falls back to memory when the
    /// folder cannot be found, so the app still starts.
    public static func applicationSupport(calendar: Calendar = .autoupdatingCurrent) -> WatchTodayStore {
        let outbox =
            (try? FileWatchBridgeStorage.applicationSupport(named: "watch-outbox.json"))
            .map { WatchCommandOutbox(storage: $0) } ?? .inMemory()
        let snapshotStorage: any WatchBridgeStorage =
            (try? FileWatchBridgeStorage.applicationSupport(named: "watch-snapshot.json"))
            ?? InMemoryWatchBridgeStorage()
        return WatchTodayStore(outbox: outbox, snapshotStorage: snapshotStorage, calendar: calendar)
    }

    /// A store that keeps nothing on disk (previews, the prototype, tests).
    public static func inMemory(
        snapshot: TodaySnapshot = .none,
        calendar: Calendar = .autoupdatingCurrent,
        now: @escaping () -> Date = { Date() }
    ) -> WatchTodayStore {
        let storage = InMemoryWatchBridgeStorage()
        if !snapshot.isPlaceholder { storage.saveValue(snapshot) }
        return WatchTodayStore(
            outbox: .inMemory(now: now), snapshotStorage: storage, calendar: calendar, now: now)
    }

    /// The Watch's changes and their states.
    public var queue: WatchCommandQueue { outbox.queue }

    /// `false` after the last save of the change queue failed.
    public var isQueuePersisted: Bool { outbox.isPersisted }

    /// What to ask the user to update, if the apps speak different schemas.
    public var updateNotice: WatchUpdateNotice? { phoneCompatibility.updateNotice }

    /// Which account the iPhone app has open, from the latest snapshot.
    public var phoneAccount: WatchPhoneAccount { snapshot.phoneAccount }

    /// Whether the Watch takes new changes: not while the iPhone app is signed out, since
    /// there is no account to send them to (like the iPhone's App Intents, issue #123).
    public var acceptsChanges: Bool { phoneAccount != .signedOut }

    /// Changes dropped unsent at a sign-out or account switch, until dismissed.
    public var discarded: WatchDiscardedChanges? { outbox.queue.discarded }

    /// The user read the notice about dropped changes.
    public func dismissDiscarded() {
        outbox.dismissDiscarded()
    }

    // MARK: - Messages from the iPhone

    /// Takes in a message from the iPhone (application context, user info or immediate
    /// message, including the last application context handed over at activation).
    /// Returns `true` when the snapshot or a change's state changed.
    ///
    /// A message of another schema version changes nothing but ``phoneCompatibility``:
    /// the last compatible snapshot stays on screen and the changes stay queued.
    @discardableResult
    public func receive(_ inbound: WatchInbound) -> Bool {
        phoneCompatibility = phoneCompatibility.updated(by: inbound)
        switch inbound {
        case let .snapshot(snapshot): return accept(snapshot)
        case let .ack(ack):
            guard let key = phoneAccount.key,
                queue.changes.contains(where: { $0.id == ack.id && $0.command.belongs(toAccount: key) })
            else { return false }
            return outbox.apply(ack)
        case .commands, .incompatible, .malformed: return false
        }
    }

    /// Replaces the snapshot with a newer one and keeps it on disk. Older ones (a
    /// delayed delivery) are ignored. One of another account, or "signed out", drops the
    /// changes kept for the previous account (issue #149).
    private func accept(_ newSnapshot: TodaySnapshot) -> Bool {
        guard newSnapshot.generatedAt >= snapshot.generatedAt, newSnapshot != snapshot else { return false }
        snapshot = newSnapshot
        isSnapshotPersisted = snapshotStorage.saveValue(newSnapshot)
        outbox.discardChanges(notFor: newSnapshot.phoneAccount)
        // Its day start may differ from the previous one's.
        day = newSnapshot.accountDay(now(), in: calendar)
        // The new snapshot may show the effect of yesterday's changes.
        outbox.prune(calendar: calendar, snapshot: newSnapshot)
        return true
    }

    // MARK: - Changes made on the Watch

    /// Queues completing a task ("Saved on Watch"), for the account the iPhone app has
    /// open. Send it at once with ``delivery(isPhoneReachable:force:)`` (`force: true`).
    /// Returns `false` and queues nothing while the iPhone app is signed out.
    @discardableResult
    public func complete(_ taskID: TaskID) -> Bool {
        guard let key = phoneAccount.key else { return false }
        return outbox.submit(.complete(taskID, issuedAt: now(), accountKey: key))
    }

    /// Queues completing a task from the Complete button of a reminder notification, when
    /// watchOS hands that button to the Watch app (issue #27). Only for a notification of
    /// the account whose Today this Watch shows (`accountKey`, issue #60: another account
    /// can have a task with the same ID), and only a task it shows open. `false` when
    /// nothing was queued.
    @discardableResult
    public func completeFromReminder(_ taskID: TaskID, accountKey: String?) -> Bool {
        guard WatchReminderResponse.complete(taskID).isAllowed(
            notificationAccount: accountKey, phoneAccount: phoneAccount),
            let row = content().row(for: taskID), !row.isCompleted
        else { return false }
        return complete(taskID)
    }

    /// Whether a tap on a notification of `accountKey` may show its task here
    /// (``WatchReminderResponse/isAllowed(notificationAccount:phoneAccount:)``).
    public func opensReminderTask(_ taskID: TaskID, accountKey: String?) -> Bool {
        WatchReminderResponse.open(taskID).isAllowed(notificationAccount: accountKey, phoneAccount: phoneAccount)
    }

    /// Queues the undo of a completion ("Mark as not done"); not while signed out.
    @discardableResult
    public func uncomplete(_ taskID: TaskID) -> Bool {
        guard let key = phoneAccount.key else { return false }
        return outbox.submit(.uncomplete(taskID, issuedAt: now(), accountKey: key))
    }

    /// Queues a dictated task for the Inbox, trimmed. Returns `false` and queues
    /// nothing for a blank title, or while the iPhone app is signed out.
    @discardableResult
    public func addFromDictation(_ title: String) -> Bool {
        addFromDictation(WatchDictation(line: title))
    }

    /// What `text` says as a task (issue #350): its title, and the date and time its
    /// words name on the Watch's clock, in the account's day (the snapshot's day start).
    public func dictation(_ text: String) -> WatchDictation {
        WatchDictation(text, now: now(), calendar: calendar, dayStartMinutes: snapshot.dayStartMinutes ?? 0)
    }

    /// Queues a reviewed dictation for the Inbox, with its recognised date and time.
    /// Returns `false` and queues nothing for a blank line, or while the iPhone app is
    /// signed out.
    @discardableResult
    public func addFromDictation(_ dictation: WatchDictation) -> Bool {
        let draft = TaskDraft(title: dictation.line)
        guard acceptsChanges, draft.canSave, WatchSchema.permitsTitle(draft.trimmedTitle) else { return false }
        return outbox.submit(
            .createFromDictation(
                title: draft.trimmedTitle, issuedAt: now(), accountKey: phoneAccount.key,
                recognised: dictation.recognised))
    }

    /// What to hand to the link now, or `nil` (see
    /// ``WatchCommandQueue/delivery(now:isPhoneReachable:force:policy:)``). Use
    /// `force: true` at launch, when the link becomes ready or the iPhone reachable, and
    /// after a new change; `false` on the periodic wake-up.
    public func delivery(isPhoneReachable: Bool, force: Bool) -> WatchDelivery? {
        guard let key = phoneAccount.key, phoneCompatibility.updateNotice == nil else { return nil }
        return outbox.delivery(isPhoneReachable: isPhoneReachable, force: force, forAccount: key)
    }

    // MARK: - Time

    /// Re-reads the account's day on the Watch's clock. Returns `true` when a new day
    /// began: the list re-buckets (yesterday's Today tasks show as overdue, yesterday's
    /// completions leave) and yesterday's final changes may leave the queue. Call it on
    /// every wake-up and when the app becomes active.
    @discardableResult
    public func refreshDay() -> Bool {
        let current = snapshot.accountDay(now(), in: calendar)
        guard current != day else { return false }
        day = current
        outbox.prune(calendar: calendar, snapshot: snapshot)
        return true
    }

    /// When the account's next day starts on the Watch: the next midnight in its calendar
    /// plus the day start the iPhone sent (``TodaySnapshot/dayStartMinutes``; with 04:30,
    /// at 04:30). At midnight when the snapshot has none (an older iPhone app).
    public var nextDayStart: Date {
        snapshot.start(of: day.adding(days: 1), in: calendar) ?? now().addingTimeInterval(3_600)
    }

    /// How long the app may sleep before its next wake-up (``refreshDay()``, then
    /// ``delivery(isPhoneReachable:force:)`` with `force: false`): until a resend or
    /// status query is due or the next day starts, whichever comes first; at least one
    /// second, at most `maximumWait` (so a changed clock or time zone is noticed).
    public func nextWake(maximumWait: TimeInterval = 60, isPhoneReachable: Bool = true) -> TimeInterval {
        let date = now()
        let retry = phoneAccount.key.flatMap {
            phoneCompatibility.updateNotice == nil
                ? queue.nextAttemptAt(forAccount: $0, isPhoneReachable: isPhoneReachable, policy: outbox.policy) : nil
        }
        let due = min(retry ?? nextDayStart, nextDayStart)
        return min(maximumWait, max(1, due.timeIntervalSince(date)))
    }

    // MARK: - Reading

    /// What the Today screen shows now: the snapshot re-bucketed with the Watch's clock,
    /// with the Watch's own changes on top.
    public func content() -> WatchTodayContent {
        let date = now()
        return WatchTodayContent(
            snapshot: snapshot.rebucketed(now: date, calendar: calendar), queue: queue, now: date,
            calendar: calendar)
    }
}
