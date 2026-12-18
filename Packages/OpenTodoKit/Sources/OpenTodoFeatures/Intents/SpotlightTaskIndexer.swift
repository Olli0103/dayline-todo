import Foundation
import OpenTodoModel
import OpenTodoRepository

extension Routed where Value == TaskID {
    /// Capture the owner at indexing time. A delayed result can arrive after sign-out.
    public var spotlightIdentifier: String {
        "task.v1." + Data(owner.storageValue.utf8).base64EncodedString() + "." + value.rawValue
    }

    public init?(spotlightIdentifier id: String) {
        let parts = id.split(separator: ".", maxSplits: 3, omittingEmptySubsequences: false)
        guard parts.count == 4, parts[0] == "task", parts[1] == "v1", !parts[3].isEmpty,
            let data = Data(base64Encoded: String(parts[2])),
            let text = String(data: data, encoding: .utf8), let owner = RouteOwner(storageValue: text),
            case .account = owner
        else { return nil }
        self.init(TaskID(String(parts[3])), owner: owner)
    }
}

/// The system's search index as the indexer uses it: Core Spotlight in the app
/// (`CoreSpotlightTaskIndex`), an in-memory fake in tests. Every item belongs to the
/// app's one domain, so ``removeAll()`` takes away exactly what the app indexed.
public protocol SpotlightTaskIndex: Sendable {
    /// Adds the items, or replaces those with the same ID.
    func index(_ items: [TaskSummary]) async throws
    /// Removes the items with these IDs.
    func remove(_ ids: [TaskID]) async throws
    /// Removes every item the app indexed.
    func removeAll() async throws
}

/// The change from what the index holds to what it should hold.
public struct SpotlightIndexChanges: Hashable, Sendable {
    /// New items and items whose title or project changed, by ID.
    public var upserts: [TaskSummary]
    /// Items to remove (completed, deleted, no longer listed), by ID.
    public var removals: [TaskID]

    public init(upserts: [TaskSummary] = [], removals: [TaskID] = []) {
        self.upserts = upserts
        self.removals = removals
    }

    public var isEmpty: Bool { upserts.isEmpty && removals.isEmpty }

    /// The changes from `indexed` to `items`.
    public static func from(_ indexed: [TaskID: TaskSummary], to items: [TaskSummary]) -> SpotlightIndexChanges {
        let wanted = Dictionary(items.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let upserts = wanted.values.filter { indexed[$0.id] != $0 }.sorted { $0.id < $1.id }
        let removals = indexed.keys.filter { wanted[$0] == nil }.sorted()
        return SpotlightIndexChanges(upserts: upserts, removals: removals)
    }
}

/// What the Spotlight index holds for the account: every open task the lists show (see
/// ``OpenTaskCatalog``) with its title and project name. Never notes or other content, and
/// never a task with an encrypted title.
public enum SpotlightTaskSet {
    public static func items(of snapshot: OpenTaskSnapshot) -> [TaskSummary] {
        let names = TaskSummary.projectNames(snapshot.projects)
        return snapshot.tasks.compactMap { task in
            guard !task.isCompleted else { return nil }
            return TaskSummary(task, projectNames: names)
        }
    }
}

/// Keeps the Spotlight index in step with the signed-in account (WP-50).
///
/// - ``follow(_:owner:)`` with the account's repository (``AccountSession/onRepositoryChange``,
///   like the intents): the index is cleared, then filled with the account's open tasks,
///   and afterwards changed with every change (a new or renamed task, a moved task or a
///   renamed project is replaced; a completed, deleted or no longer listed task is
///   removed).
/// - ``follow(_:owner:)`` with `nil` (sign-out, or the old account closing before another one
///   opens): the index is cleared and stays empty. Nothing of one account is ever left for
///   the next.
///
/// Clearing first at every start also drops what an earlier launch left behind for tasks
/// that changed while the app was not running. Updates never overlap: a new
/// ``follow(_:owner:)`` waits for the previous index call to end before it clears.
///
/// **A purge that fails is never dropped** (security review S06). The clear is tried again,
/// with growing pauses, until it succeeds or another ``follow(_:owner:)`` takes over with a
/// clear of its own; nothing is indexed, and ``indexed`` is not reset, before it has
/// succeeded. A purge the process did not live to finish needs no record of its own: the
/// app calls ``follow(_:owner:)`` at every launch (signed in, signed out or on fixture data),
/// and every ``follow(_:owner:)`` purges first, so each launch starts as if a purge were
/// pending.
///
/// **A change that fails is tried again without waiting for the next one** (audit R4). After
/// a failed call the indexer pauses (``retryDelay(after:)``: 1, 2, 4, 8 and 16 seconds, then
/// 30 seconds), and then brings the index to the account's latest tasks, not to the ones of
/// the failed call: a task that came back is not removed, a task renamed meanwhile goes in
/// with its new title. A newer list of tasks does not wait for the pause. A removal is tried
/// until it succeeded, like the purge: a completed or deleted title must not stay in
/// Spotlight while nothing else changes. A change that only adds or replaces items is given
/// up after ``upsertAttempts`` failed attempts in a row, until the account's tasks change
/// again or the app launches again. The next ``follow(_:owner:)`` ends every pause at once, so
/// what one account's attempt still had to do never reaches the index after another
/// account's purge.
@MainActor
public final class SpotlightTaskIndexer {
    /// Waits for the given time before the next attempt; throws when its task was cancelled.
    package typealias Wait = @Sendable (Duration) async throws -> Void

