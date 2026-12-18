import Foundation
import GRDB
import OpenTodoFixtures
import OpenTodoModel
import Synchronization
import Testing
@testable import OpenTodoPersistence

/// The outline's subtask rows follow every commit without reading all of them again (audit
/// R6, ``SubtaskRowsCache``): a commit that changes no subtask row reads none of them, one
/// that does reads only the children of the parents it touched. The rows stay those of a
/// full read, in list order, through moves, deletions, offline changes, sync and cycles.
@Suite("Subtask rows: a commit reads only the parents it touched")
struct SubtaskRowsCacheTests {
    private static let now = Fixtures.referenceDate

    // MARK: Statements

    @Test("A commit that changes no subtask row reads none of them")
    func unrelatedCommits() async throws {
        let (store, queue) = try await Self.seededStore()
        let rows = Received(store.observeSubtaskRows())
        let initial = try await Self.fullRead(queue)
        #expect(await rows.received { $0 == initial })

        let changes: [(String, @Sendable (any LocalStore) async throws -> Void)] = [
            ("the title of a task without parent or children", Self.edit("lonely") { $0.title = "Renamed" }),
            ("a parent's title", Self.edit("a") { $0.title = "Renamed parent" }),
            ("a parent's completion", Self.edit("a") { $0.completedAt = Self.now }),
            ("a completed task's title", Self.edit("done") { $0.title = "Renamed done" }),
            ("a project's name", { try await $0.write { try $0.upsertProject(Project(id: "P1", name: "Renamed")) } }),
            ("an offline change without a parent", Self.offlineTitle("lonely", "Offline")),
        ]
        for (name, change) in changes {
            let statements = try await Self.subtaskStatements(in: queue) { try await change(store) }
            #expect(statements.isEmpty, "\(name): \(statements)")
        }
        #expect(try await Self.fullRead(queue) == initial)
        #expect(rows.values.last == initial)
    }

    @Test("A subtask's change reads the children of its parents, and no others")
    func touchedParents() async throws {
        let (store, queue) = try await Self.seededStore()
        let rows = Received(store.observeSubtaskRows())
        #expect(await rows.received { !$0.isEmpty })

        let completion = try await Self.subtaskStatements(in: queue) {
            try await Self.edit("a1") { $0.completedAt = Self.now }(store)
        }
        #expect(completion.count == 1 && completion.allSatisfy(Self.reads(parents: ["a"])), "\(completion)")

        let move = try await Self.subtaskStatements(in: queue) {
            try await Self.edit("a1") { $0.parentID = "b" }(store)
        }
        #expect(move.count == 1 && move.allSatisfy(Self.reads(parents: ["a", "b"])), "\(move)")

        // A parent's project decides whether its children are rows.
        let parentMoved = try await Self.subtaskStatements(in: queue) {
            try await Self.edit("b") { $0.projectID = "P2" }(store)
        }
        #expect(parentMoved.count == 1 && parentMoved.allSatisfy(Self.reads(parents: ["b"])), "\(parentMoved)")

        let offline = try await Self.subtaskStatements(in: queue) {
            try await Self.offlineTitle("d1", "Offline")(store)
        }
        #expect(offline.count == 1 && offline.allSatisfy(Self.reads(parents: ["d"])), "\(offline)")

        #expect(await rows.latest(is: try await Self.fullRead(queue)))
    }

    @Test("Only the parents' children are read, from the parent index")
    func queryPlan() async throws {
        let (_, queue) = try await Self.seededStore()
        let plan = try await queue.read { db in
            try Row.fetchAll(db, sql: "EXPLAIN QUERY PLAN " + Self.touchedParentsSQL(db), arguments: ["[\"a\"]"])
                .map { $0["detail"] as String }
        }
        #expect(plan.contains { $0.contains("tasks_by_parent") }, "\(plan)")
        #expect(!plan.contains { $0.hasPrefix("SCAN t") }, "No scan of every task: \(plan)")
    }

    // MARK: The rows of a full read

