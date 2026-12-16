import Foundation
import GRDB
import OpenTodoModel
import Testing
@testable import OpenTodoPersistence

/// Issue #28: a database that cannot be used is reported as one of three problems, never as
/// an empty store, and is left as it is. Every failure is simulated on a file in a temporary
/// folder, with invented tasks and IDs.
@Suite("SQLiteLocalStore: an unavailable database is reported and kept (issue #28)")
struct DatabaseUnavailableStoreTests {
    /// One queued op of the synthetic account.
    struct QueuedOp: Sendable {
        var id: String
        var command: String?
        var entityID: String
        var field: String
        var value: String
        var status = "pending"
        var detail: String?
    }

    /// What the database file holds, read without the store.
    struct Contents: Equatable, Sendable {
        var migrations: Set<String>
        var ops: [String]
        var cursor: Int64
        var device: String
    }

    static let device = "opentodo-apple:synthetic-device"
    static let cursor: Int64 = 41

    /// Two ops of one command, one op without a command and one refused op: three changes.
    static let queued = [
        QueuedOp(
            id: "0a000000-0000-4000-8000-000000000001", command: "command-rename", entityID: "task-seeds",
            field: "title", value: #""Order tomato seeds""#),
        QueuedOp(
            id: "0a000000-0000-4000-8000-000000000002", command: "command-rename", entityID: "task-seeds",
            field: "notes", value: #""Ask at the market""#),
        QueuedOp(
            id: "0a000000-0000-4000-8000-000000000003", command: nil, entityID: "task-hose", field: "title",
            value: #""Fix the hose""#),
        QueuedOp(
            id: "0a000000-0000-4000-8000-000000000004", command: "command-move", entityID: "task-fence",
            field: "project_id", value: #""project-shed""#, status: "rejected", detail: "forbidden"),
    ]

    /// Writes the synthetic outbox and cursor into the `v1` tables, which no later migration
    /// changed.
    static func seedOutbox(_ db: Database) throws {
        for (index, op) in queued.enumerated() {
            try db.execute(
                sql: """
                    INSERT INTO pending_ops (id, command_id, entity, entity_id, field, value, ts, device,
                        status, status_detail, attempts, created_at)
                    VALUES (?, ?, 'task', ?, ?, ?, ?, ?, ?, ?, 0, ?)
                    """,
                arguments: [
                    op.id, op.command, op.entityID, op.field, Data(op.value.utf8),
                    1_765_000_000_000 + Int64(index), device, op.status, op.detail, 1_765_000_000_000,
                ])
        }
        try db.execute(
            sql: "UPDATE sync_state SET cursor = ?, generation = 'generation-1' WHERE singleton = 1",
            arguments: [cursor])
    }

    /// A database file migrated up to `version` (every migration when `nil`) that holds the
    /// synthetic outbox, after `change`.
    static func makeDatabase(
        upTo version: String? = nil, change: @escaping @Sendable (Database) throws -> Void = { _ in }
    ) async throws -> URL {
        let url = try TemporaryDatabase.makeURL()
        let queue = try DatabaseQueue(path: url.path)
        let migrator = SQLiteSchema.migrator(deviceID: { device })
        if let version {
            try migrator.migrate(queue, upTo: version)
        } else {
            try migrator.migrate(queue)
        }
        try await queue.write { db in
            try seedOutbox(db)
            try change(db)
        }
        try queue.close()
        return url
    }

    static func contents(at url: URL) async throws -> Contents {
        let queue = try DatabaseQueue(path: url.path)
        let found = try await queue.read { db in
            let migrations = try String.fetchSet(db, sql: "SELECT identifier FROM grdb_migrations")
            let ops = try String.fetchAll(
                db,
                sql: """
                    SELECT id || '|' || coalesce(command_id, '-') || '|' || entity_id || '|' || field || '|'
                        || CAST(value AS TEXT) || '|' || status || '|' || coalesce(status_detail, '-') || '|'
                        || attempts || '|' || sequence
                    FROM pending_ops ORDER BY sequence
                    """)
            let storedCursor = try Int64.fetchOne(db, sql: "SELECT cursor FROM sync_state WHERE singleton = 1")
            let storedDevice = try String.fetchOne(db, sql: "SELECT device_id FROM sync_state WHERE singleton = 1")
            return Contents(
                migrations: migrations, ops: ops, cursor: storedCursor ?? -1, device: storedDevice ?? "")
        }
        try queue.close()
        return found
    }

    /// Why the store at `url` does not open; `nil` when it opens, or fails with another error.
    static func unavailable(at url: URL) -> DatabaseUnavailable? {
        do {
            _ = try SQLiteLocalStore(fileURL: url)
            return nil
        } catch {
            return error as? DatabaseUnavailable
        }
    }

    @Test("A new database opens empty: an empty account is not a failure")
    func emptyDatabaseOpens() async throws {
        let store = try SQLiteLocalStore(fileURL: TemporaryDatabase.makeURL())
        #expect(try await store.pendingOps(.all, limit: nil).isEmpty)
        #expect(try await store.syncCheckpoint().cursor == 0)
    }

    @Test("A file that is not a database is an open failure, without a count, and keeps every byte")
    func openFailure() throws {
        let url = try TemporaryDatabase.makeURL()
        let bytes = Data(repeating: 0x2A, count: 8_192)
        try bytes.write(to: url)

        #expect(Self.unavailable(at: url) == DatabaseUnavailable(.openFailed))
        #expect(Self.unavailable(at: url) == DatabaseUnavailable(.openFailed), "A second try changes nothing")
        #expect(try Data(contentsOf: url) == bytes)
    }

    @Test("A failed migration is rolled back, counts the unsent changes, and succeeds on a later try")
    func migrationFailure() async throws {
        // Synthetic cause: an index with the name the next migration (`v13`) uses is already there.
        let url = try await Self.makeDatabase(upTo: "v12") { db in
            try db.execute(sql: "CREATE INDEX reminders_scheduling ON projects (id)")
        }
        let before = try await Self.contents(at: url)
        #expect(before.migrations == Set(SQLiteLocalStore.knownMigrations.prefix(12)))
        #expect(before.ops.count == Self.queued.count)

        #expect(Self.unavailable(at: url) == DatabaseUnavailable(.migrationFailed, unsentChangeCount: 3))
        #expect(try await Self.contents(at: url) == before, "Nothing of the failed migration stays")
        #expect(Self.unavailable(at: url) == DatabaseUnavailable(.migrationFailed, unsentChangeCount: 3))
        #expect(try await Self.contents(at: url) == before)

        // The cause is gone: the same file opens, migrated, with the same outbox and cursor.
        let repair = try DatabaseQueue(path: url.path)
        try await repair.write { db in try db.execute(sql: "DROP INDEX reminders_scheduling") }
        try repair.close()

        let store = try SQLiteLocalStore(fileURL: url)
        #expect(try await store.appliedMigrations() == SQLiteLocalStore.knownMigrations)
        let ops = try await store.pendingOps(.all, limit: nil)
        #expect(ops.map(\.id.rawValue) == Self.queued.map(\.id))
        #expect(ops.map { $0.commandID?.rawValue } == Self.queued.map(\.command))
        #expect(ops.map(\.sequence) == [1, 2, 3, 4])
        // The count of the failed try is the count the open repository shows.
        var changes: Set<String> = []
        for op in ops {
            if let command = op.commandID {
                changes.insert("c:" + command.rawValue)
            } else {
                changes.insert("o:" + op.id.rawValue)
            }
        }
        #expect(changes.count == 3)
        let checkpoint = try await store.syncCheckpoint()
        #expect(checkpoint.cursor == Self.cursor)
        #expect(checkpoint.deviceID == Self.device)
        #expect(checkpoint.generation == "generation-1")
    }

    @Test("A database of a newer version is refused before any migration, without a count, and kept")
    func newerSchema() async throws {
        let url = try await Self.makeDatabase { db in
            try db.execute(sql: "INSERT INTO grdb_migrations (identifier) VALUES ('v9999')")
            try db.execute(sql: "CREATE TABLE synthetic_future_table (id TEXT PRIMARY KEY NOT NULL)")
            try db.execute(sql: "INSERT INTO synthetic_future_table (id) VALUES ('kept')")
        }
        let before = try await Self.contents(at: url)
        #expect(before.migrations == Set(SQLiteLocalStore.knownMigrations + ["v9999"]))

        #expect(Self.unavailable(at: url) == DatabaseUnavailable(.newerSchema))
        #expect(Self.unavailable(at: url) == DatabaseUnavailable(.newerSchema), "A second try changes nothing")

        #expect(try await Self.contents(at: url) == before)
        let queue = try DatabaseQueue(path: url.path)
        let kept = try await queue.read { db in
            try String.fetchAll(db, sql: "SELECT id FROM synthetic_future_table")
        }
        try queue.close()
        #expect(kept == ["kept"])
    }
}