    /// Failed attempts in a row after which a change that only adds or replaces items waits
    /// for the next change of the account's tasks. A removal has no such limit.
    public nonisolated static let upsertAttempts = 6

    /// The pause after `failures` failed attempts in a row: 1, 2, 4, 8, 16, then 30 seconds.
    public nonisolated static func retryDelay(after failures: Int) -> Duration {
        .seconds(min(1 << min(max(failures - 1, 0), 5), 30))
    }

    /// What the index holds, as far as the indexer knows (the calls that succeeded).
    public private(set) var indexed: [TaskID: TaskSummary] = [:]
    /// Called after the index was cleared or changed: the app updates Siri's phrases that
    /// name a task. Not after a call that failed.
    public var onChange: (@MainActor () -> Void)?
    /// Failed attempts in a row to bring the index to the account's latest tasks; 0 once it
    /// holds them.
    private(set) var failedAttempts = 0
    /// Whether another attempt waits for its pause to end.
    var isRetryScheduled: Bool { retry != nil }

    private let index: any SpotlightTaskIndex
    private let wait: Wait
    private var current: Task<Void, Never>?
    /// The pause before the next attempt of the account followed now.
    private var retry: Task<Void, Never>?
    private var followed: ObjectIdentifier??
    private var followedOwner: RouteOwner?

    public convenience init(index: any SpotlightTaskIndex) {
        self.init(index: index, wait: { try await Task.sleep(for: $0) })
    }

    /// - Parameter wait: the pauses between attempts (tests: pauses the test ends).
    package init(index: any SpotlightTaskIndex, wait: @escaping Wait) {
        self.index = index
        self.wait = wait
    }

