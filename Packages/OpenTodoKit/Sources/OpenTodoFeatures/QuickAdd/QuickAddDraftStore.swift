import Foundation

/// Keeps the Quick Add draft across app termination, so text the user typed is never
/// lost (docs/design.md principle 3). Quick Add writes every change: an edited draft
/// is stored, an unedited, saved or discarded one is removed (`nil`).
@MainActor
public protocol QuickAddDraftStore: AnyObject {
    /// The stored draft, or `nil` if there is none or it can't be read.
    func load() -> QuickAddDraft?
    /// Stores `draft`, or removes the stored draft for `nil`.
    func save(_ draft: QuickAddDraft?)
    /// Writes a draft that ``save(_:)`` only scheduled, now. Stores that write at once
    /// (the default) have nothing to do.
    func flush()
}

extension QuickAddDraftStore {
    public func flush() {}
}

/// A draft store in memory, for tests and previews.
@MainActor
public final class InMemoryQuickAddDraftStore: QuickAddDraftStore {
    public private(set) var draft: QuickAddDraft?
    /// How many times ``save(_:)`` was called.
    public private(set) var saveCount = 0

    public init(draft: QuickAddDraft? = nil) {
        self.draft = draft
    }

    public func load() -> QuickAddDraft? { draft }

    public func save(_ draft: QuickAddDraft?) {
        self.draft = draft
        saveCount += 1
    }
}

/// A draft store in one small JSON file, written atomically on every change, so a
/// draft survives the app being terminated at any moment.
///
/// A missing, damaged or outdated file reads as "no draft": the draft is a safety net
/// and never blocks Quick Add. Write errors are ignored for the same reason; the draft
/// stays in memory and the next change tries again.
@MainActor
public final class FileQuickAddDraftStore: QuickAddDraftStore {
    public let url: URL

    /// - Parameter url: The file. Its folder is created when needed.
    public init(url: URL) {
        self.url = url
    }

    public func load() -> QuickAddDraft? {
        guard let data = try? Data(contentsOf: url),
            let stored = try? JSONDecoder().decode(Stored.self, from: data),
            stored.version == Self.version
        else { return nil }
        return stored.draft
    }

    public func save(_ draft: QuickAddDraft?) {
        guard let draft else {
            try? FileManager.default.removeItem(at: url)
            return
        }
        guard let data = try? JSONEncoder().encode(Stored(version: Self.version, draft: draft)) else { return }
        do {
            try data.write(to: url, options: .atomic)
        } catch {
            // The folder may not exist yet.
            try? FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? data.write(to: url, options: .atomic)
        }
    }

    private static let version = 1

    private struct Stored: Codable {
        var version: Int
        var draft: QuickAddDraft
    }
}

/// The Quick Add draft of one account (issue #123): the live app keeps it in the account's
/// data folder (``AccountDataFolder/quickAddDraft``), so sign-out deletes it with the
/// account's other local data and another account never sees it.
///
/// ``AccountSession`` makes one when the account's repository opens and closes it when the
/// repository closes (sign-out, or another account signing in). A closed store reads no
/// draft and writes none, so a Quick Add still open on the old account can't write its
/// draft back after the folder was deleted, or into another account.
@MainActor
public final class AccountQuickAddDraftStore: QuickAddDraftStore {
    private var store: (any QuickAddDraftStore)?

    /// - Parameter store: Where the draft is kept while the account is open.
    public init(_ store: any QuickAddDraftStore) {
        self.store = store
    }

    /// Whether ``close()`` was called.
    public var isClosed: Bool { store == nil }

    public func load() -> QuickAddDraft? {
        store?.load()
    }

    public func save(_ draft: QuickAddDraft?) {
        store?.save(draft)
    }

    public func flush() {
        store?.flush()
    }

    /// Ends the store: from now on it reads no draft and writes none. The stored draft
    /// itself is left to the account's owner (sign-out deletes it with the folder).
    public func close() {
        store = nil
    }
}

