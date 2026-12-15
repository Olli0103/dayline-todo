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
/// - ``follow(_:)`` with the account's repository (``AccountSession/onRepositoryChange``,
///   like the intents): the index is cleared, then filled with the account's open tasks,
///   and afterwards changed with every change (a new or renamed task, a moved task or a
///   renamed project is replaced; a completed, deleted or no longer listed task is
///   removed).
/// - ``follow(_:)`` with `nil` (sign-out, or the old account closing before another one
///   opens): the index is cleared and stays empty. Nothing of one account is ever left for
///   the next.
///
/// Clearing first at every start also drops what an earlier launch left behind for tasks
/// that changed while the app was not running. Updates never overlap: a new
/// ``follow(_:)`` waits for the previous index call to end before it clears.
///
/// **A purge that fails is never dropped** (security review S06). The clear is tried again,
/// with growing pauses, until it succeeds or another ``follow(_:)`` takes over with a
/// clear of its own; nothing is indexed, and ``indexed`` is not reset, before it has
/// succeeded. A purge the process did not live to finish needs no record of its own: the
/// app calls ``follow(_:)`` at every launch (signed in, signed out or on fixture data), and
/// every ``follow(_:)`` purges first, so each launch starts as if a purge were pending.
@MainActor
public final class SpotlightTaskIndexer {
    /// What the index holds, as far as the indexer knows (the calls that succeeded).
    public private(set) var indexed: [TaskID: TaskSummary] = [:]
    /// Called after the index was cleared or changed: the app updates Siri's phrases that
    /// name a task.
    public var onChange: (@MainActor () -> Void)?

    private let index: any SpotlightTaskIndex
    private var current: Task<Void, Never>?
    private var followed: ObjectIdentifier??
    private var followedOwner: RouteOwner?

    public init(index: any SpotlightTaskIndex) {
        self.index = index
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
        current = Task { [weak self, index] in
            await previous?.value
            guard !Task.isCancelled else { return }
            // A failed clear must never be followed by indexing another account.
            guard await Self.clear(index), !Task.isCancelled else { return }
            self?.indexed = [:]
            self?.onChange?()
            guard let repository else { return }
            for await items in OpenTaskCatalog.items(of: repository) {
                guard !Task.isCancelled, let self else { return }
                await self.apply(items, owner: owner)
            }
        }
    }

    /// Waits until the current work has ended (tests: after ``follow(_:)`` with `nil`).
    public func waitUntilIdle() async {
        await current?.value
    }

    private static func clear(_ index: any SpotlightTaskIndex) async -> Bool {
        var delay = 1
        while !Task.isCancelled {
            do {
                try await index.removeAll()
                return true
            } catch {
                try? await Task.sleep(for: .seconds(delay))
                delay = min(delay * 2, 30)
            }
        }
        return false
    }

    private func apply(_ items: [TaskSummary], owner: RouteOwner?) async {
        // Keep repository IDs unchanged in the catalog and qualify only the system index.
        func indexID(_ id: TaskID) -> TaskID {
            guard let owner else { return id }
            return TaskID(TaskRef(id, owner: owner).spotlightIdentifier)
        }
        let changes = SpotlightIndexChanges.from(indexed, to: items)
        guard !changes.isEmpty else { return }
        defer { onChange?() }
        if !changes.removals.isEmpty {
            do {
                try await index.remove(changes.removals.map(indexID))
                guard !Task.isCancelled else { return }
                for id in changes.removals { indexed[id] = nil }
            } catch {
                // Kept in `indexed`: the next change tries again.
            }
        }
        if !changes.upserts.isEmpty {
            do {
                let entries = changes.upserts.map { item in
                    var entry = item
                    entry.id = indexID(item.id)
                    return entry
                }
                try await index.index(entries)
                guard !Task.isCancelled else { return }
                for item in changes.upserts { indexed[item.id] = item }
            } catch {
                // Left out of `indexed`: the next change tries again.
            }
        }
    }
}
