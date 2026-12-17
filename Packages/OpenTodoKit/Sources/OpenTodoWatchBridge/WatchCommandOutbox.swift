import Foundation
import OpenTodoModel

/// The Watch's durable command queue: a ``WatchCommandQueue`` that is saved through a
/// ``WatchBridgeStorage`` after every change, so "Saved on Watch" survives a restart
/// (docs/architecture.md, "Watch"), plus the resend decisions of a
/// ``WatchResendPolicy``.
///
/// Unsent changes exist nowhere else, so a stored queue that cannot be read is never taken
/// for an empty one and never overwritten:
/// - **Cannot be read right now** (the file is there, reading it fails): it stays where it is
///   and is tried again (``retryLoading()``). A change made meanwhile moves it aside first; if
///   even that fails, the change is only in memory (``isPersisted``).
/// - **Damaged, or of a newer app version** (read, but does not decode): it is set aside at once.
/// - Copies set aside are tried again at every launch, and their changes taken over once they
///   can be read (after an app update, for example), in time order with the queue's own
///   (``WatchCommandQueue/merge(earlier:)``). ``WatchCommandQueue/unreadableSince`` tells the
///   user until then. A copy that still does not decode after ``setAsideLifetime`` is deleted
///   (audit G-11), and the notice with the last one.
///
/// The Watch's Today model owns one and hands each ``WatchDelivery`` it returns to the
/// WatchConnectivity link. Main-actor bound, like the model.
@MainActor
public final class WatchCommandOutbox {
    /// How long a copy set aside that does not decode is tried again before it is deleted
    /// (audit G-11). A month covers app updates that bring a newer format along; a copy that
    /// cannot be read at all right now (a load error) is kept, since that may pass.
    public static let setAsideLifetime: TimeInterval = 30 * 24 * 3_600

    public private(set) var queue: WatchCommandQueue
    public let policy: WatchResendPolicy
    /// `false` after the last save failed (the queue is still held in memory and saved
    /// again with the next change).
    public private(set) var isPersisted = true

    private let storage: any WatchBridgeStorage
    private let now: () -> Date
    /// The stored queue is there but could not be read: not to be overwritten.
    private var isStoredQueueUnread = false
    /// A copy was set aside in this run because it could not be read; it may be readable
    /// later in the same run.
    private var retriesCopies = false

    /// Loads the queue from `storage`, with what an earlier launch had to set aside. A
    /// missing file starts an empty queue; so does an unreadable one, which is kept.
    public init(
        storage: any WatchBridgeStorage,
        policy: WatchResendPolicy = .standard,
        now: @escaping () -> Date = { Date() }
    ) {
        self.storage = storage
        self.policy = policy
        self.now = now
        self.queue = WatchCommandQueue()
        loadStored()
        recoverCopies()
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

    /// The user read the notice about an unreadable queue. Its copy is kept.
    public func dismissUnreadable() {
        guard queue.unreadableSince != nil else { return }
        queue.unreadableSince = nil
        persist()
    }

    // MARK: - Unassigned captures

    /// Makes unassigned changes those of the account `key` and saves
    /// (``WatchCommandQueue/assign(_:toAccount:now:)``).
    @discardableResult
    func assign(_ ids: Set<CommandID>, toAccount key: String) -> Bool {
        guard queue.assign(ids, toAccount: key, now: now()) else { return false }
        persist()
        return true
    }

    /// Deletes an unassigned change and saves.
    @discardableResult
    func removeUnassigned(_ id: CommandID) -> Bool {
        guard queue.removeUnassigned(id) else { return false }
        persist()
        return true
    }

    // MARK: - Loading and saving

    /// Tries again to read a stored queue that could not be read. Returns `true` when its
    /// changes were taken over; the owner then drops those of another account. Cheap when
    /// everything was read.
    @discardableResult
    public func retryLoading() -> Bool {
        var changed = false
        if isStoredQueueUnread {
            changed = loadStored()
            // What was made meanwhile is only in memory.
            if !isStoredQueueUnread { persist() }
        }
        if retriesCopies, recoverCopies() { changed = true }
        return changed
    }

    /// Reads the stored queue in front of ``queue``. `true` when it had something.
    @discardableResult
    private func loadStored() -> Bool {
        let data: Data?
        do {
            data = try storage.load()
        } catch {
            isStoredQueueUnread = true
            isPersisted = false
            return false
        }
        isStoredQueueUnread = false
        guard let data else { return false }
        guard let stored = try? WatchMessageCoder.decode(WatchCommandQueue.self, from: data) else {
            isStoredQueueUnread = !setStoredAside()
            // Keeps the note; not yet possible when the damaged file is still in place.
            if isStoredQueueUnread { isPersisted = false } else { persist() }
            return !isStoredQueueUnread
        }
        queue.merge(earlier: stored)
        return true
    }

    /// Moves the stored queue out of the way and notes it for the user. `false` when that
    /// failed: it must not be overwritten.
    private func setStoredAside() -> Bool {
        do {
            try storage.setAside()
        } catch {
            return false
        }
        queue.unreadableSince = queue.unreadableSince ?? now()
        return true
    }

    /// Takes over the copies set aside that can be read by now. A copy is deleted only once
    /// its changes are saved, or when it still does not decode after ``setAsideLifetime``.
    /// `true` when changes were taken over.
    @discardableResult
    private func recoverCopies() -> Bool {
        guard !isStoredQueueUnread else { return false }
        var recovered: [String] = []
        var expired = 0
        let names = storage.setAsideNames()
        // The latest first: at the same moment, an older copy's change goes first.
        for name in names.reversed() {
            guard let data = try? storage.loadSetAside(name) else { continue }
            guard let copy = try? WatchMessageCoder.decode(WatchCommandQueue.self, from: data) else {
                if isExpired(name), (try? storage.removeSetAside(name)) != nil { expired += 1 }
                continue
            }
            queue.merge(earlier: copy)
            recovered.append(name)
        }
        let isEverythingRead = recovered.count + expired == names.count
        if isEverythingRead { retriesCopies = false }
        guard !recovered.isEmpty || expired > 0 else { return false }
        if isEverythingRead { queue.unreadableSince = nil }
        persist()
        if isPersisted {
            for name in recovered { try? storage.removeSetAside(name) }
        }
        return !recovered.isEmpty
    }

    /// Set aside longer than ``setAsideLifetime`` ago. A copy of unknown age is kept.
    private func isExpired(_ name: String) -> Bool {
        guard let setAsideAt = storage.setAsideDate(name) else { return false }
        return now().timeIntervalSince(setAsideAt) > Self.setAsideLifetime
    }

    private func persist() {
        if isStoredQueueUnread {
            guard setStoredAside() else {
                isPersisted = false
                return
            }
            isStoredQueueUnread = false
            retriesCopies = true
        }
        isPersisted = storage.saveValue(queue)
    }
}