    /// Indexes `repository`'s open tasks from now on, replacing what was indexed; `nil`
    /// clears the index. Repeating the current repository changes nothing.
    public func follow(_ repository: (any Repository)?, owner: RouteOwner? = nil) {
        let identity = repository.map { ObjectIdentifier($0 as AnyObject) }
        if let followed, followed == identity, followedOwner == owner { return }
        followedOwner = owner
        followed = .some(identity)
        let previous = current
        previous?.cancel()
        // The previous account's next attempt never comes.
        retry?.cancel()
        retry = nil
        failedAttempts = 0
        current = Task { [weak self, index, wait] in
            await previous?.value
            guard !Task.isCancelled else { return }
            // A failed clear must never be followed by indexing another account.
            guard await Self.clear(index, wait: wait), !Task.isCancelled else { return }
            self?.indexed = [:]
            self?.onChange?()
            guard let repository else { return }
            // The account's lists and the ends of the pauses, one at a time.
            let (steps, input) = AsyncStream.makeStream(of: Step.self)
            let feed = Task {
                for await items in OpenTaskCatalog.items(of: repository) { input.yield(.items(items)) }
                input.finish()
            }
            defer { feed.cancel() }
            var latest: [TaskSummary] = []
            for await step in steps {
                guard !Task.isCancelled, let self else { return }
                if case let .items(items) = step { latest = items }
                self.retry?.cancel()
                self.retry = nil
                let pending = await self.apply(latest, owner: owner)
                guard !Task.isCancelled else { return }
                self.attemptEnded(leaving: pending, input: input)
            }
        }
    }

    /// Waits until the current work has ended (tests: after ``follow(_:owner:)`` with `nil`).
    public func waitUntilIdle() async {
        await current?.value
    }

    /// What the current account's work waits for.
    private enum Step: Sendable {
        /// The account's open tasks changed.
        case items([TaskSummary])
        /// A pause after a failed attempt ended.
        case retry
    }

    private static func clear(_ index: any SpotlightTaskIndex, wait: Wait) async -> Bool {
        var failures = 0
        while !Task.isCancelled {
            do {
                try await index.removeAll()
                return true
            } catch {
                failures += 1
                try? await wait(retryDelay(after: failures))
            }
        }
        return false
    }

    /// Counts a failed attempt and schedules the next one, or starts counting anew once the
    /// index holds the account's latest tasks.
    /// - Parameter pending: what the attempt left to do; `nil` when nothing.
    private func attemptEnded(leaving pending: SpotlightIndexChanges?, input: AsyncStream<Step>.Continuation) {
        guard let pending else {
            failedAttempts = 0
            return
        }
        failedAttempts += 1
        guard !pending.removals.isEmpty || failedAttempts < Self.upsertAttempts else { return }
        let delay = Self.retryDelay(after: failedAttempts)
        retry = Task { [wait] in
            guard (try? await wait(delay)) != nil else { return }
            input.yield(.retry)
        }
    }

    /// Brings the index from ``indexed`` to `items`.
    /// - Returns: what is left to do after a call failed; `nil` once the index holds `items`
    ///   (or the work was cancelled).
    private func apply(_ items: [TaskSummary], owner: RouteOwner?) async -> SpotlightIndexChanges? {
        // Keep repository IDs unchanged in the catalog and qualify only the system index.
        func indexID(_ id: TaskID) -> TaskID {
            guard let owner else { return id }
            return TaskID(TaskRef(id, owner: owner).spotlightIdentifier)
        }
        let changes = SpotlightIndexChanges.from(indexed, to: items)
        guard !changes.isEmpty else { return nil }
        var changed = false
        defer { if changed { onChange?() } }
        if !changes.removals.isEmpty {
            do {
                try await index.remove(changes.removals.map(indexID))
                guard !Task.isCancelled else { return nil }
                for id in changes.removals { indexed[id] = nil }
                changed = true
            } catch {
                // Kept in `indexed`: the next attempt removes it.
            }
        }
        guard !Task.isCancelled else { return nil }
        if !changes.upserts.isEmpty {
            do {
                let entries = changes.upserts.map { item in
                    var entry = item
                    entry.id = indexID(item.id)
                    return entry
                }
                try await index.index(entries)
                guard !Task.isCancelled else { return nil }
                for item in changes.upserts { indexed[item.id] = item }
                changed = true
            } catch {
                // Left out of `indexed`: the next attempt adds it.
            }
        }
        let remaining = SpotlightIndexChanges.from(indexed, to: items)
        return remaining.isEmpty ? nil : remaining
    }
}
