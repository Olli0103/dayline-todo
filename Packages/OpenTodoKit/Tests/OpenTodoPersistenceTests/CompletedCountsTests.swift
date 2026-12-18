import Foundation
import GRDB
import OpenTodoFixtures
import OpenTodoModel
import Synchronization
import Testing
@testable import OpenTodoPersistence

/// The completed counts (the Completed › All and project totals, and each project's count)
/// follow every commit without counting the whole history again (audit A-3).
@Suite("Completed counts: only what a commit changed is counted again")
struct CompletedCountsTests {
    private static let now = Fixtures.referenceDate

    @Test("A commit that leaves the completed history alone counts none of it")
    func titleEdit() async throws {
        let (queue, store) = try await Self.seededStore()
        let all = store.observeCompleted(.all, limit: 5)
        let counts = store.observeCompletedTaskCounts()
        #expect(await value(from: all)?.totalCount == 8)
        #expect(await value(from: counts) == ["A": 3, "B": 2, "C": 2])

        let statements = try await Self.countingStatements(in: queue) {
            var renamed = Self.history.first { $0.id == "a1" }!
            renamed.title = "Renamed"
            try await store.write { [renamed] in try $0.upsertTask(renamed) }
            #expect(await value(from: all) { $0.tasks.contains { $0.title == "Renamed" } }?.totalCount == 8)
        }
        #expect(statements.isEmpty, "\(statements)")
    }

    @Test("Completing a task counts its project again, and no other")
    func completion() async throws {
        let (queue, store) = try await Self.seededStore()
        let all = store.observeCompleted(.all, limit: 5)
        let counts = store.observeCompletedTaskCounts()
        #expect(await value(from: all)?.totalCount == 8)
        #expect(await value(from: counts)?["A"] == 3)

        let statements = try await Self.countingStatements(in: queue) {
            var done = Self.history.first { $0.id == "a-open" }!
            done.completedAt = Self.now
            try await store.write { [done] in try $0.upsertTask(done) }
            #expect(await value(from: all) { $0.totalCount == 9 } != nil)
            #expect(await value(from: counts) { $0["A"] == 4 } != nil)
        }
        #expect(statements.count == 1 && statements.allSatisfy { $0.contains("'A'") }, "\(statements)")
    }

    @Test("Every change of the completed history gives the counts of the model rule", arguments: [
        StoreKind.sqliteInMemory, .sqliteFile,
    ])
    func parity(kind: StoreKind) async throws {
        let reference = InMemoryLocalStore(deviceID: "test-device")
        let store = try kind.make()
        for store in [reference, store] as [any LocalStore] { try await Self.seed(store) }
        let observed = Observed(store: store)

        for (step, change) in Self.changes.enumerated() {
            for store in [reference, store] as [any LocalStore] {
                do {
                    try await store.write { try change($0) }
                } catch is Rollback {}
            }
            let expected = try await Counts(snapshotOf: reference)
            #expect(try await Counts(snapshotOf: store) == expected, "Step \(step)")
            #expect(await observed.next { $0 == expected } == expected, "Step \(step)")
        }
    }

    @Test("A commit by another connection is counted in full at the next commit")
    func otherConnection() async throws {
        let url = try TemporaryDatabase.makeURL()
        let store = try SQLiteLocalStore(fileURL: url, faultInjector: nil)
        try await Self.seed(store)
        let all = store.observeCompleted(.all, limit: 5)
        let counts = store.observeCompletedTaskCounts()
        #expect(await value(from: all)?.totalCount == 8)
        #expect(await value(from: counts)?["B"] == 2)

        let other = try DatabaseQueue(path: url.path)
        try await other.write { db in
            try db.execute(sql: "UPDATE tasks SET completed_at = 1 WHERE id = 'b-open'")
        }
        // The store does not notice that commit; its next one counts everything again.
        var renamed = Self.history.first { $0.id == "a-open" }!
        renamed.title = "Renamed"
        try await store.write { [renamed] in try $0.upsertTask(renamed) }
        #expect(await value(from: all) { $0.totalCount == 9 } != nil)
        #expect(await value(from: counts) { $0["B"] == 3 } != nil)
    }