    @Test("Every kind of change gives the rows of a full read, in both windows", arguments: WriterKind.allCases)
    func parity(kind: WriterKind) async throws {
        let reference = InMemoryLocalStore(deviceID: "test-device")
        let (store, writer) = try Self.store(kind)
        for store in [reference, store] as [any LocalStore] { try await seed(store, Self.tree) }
        // Two windows observe the rows, each with a stream of its own.
        let windows = [Received(store.observeSubtaskRows()), Received(store.observeSubtaskRows())]

        for (step, (name, change)) in Self.changes.enumerated() {
            for store in [reference, store] as [any LocalStore] {
                do {
                    try await change(store)
                } catch is Rollback {}
            }
            let expected = try #require(await value(from: reference.observeSubtaskRows()), "\(name)")
            let full = try await Self.fullRead(writer)
            #expect(full == expected, "Step \(step), \(name): the full read")
            for window in windows {
                #expect(await window.latest(is: expected), "Step \(step), \(name): \(window.values.last ?? [])")
            }
        }
    }

    @Test("A commit by another connection is read in full at the next commit")
    func otherConnection() async throws {
        let url = try TemporaryDatabase.makeURL()
        let store = try SQLiteLocalStore(fileURL: url, faultInjector: nil)
        try await seed(store, Self.tree)
        let rows = Received(store.observeSubtaskRows())
        #expect(await rows.received { $0.contains { $0.id == "a1" && $0.title == "a1" } })

        let other = try DatabaseQueue(path: url.path)
        try await other.write { db in try db.execute(sql: "UPDATE tasks SET title = 'Elsewhere' WHERE id = 'a1'") }
        // The store does not notice that commit; its next one reads every row again.
        try await Self.edit("lonely") { $0.title = "Renamed" }(store)
        #expect(await rows.received { $0.contains { $0.id == "a1" && $0.title == "Elsewhere" } })
        try other.close()
    }

    @Test("A damaged subtask is left out and counted while other parents change")
    func damagedSubtask() async throws {
        let (store, queue) = try await Self.seededStore()
        let rows = Received(store.observeSubtaskRows())
        #expect(await rows.received { $0.contains { $0.id == "a1" } })

        // Each health check reads a stream of its own to its end; none is cancelled while
        // the store may report a change.
        try await queue.write { db in try db.execute(sql: "UPDATE tasks SET label_ids = '[{}]' WHERE id = 'a1'") }
        #expect(await rows.received { !$0.contains { $0.id == "a1" } && $0.contains { $0.id == "a2" } })
        #expect(await value(from: store.observeDataHealth()) { $0.unreadableTaskCount == 1 } != nil)

        // Another parent's children are read again; the damaged one stays counted.
        try await Self.edit("d1") { $0.title = "Changed" }(store)
        #expect(await rows.received { $0.contains { $0.id == "d1" && $0.title == "Changed" } })
        #expect(await value(from: store.observeDataHealth())?.unreadableTaskCount == 1)

        // Written whole again, as a sync does, it is back.
        try await store.write { try $0.upsertTask(Self.task("a1", parent: "a", position: 2)) }
        #expect(await rows.received { $0.contains { $0.id == "a1" } })
        #expect(await value(from: store.observeDataHealth()) { $0 == .healthy } != nil)
    }

    // MARK: - Data

    enum WriterKind: String, CaseIterable, Sendable, CustomStringConvertible {
        /// One connection: the observation's first value is read on the writer too.
        case queue
        /// A file in WAL mode: the first value comes from a reader.
        case pool

        var description: String { rawValue }
    }

    private struct Rollback: Error {}

    private static func task(
        _ id: TaskID, project: ProjectID? = "P1", parent: TaskID? = nil, position: Double = 1,
        completed: Bool = false
    ) -> TaskItem {
        TaskItem(
            id: id, title: id.rawValue, completedAt: completed ? now : nil, projectID: project, parentID: parent,
            createdAt: now, position: position)
    }

    /// Parents with children of every kind: a tie in position (`a1`, `a3`), a grandchild
    /// (`b1x`), another project's (`c`), no project (`inbox`), a cycle (`loop1`, `loop2`), a
    /// task that names itself, an orphan in another project than its parent, and tasks of a
    /// project without a row (`e`, `e1`).
    private static var tree: FixtureDataset {
        FixtureDataset(projects: [Project(id: "P1", name: "P1"), Project(id: "P2", name: "P2")], tasks: [
            task("a"), task("a1", parent: "a", position: 2), task("a2", parent: "a", position: 1),
            task("a3", parent: "a", position: 2, completed: true),
            task("b", position: 2), task("b1", parent: "b"), task("b1x", parent: "b1"),
            task("c", project: "P2"), task("c1", project: "P2", parent: "c"),
            task("d", project: "P2"), task("d1", project: "P2", parent: "d"),
            task("inbox", project: nil), task("inbox1", project: nil, parent: "inbox"),
            task("loop1", parent: "loop2"), task("loop2", parent: "loop1"),
            task("self", parent: "self"), task("orphan", project: "P2", parent: "a"),
            task("e", project: "P3"), task("e1", project: "P3", parent: "e"),
            task("lonely", position: 9), task("done", completed: true),
        ])
    }

