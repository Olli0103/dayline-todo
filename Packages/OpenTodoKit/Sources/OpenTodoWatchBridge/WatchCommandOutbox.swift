import Foundation
import OpenTodoModel

/// The Watch's durable command queue: a ``WatchCommandQueue`` that is saved through a
/// ``WatchBridgeStorage`` after every change, so "Saved on Watch" survives a restart
/// (docs/architecture.md, "Watch"), plus the resend decisions of a
/// ``WatchResendPolicy``.
///
/// The Watch's Today model owns one and hands each ``WatchDelivery`` it returns to the
/// WatchConnectivity link. Main-actor bound, like the model.
@MainActor
public final class WatchCommandOutbox {
    public private(set) var queue: WatchCommandQueue
    public let policy: WatchResendPolicy
    /// `false` after the last save failed (the queue is still held in memory and saved
    /// again with the next change).
    public private(set) var isPersisted = true

    private let storage: any WatchBridgeStorage
    private let now: () -> Date

    /// Loads the queue from `storage`. A missing or damaged file starts an empty queue.
    public init(
        storage: any WatchBridgeStorage,
        policy: WatchResendPolicy = .standard,
        now: @escaping () -> Date = { Date() }
    ) {
        self.storage = storage
        self.policy = policy
        self.now = now
        self.queue = storage.loadValue(WatchCommandQueue.self) ?? WatchCommandQueue()
    }

    /// An outbox that keeps nothing on disk (previews, the prototype).
    public static func inMemory(now: @escaping () -> Date = { Date() }) -> WatchCommandOutbox {
        WatchCommandOutbox(storage: InMemoryWatchBridgeStorage(), now: now)
    }

    /// Queues a new command ("Saved on Watch") and saves. Returns `false` for a
    /// duplicate ID. Send it with ``delivery(isPhoneReachable:force:)`` (`force: true`).
    @discardableResult
    public func submit(_ command: WatchCommand) -> Bool {
        guard queue.enqueue(command, now: now()) else { return false }
        persist()
        return true
    }

    /// Applies an ack from the iPhone and saves. Returns `true` when a state changed.
    @discardableResult
    public func apply(_ ack: Ack) -> Bool {
        guard queue.apply(ack, now: now(), policy: policy) else { return false }
        persist()
        return true
    }

    /// What to send now, or `nil`; see ``WatchCommandQueue/delivery(now:isPhoneReachable:force:policy:)``.
    /// Saves the updated send bookkeeping.
    public func delivery(isPhoneReachable: Bool, force: Bool = false, forAccount accountKey: String? = nil) -> WatchDelivery? {
        let delivery = queue.delivery(
            now: now(), isPhoneReachable: isPhoneReachable, force: force, policy: policy, forAccount: accountKey)
        if delivery != nil { persist() }
        return delivery
    }

    /// When something is next due, for scheduling ``delivery(isPhoneReachable:force:)``.
    public var nextAttemptAt: Date? { queue.nextAttemptAt }

    /// Drops final changes the Watch no longer needs (see
    /// ``WatchCommandQueue/prune(now:calendar:snapshot:maximumFinalChanges:)``).
    public func prune(calendar: Calendar, snapshot: TodaySnapshot) {
        if queue.prune(now: now(), calendar: calendar, snapshot: snapshot) { persist() }
    }

    /// Drops the changes that are not for `account` and saves (see
    /// ``WatchCommandQueue/discardChanges(notFor:now:)``). Returns `true` when something
    /// was dropped.
    @discardableResult
    public func discardChanges(notFor account: WatchPhoneAccount) -> Bool {
        guard queue.discardChanges(notFor: account, now: now()) else { return false }
        persist()
        return true
    }

    /// Forgets the notice about dropped changes and saves.
    public func dismissDiscarded() {
        if queue.dismissDiscarded() { persist() }
    }

    private func persist() {
        isPersisted = storage.saveValue(queue)
    }
}