    @Test("A project's completed tasks are counted again from the index alone")
    func recountPlan() async throws {
        let queue = try DatabaseQueue()
        _ = try SQLiteLocalStore(writer: queue, faultInjector: nil)
        let plans = try await queue.read { db in
            try [ProjectID?.some("A"), nil].map { project in
                let (sql, arguments) = SQLiteQueries.completedCountStatement(project: project)
                let detail = try Row.fetchAll(db, sql: "EXPLAIN QUERY PLAN " + sql, arguments: arguments)
                return detail.map { $0["detail"] as String }.joined(separator: "; ")
            }
        }
        for plan in plans {
            #expect(plan.contains("COVERING INDEX tasks_completed_by_project (project_id"), "\(plan)")
        }
    }

    // MARK: - Data

    /// A: 3 completed, 1 open. B: 2 completed, 1 open. C (archived): 2 completed. D (deleted
    /// by ``seed(_:)``): 1 completed. No project: 3 completed, a skipped occurrence and a
    /// deleted task.
    private static let projects = [
        Project(id: "A", name: "A"), Project(id: "B", name: "B"),
        Project(id: "C", name: "C", isArchived: true), Project(id: "D", name: "D"),
    ]

    private static var history: [TaskItem] {
        func task(_ id: TaskID, _ project: ProjectID?, completed: Bool = true, minutes: Double = 0) -> TaskItem {
            TaskItem(
                id: id, title: id.rawValue, completedAt: completed ? now.addingTimeInterval(-minutes * 60) : nil,
                projectID: project, createdAt: now.addingTimeInterval(-86_400))
        }
        var skipped = task("none-skipped", nil, minutes: 9)
        skipped.serverFacts.isSkipped = true
        var deleted = task("none-deleted", nil, minutes: 10)
        deleted.deletedAt = now
        return [
            task("a1", "A", minutes: 1), task("a2", "A", minutes: 2), task("a3", "A", minutes: 3),
            task("a-open", "A", completed: false),
            task("b1", "B", minutes: 4), task("b2", "B", minutes: 5), task("b-open", "B", completed: false),
            task("c1", "C", minutes: 6), task("c2", "C", minutes: 7),
            task("d1", "D", minutes: 8),
            task("none1", nil, minutes: 11), task("none2", nil, minutes: 12), task("none3", nil, minutes: 13),
            skipped, deleted,
        ]
    }

    /// Completed › All: A, B and no project, 3 + 2 + 3.
    private static func seed(_ store: any LocalStore) async throws {
        try await store.write { tx in
            for project in projects { try tx.upsertProject(project) }
            for task in history { try tx.upsertTask(task) }
            try tx.setProjectDeletedAt("D", now)
        }
    }

    private static func seededStore() async throws -> (DatabaseQueue, SQLiteLocalStore) {
        let queue = try DatabaseQueue()
        let store = try SQLiteLocalStore(writer: queue, faultInjector: nil)
        try await seed(store)
        return (queue, store)
    }

    /// One change of the completed history per step, applied to every store alike.
    private static let changes: [@Sendable (any LocalStoreTransaction) throws -> Void] = [
        { tx in try tx.upsertTask(edited("a-open") { $0.completedAt = now }) },
        { tx in try tx.upsertTask(edited("b1") { $0.completedAt = nil }) },
        { tx in try tx.upsertTask(edited("none1") { $0.deletedAt = now }) },
        { tx in try tx.upsertTask(edited("none2") { $0.serverFacts.isSkipped = true }) },
        { tx in try tx.upsertTask(edited("none-skipped") { $0.serverFacts.isSkipped = false }) },
        { tx in try tx.upsertTask(edited("a1") { $0.projectID = "B" }) },
        { tx in
            try tx.upsertTask(edited("a2") { $0.projectID = nil })
            try tx.upsertTask(edited("none3") { $0.projectID = "A" })
        },
        { tx in try tx.upsertProject(Project(id: "B", name: "B", isArchived: true)) },
        { tx in try tx.upsertProject(Project(id: "C", name: "C")) },
        { tx in try tx.setProjectDeletedAt("D", nil) },
        { tx in try tx.setProjectDeletedAt("A", now) },
        { tx in try tx.removeTask("c1") },
        { tx in try tx.upsertTask(edited("none-deleted") { $0.deletedAt = nil }) },
        { tx in try tx.upsertTask(edited("c2") { $0.title = "Only the title" }) },
        { tx in
            // Rolled back: nothing of it stays.
            try tx.upsertTask(edited("c2") { $0.completedAt = nil })
            throw Rollback()
        },
        { tx in try tx.upsertTask(edited("c2") { $0.completedAt = nil }) },
    ]