/// Writes the Quick Add draft at most once per ``delay`` instead of on every keystroke
/// (WP-61, issue #32). ``FileQuickAddDraftStore`` encodes the draft and replaces its file
/// atomically on the main actor; on every keystroke that is a file write per character,
/// which a slow disk or a long draft turns into typing lag.
///
/// - **Edits** are kept in memory and written ``delay`` after the first unwritten one,
///   whatever comes after it: continuous typing is written every ``delay``, never
///   starved, and the last edit is written ``delay`` after it was made. So at most
///   ``delay`` of typing is ever only in memory.
/// - **Removal** (`nil`: saved, discarded, unedited) is written at once and drops a
///   scheduled write, so a relaunch never restores a task that was already added.
/// - ``load()`` answers with the unwritten draft, so another window on the same store
///   sees the latest text.
/// - ``flush()`` writes now. The app calls it when it leaves the foreground and before it
///   terminates, so a draft survives being quit, the app switcher and the system ending
///   a suspended app.
@MainActor
public final class CoalescingQuickAddDraftStore: QuickAddDraftStore {
    /// Where the draft is written.
    public let base: any QuickAddDraftStore
    /// How long an edit may stay only in memory.
    public let delay: Duration

    private let sleep: @Sendable (Duration) async throws -> Void
    private var pending: QuickAddDraft?
    private var scheduledWrite: Task<Void, Never>?

    /// - Parameters:
    ///   - base: Where the draft is written.
    ///   - delay: How long an edit may stay only in memory (half a second by default:
    ///     shorter than it takes to leave the app, longer than the pause between keys).
    ///   - sleep: Waits for `delay` (tests pass one they control).
    public init(
        _ base: any QuickAddDraftStore,
        delay: Duration = .milliseconds(500),
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) {
        self.base = base
        self.delay = delay
        self.sleep = sleep
    }

    /// `true` while an edit is only in memory.
    public var hasUnwrittenDraft: Bool { pending != nil }

    public func load() -> QuickAddDraft? {
        pending ?? base.load()
    }

    public func save(_ draft: QuickAddDraft?) {
        guard let draft else {
            cancelScheduledWrite()
            pending = nil
            base.save(nil)
            return
        }
        pending = draft
        guard scheduledWrite == nil else { return }
        scheduledWrite = Task { [weak self, delay, sleep] in
            try? await sleep(delay)
            guard !Task.isCancelled else { return }
            self?.flush()
        }
    }

    public func flush() {
        cancelScheduledWrite()
        guard let draft = pending else { return }
        pending = nil
        base.save(draft)
    }

    private func cancelScheduledWrite() {
        scheduledWrite?.cancel()
        scheduledWrite = nil
    }
}

/// One Quick Add draft of the app that follows the account: the windows' one, or the Mac's
/// Quick Entry panel's (issue #253). It hands out a ``CoalescingQuickAddDraftStore`` around
/// the account's store, so typing writes the file at most once per delay, and builds a new
/// one when the app points it at another account's store (``use(_:)``).
///
/// A Quick Add model keeps the ``store`` it was built with. So a window or panel still open
/// on the previous account keeps writing into that account's store, which drops the draft
/// once the account is closed (``AccountQuickAddDraftStore``), and never into the new one.
@MainActor
public final class QuickAddDraftSlot {
    /// The store Quick Add models are built on now.
    public private(set) var store: CoalescingQuickAddDraftStore

    private let delay: Duration
    private let sleep: @Sendable (Duration) async throws -> Void

    /// - Parameters:
    ///   - base: Where the draft is written until ``use(_:)`` names another store (in memory
    ///     by default, until the app knows the account).
    ///   - delay: How long an edit may stay only in memory (``CoalescingQuickAddDraftStore``).
    ///   - sleep: Waits for `delay` (tests pass one they control).
    public init(
        _ base: any QuickAddDraftStore = InMemoryQuickAddDraftStore(),
        delay: Duration = .milliseconds(500),
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) {
        self.delay = delay
        self.sleep = sleep
        store = CoalescingQuickAddDraftStore(base, delay: delay, sleep: sleep)
    }

    /// The draft goes to `base` from now on. What the previous store has not written yet is
    /// written first, into its own store: the previous account's file, or nowhere when that
    /// account is already closed (signed out, or replaced by another account). The same
    /// `base` again keeps the current store, so models built on it stay current.
    public func use(_ base: any QuickAddDraftStore) {
        guard store.base !== base else { return }
        store.flush()
        store = CoalescingQuickAddDraftStore(base, delay: delay, sleep: sleep)
    }

    /// Writes the draft that is only in memory, now.
    public func flush() {
        store.flush()
    }
}