    private static func seededStore() async throws -> (SQLiteLocalStore, DatabaseQueue) {
        let queue = try DatabaseQueue()
        let store = try SQLiteLocalStore(writer: queue, faultInjector: nil)
        try await seed(store, tree)
        return (store, queue)
    }

    private static func store(_ kind: WriterKind) throws -> (SQLiteLocalStore, any DatabaseWriter) {
        let writer: any DatabaseWriter = switch kind {
        case .queue: try DatabaseQueue()
        case .pool: try DatabasePool(path: TemporaryDatabase.makeURL().path)
        }
        return (try SQLiteLocalStore(writer: writer, faultInjector: nil), writer)
    }

    /// Writes the stored task `id` changed by `change`.
    private static func edit(
        _ id: TaskID, _ change: @escaping @Sendable (inout TaskItem) -> Void
    ) -> @Sendable (any LocalStore) async throws -> Void {
        { store in
            try await store.write { tx in
                var task = try #require(try tx.task(id))
                change(&task)
                try tx.upsertTask(task)
            }
        }
    }

    /// A title edit made offline: the task and its op, which is not sent yet.
    private static func offlineTitle(_ id: TaskID, _ title: String) -> @Sendable (any LocalStore) async throws -> Void {
        { store in
            var task = try #require(try await store.task(id))
            task.title = title
            _ = try await store.applyLocalChange(
                LocalChange(
                    commandID: CommandID("edit-\(id.rawValue)-\(title)"), tasks: [task],
                    ops: [LocalOp(entity: .task(id), field: "title", value: json("\"\(title)\""))], now: now))
        }
    }