    private struct Rollback: Error {}

    private static func edited(_ id: TaskID, _ change: (inout TaskItem) -> Void) -> TaskItem {
        var task = history.first { $0.id == id }!
        change(&task)
        return task
    }

    /// The SQL of every statement `body` runs on `queue` that counts completed tasks.
    private static func countingStatements(
        in queue: DatabaseQueue, during body: () async throws -> Void
    ) async throws -> [String] {
        let statements = Mutex<[String]>([])
        try await queue.writeWithoutTransaction { db in
            db.trace { event in
                guard case let .statement(statement) = event else { return }
                let sql = statement.expandedSQL
                if sql.contains("COUNT("), sql.contains("completed_at IS NOT NULL") {
                    statements.withLock { $0.append(sql) }
                }
            }
        }
        try await body()
        // Every observation of the commit has run once the writer is free again.
        try await queue.writeWithoutTransaction { db in db.trace(options: []) }
        return statements.withLock { $0 }
    }
}

/// The three counts of a store.
private struct Counts: Equatable, Sendable {
    var all: Int
    var project: Int
    var byProject: [ProjectID: Int]

    init(all: Int, project: Int, byProject: [ProjectID: Int]) {
        (self.all, self.project, self.byProject) = (all, project, byProject)
    }

    /// From `store`'s snapshots.
    init(snapshotOf store: any LocalStore) async throws {
        all = try await store.completedSnapshot(.all, limit: 2).totalCount
        project = try await store.completedSnapshot(.project("A"), limit: 2).totalCount
        byProject = try await store.openTaskCountsSnapshot(now: Fixtures.referenceDate, calendar: Fixtures.referenceCalendar)
            .completedProjects ?? [:]
    }
}

/// The counts of a store, read from its observations as they come.
private final class Observed: Sendable {
    private struct Latest {
        var all: Int?
        var project: Int?
        var byProject: [ProjectID: Int]?

        var counts: Counts? {
            guard let all, let project, let byProject else { return nil }
            return Counts(all: all, project: project, byProject: byProject)
        }
    }

    private let latest = Mutex(Latest())
    private let readers = Mutex<[Task<Void, Never>]>([])

    init(store: any LocalStore) {
        let all = store.observeCompleted(.all, limit: 2)
        let project = store.observeCompleted(.project("A"), limit: 2)
        let byProject = store.observeCompletedTaskCounts()
        let readers = [
            Task { [weak self] in for await page in all { self?.latest.withLock { $0.all = page.totalCount } } },
            Task { [weak self] in for await page in project { self?.latest.withLock { $0.project = page.totalCount } } },
            Task { [weak self] in for await counts in byProject { self?.latest.withLock { $0.byProject = counts } } },
        ]
        self.readers.withLock { $0 = readers }
    }

    deinit {
        for reader in readers.withLock({ $0 }) { reader.cancel() }
    }

    /// The first counts that satisfy `predicate`, or the last ones seen after a while.
    func next(where predicate: (Counts) -> Bool) async -> Counts? {
        let deadline = ContinuousClock.now + .seconds(5)
        while ContinuousClock.now < deadline {
            if let counts = latest.withLock({ $0.counts }), predicate(counts) { return counts }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return latest.withLock { $0.counts }
    }
}
