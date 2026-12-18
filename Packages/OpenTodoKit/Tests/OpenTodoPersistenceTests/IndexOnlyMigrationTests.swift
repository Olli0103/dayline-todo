import Foundation
import GRDB
import OpenTodoModel
import Synchronization
import Testing
@testable import OpenTodoPersistence

/// A migration that only adds indexes does not lock out the versions before it (audit
/// A-6): its identifier ends in `-index`, and a version that does not know it still opens
/// the database. Any other unknown migration is still refused (issue #28).
@Suite("SQLiteLocalStore: index-only migrations of a newer version")
struct IndexOnlyMigrationTests {
    private typealias Unavailable = DatabaseUnavailableStoreTests

    @Test("A database with a newer index-only migration opens, is written, and keeps the index")
    func newerIndexOnly() async throws {
        let url = try await Unavailable.makeDatabase { db in
            try db.execute(sql: "INSERT INTO grdb_migrations (identifier) VALUES ('v9999-index')")
            try db.execute(sql: "CREATE INDEX synthetic_future_index ON tasks (title) WHERE deleted_at IS NULL")
        }
        let before = try await Unavailable.contents(at: url)

        let store = try SQLiteLocalStore(fileURL: url)
        let task = TaskItem(id: "task-future", title: "Synthetic task", createdAt: Date(timeIntervalSince1970: 0))
        try await store.write { try $0.upsertTask(task) }
        #expect(try await store.task("task-future")?.title == "Synthetic task")
        #expect(try await store.appliedMigrations() == SQLiteLocalStore.knownMigrations)

        let after = try await Unavailable.contents(at: url)
        #expect(after.migrations == before.migrations, "No migration runs, and the newer one stays")
        #expect(after.ops == before.ops && after.cursor == before.cursor && after.device == before.device)
        let queue = try DatabaseQueue(path: url.path)
        let indexed = try await queue.read { db in
            try String.fetchOne(db, sql: "SELECT name FROM sqlite_master WHERE name = 'synthetic_future_index'")
        }
        try queue.close()
        #expect(indexed == "synthetic_future_index")
    }

    @Test("Another unknown migration beside an index-only one is still refused")
    func newerIndexOnlyAndMore() async throws {
        let url = try await Unavailable.makeDatabase { db in
            try db.execute(sql: "INSERT INTO grdb_migrations (identifier) VALUES ('v9998-index'), ('v9999')")
        }
        #expect(Unavailable.unavailable(at: url) == DatabaseUnavailable(.newerSchema))
    }

    @Test("Only a name that ends in -index marks a migration index-only")
    func marker() {
        #expect(SQLiteSchema.isIndexOnly("v20-index"))
        #expect(!SQLiteSchema.isIndexOnly("v19"))
        #expect(!SQLiteSchema.isIndexOnly("v20-indexes"))
    }

    // MARK: - What an index-only migration may do

    @Test("Every migration named index-only adds plain indexes and nothing else")
    func registeredIndexOnlyMigrations() throws {
        let migrator = SQLiteSchema.migrator(deviceID: { "synthetic-device" })
        for identifier in migrator.migrations where SQLiteSchema.isIndexOnly(identifier) {
            #expect(try Self.problems(of: identifier, in: migrator) == [], "\(identifier)")
        }
    }

    @Test("The check accepts a plain index and refuses what an older version could not write", arguments: [
        ("CREATE INDEX synthetic_by_title ON tasks (title COLLATE NOCASE, id) WHERE deleted_at IS NULL", []),
        ("CREATE UNIQUE INDEX synthetic_unique ON tasks (title)", ["synthetic_unique is unique"]),
        ("CREATE INDEX synthetic_expression ON tasks (lower(title))", ["synthetic_expression indexes an expression"]),
        ("ALTER TABLE tasks ADD COLUMN synthetic TEXT", ["changes tasks", "runs ALTER TABLE tasks ADD COLUMN synthetic TEXT"]),
        ("UPDATE tasks SET title = title", ["runs UPDATE tasks SET title = title"]),
    ])
    func check(sql: String, expected: [String]) throws {
        var migrator = SQLiteSchema.migrator(deviceID: { "synthetic-device" })
        migrator.registerMigration("v9999-index") { db in try db.execute(sql: sql) }
        #expect(try Self.problems(of: "v9999-index", in: migrator) == expected)
    }

    /// What migration `identifier` of `migrator` does that an index-only migration must not:
    /// a statement other than `CREATE INDEX`, a schema entry it changes or adds that is no
    /// index, or an index that an older version's writes could break (unique, on an
    /// expression, or with a collation SQLite does not have built in).
    private static func problems(of identifier: String, in migrator: DatabaseMigrator) throws -> [String] {
        let all = migrator.migrations
        let position = try #require(all.firstIndex(of: identifier))
        let queue = try DatabaseQueue()
        if position > 0 { try migrator.migrate(queue, upTo: all[position - 1]) }
        let before = try queue.read(schema)

        let statements = Mutex<[String]>([])
        queue.inDatabase { db in
            db.trace { event in
                if case let .statement(statement) = event { statements.withLock { $0.append(statement.sql) } }
            }
        }
        try migrator.migrate(queue, upTo: identifier)
        queue.inDatabase { db in db.trace(options: []) }
        let after = try queue.read(schema)

        var problems: [String] = []
        for (name, sql) in before where after[name] != sql { problems.append("changes \(name)") }
        // GRDB's own bookkeeping, reads, and the notes of triggers that ran.
        let ownStatements = statements.withLock { $0 }.filter { sql in
            !sql.contains("grdb_migrations") && !["BEGIN", "COMMIT", "SAVEPOINT", "RELEASE", "PRAGMA", "SELECT", "--"]
                .contains { sql.uppercased().hasPrefix($0) }
        }
        for sql in ownStatements where !Self.createsIndex(sql) { problems.append("runs \(sql)") }
        try queue.read { db in
            for (name, sql) in after where before[name] == nil {
                guard Self.createsIndex(sql) else {
                    problems.append("adds \(name)")
                    continue
                }
                let table = try String.fetchOne(db, sql: "SELECT tbl_name FROM sqlite_master WHERE name = ?", arguments: [name])
                let unique = try Bool.fetchOne(
                    db, sql: "SELECT \"unique\" FROM pragma_index_list(?) WHERE name = ?", arguments: [table, name])
                if unique == true { problems.append("\(name) is unique") }
                let keys = try Row.fetchAll(db, sql: "SELECT cid, coll FROM pragma_index_xinfo(?) WHERE key = 1", arguments: [name])
                if keys.contains(where: { ($0["cid"] as Int) == -2 }) { problems.append("\(name) indexes an expression") }
                let builtIn: Set<String> = ["BINARY", "NOCASE", "RTRIM"]
                if keys.contains(where: { !builtIn.contains(($0["coll"] as String? ?? "BINARY").uppercased()) }) {
                    problems.append("\(name) has a collation of its own")
                }
            }
        }
        return problems.sorted()
    }

    private static func createsIndex(_ sql: String) -> Bool {
        ["CREATE INDEX", "CREATE UNIQUE INDEX"].contains { sql.uppercased().hasPrefix($0) }
    }

    /// Every entry of `sqlite_master` with SQL, by name.
    private static func schema(_ db: Database) throws -> [String: String] {
        try Dictionary(
            uniqueKeysWithValues: Row.fetchAll(db, sql: "SELECT name, sql FROM sqlite_master WHERE sql IS NOT NULL")
                .map { ($0["name"] as String, $0["sql"] as String) })
    }
}