    /// One change per step, applied to every store alike.
    private static let changes: [(String, @Sendable (any LocalStore) async throws -> Void)] = [
        ("unrelated title", edit("lonely") { $0.title = "Renamed" }),
        ("parent completed", edit("a") { $0.completedAt = now }),
        ("child title", edit("a1") { $0.title = "First" }),
        ("child completed", edit("a2") { $0.completedAt = now }),
        ("child reopened and moved down", edit("a2") { ($0.completedAt, $0.position) = (nil, 3) }),
        ("child to another parent", edit("a1") { $0.parentID = "b" }),
        ("child to another project than its parent", edit("b1") { $0.projectID = "P2" }),
        ("child back to its parent's project", edit("b1") { $0.projectID = "P1" }),
        ("parent to another project", edit("c") { $0.projectID = "P1" }),
        ("parent back", edit("c") { $0.projectID = "P2" }),
        ("child deleted", edit("a3") { $0.deletedAt = now }),
        ("parent deleted", edit("b") { $0.deletedAt = now }),
        ("parent restored", edit("b") { $0.deletedAt = nil }),
        ("child removed for good", { try await $0.write { try $0.removeTask("a2") } }),
        ("parent removed for good", { try await $0.write { try $0.removeTask("c") } }),
        ("child before its parent", { try await $0.write { try $0.upsertTask(task("n1", parent: "n")) } }),
        ("the parent after it", { try await $0.write { try $0.upsertTask(task("n", position: 5)) } }),
        ("a cycle's title", edit("loop1") { $0.title = "Loop" }),
        ("a task that named itself gets a parent", edit("self") { $0.parentID = "a" }),
        ("a parent named by its child", edit("a") { $0.parentID = "self" }),
        ("project deleted", { try await $0.write { try $0.setProjectDeletedAt("P2", now) } }),
        ("project restored", { try await $0.write { try $0.setProjectDeletedAt("P2", nil) } }),
        ("project deleted and removed", {
            try await $0.write { tx in
                try tx.setProjectDeletedAt("P2", now)
                try tx.removeProject("P2")
            }
        }),
        ("a project row that arrives deleted", {
            try await $0.write { tx in
                try tx.upsertProject(Project(id: "P3", name: "P3"))
                try tx.setProjectDeletedAt("P3", now)
            }
        }),
        ("offline title", offlineTitle("d1", "Offline")),
        ("its op failed", { store in
            try await store.markOpsFailed(store.pendingOps(.all, limit: nil).map(\.id), error: .offline)
        }),
        ("its op acknowledged", { store in try await store.acknowledgeOps(store.pendingOps(.all, limit: nil).map(\.id)) }),
        ("a reminder", { store in
            try await store.write { try $0.upsertReminder(Reminder(id: "r1", taskID: "a1", kind: .absolute, fireAt: now)) }
        }),
        ("the reminder's op", { store in
            _ = try await store.applyLocalChange(
                LocalChange(
                    commandID: "reminder", ops: [LocalOp(entity: .reminder("r1"), field: "fire_at", value: json("1"))],
                    now: now))
        }),
        ("the reminder removed", { try await $0.write { try $0.removeReminder("r1") } }),
        ("the reminder back", { store in
            try await store.write { try $0.upsertReminder(Reminder(id: "r1", taskID: "a1", kind: .absolute, fireAt: now)) }
        }),
        ("the reminder's op acknowledged", { store in
            try await store.acknowledgeOps(store.pendingOps(.all, limit: nil).map(\.id))
        }),
        ("a sync: a new child, a changed one and a purged cycle", { store in
            var grandchild = task("b1x", parent: "b1")
            grandchild.title = "Pulled"
            try await store.applyServerChanges(
                ServerChanges(
                    tasks: [grandchild, task("s1", parent: "lonely", position: 2)], purged: [.task("loop2")],
                    cursor: 1))
        }),
        ("a rolled back change", { store in
            try await store.write { tx in
                try tx.upsertTask(task("a1", parent: "a", position: 7))
                throw Rollback()
            }
        }),
        ("many parents at once", { store in
            try await store.write { tx in
                for index in 0..<20 {
                    try tx.upsertTask(task(TaskID("m\(index)"), position: Double(index)))
                    try tx.upsertTask(task(TaskID("m\(index)-1"), parent: TaskID("m\(index)"), position: 1))
                    try tx.upsertTask(task(TaskID("m\(index)-2"), parent: TaskID("m\((index + 1) % 20)"), position: 1))
                }
            }
        }),
    ]

    /// Every subtask row, read in full without the cache.
    private static func fullRead(_ reader: any DatabaseReader) async throws -> [TaskItem] {
        try await reader.read { db in try SQLiteQueries.subtaskRows(db, unreadable: UnreadableTasks()) }
    }

    /// The statement that reads the children of the parents in its one parameter.
    private static func touchedParentsSQL(_ db: Database) throws -> String {
        let statements = Mutex<[String]>([])
        db.trace { event in
            guard case let .statement(statement) = event else { return }
            statements.withLock { $0.append(statement.sql) }
        }
        defer { db.trace(options: []) }
        _ = try SQLiteQueries.subtaskRows(db, parents: ["a"])
        return try #require(statements.withLock { $0 }.first { $0.contains("json_each") })
    }

    /// Whether a statement reads the subtask rows of exactly `parents`.
    private static func reads(parents: [String]) -> (String) -> Bool {
        let list = "'" + String(decoding: try! JSONEncoder().encode(parents.sorted()), as: UTF8.self) + "'"
        return { sql in sql.contains("json_each(\(list))") }
    }

    /// The expanded SQL of every statement `body` runs on `queue` that reads subtask rows.
    private static func subtaskStatements(
        in queue: DatabaseQueue, during body: () async throws -> Void
    ) async throws -> [String] {
        let statements = Mutex<[String]>([])
        try await queue.writeWithoutTransaction { db in
            db.trace { event in
                guard case let .statement(statement) = event else { return }
                let sql = statement.expandedSQL
                if sql.contains("t.parent_id IS NOT NULL AND t.id <> t.parent_id") {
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

extension Received where Element: Equatable {
    /// `true` once the latest value sent is `expected`; `false` after `timeout`.
    fileprivate func latest(is expected: Element, timeout: Duration = .seconds(5)) async -> Bool {
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            if values.last == expected { return true }
            try? await Task.sleep(for: .milliseconds(2))
        }
        return values.last == expected
    }
}
