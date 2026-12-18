import Foundation
import GRDB
import OpenTodoModel
import Synchronization

/// How many completed tasks each project holds (`nil`: no project), the rows of
/// `SQLiteQueries.completedRow` whatever the project's state, kept up to date on the
/// writer connection (audit A-3). The Completed › All and project totals and the
/// sidebar's completed counts are read after every commit; before, each of those reads
/// counted the whole history. Now a commit that leaves the history alone counts nothing,
/// and one that changes it counts only the projects it touched, each from the `v19` index.
///
/// - Temporary triggers on the writer connection name the project of every row that
///   enters or leaves the completed rows, or moves to another project while in them.
///   They are not stored in the database file: the schema stays as it is, and with it
///   which versions of the app can open the file.
/// - A project named in a transaction is counted again after the commit, when the counts
///   are next read. A rollback forgets the names; the database is as it was.
/// - Only a read on the writer connection, outside a transaction that named a project,
///   uses the counts. The observations' queries after a commit run there. Any other read
///   (a snapshot, an observation's first value in a `DatabasePool`) may see another commit
///   than the counts, so it counts itself.
/// - A commit by another connection (`PRAGMA data_version`) has no triggers of these, so
///   after one everything is counted again.
/// - Each counter has triggers and a function of its own, so two stores on one connection
///   (tests) do not share counts.
final class CompletedTaskCounter: TransactionObserver, Sendable {
    typealias Counts = [ProjectID?: Int]

    private struct State {
        /// `nil` until counted in full.
        var counts: Counts?
        /// `PRAGMA data_version` when `counts` was last read.
        var dataVersion: Int64?
        /// Named by the transaction in progress.
        var named: Set<ProjectID?> = []
        /// Named by committed transactions, not counted again yet.
        var stale: Set<ProjectID?> = []
        var writer: ObjectIdentifier?
    }

    private static let instances = Atomic<Int>(0)

    private let state = Mutex(State())
    /// The SQL function the triggers call.
    private let function: String

    /// Installs the counter on `writer`'s connection.
    init(installingOn writer: any DatabaseWriter) throws {
        function = "opentodo_completed_changed_\(Self.instances.add(1, ordering: .relaxed).newValue)"
        try writer.writeWithoutTransaction { db in
            state.withLock { $0.writer = ObjectIdentifier(db) }
            db.add(function: DatabaseFunction(function, argumentCount: 1) { [weak self] arguments in
                self?.mark(String.fromDatabaseValue(arguments[0]).map { ProjectID($0) })
                return nil
            })
            try db.execute(sql: Self.triggers(calling: function))
            db.add(transactionObserver: self, extent: .observerLifetime)
        }
    }

    /// The counts for a read on `db`, or `nil` when the read has to count itself.
    func counts(_ db: Database) throws -> Counts? {
        let usable = state.withLock { $0.writer == ObjectIdentifier(db) && $0.named.isEmpty }
        guard usable else { return nil }
        let dataVersion = try Int64.fetchOne(db, sql: "PRAGMA data_version")
        let (known, stale) = state.withLock { state in
            (state.dataVersion == dataVersion ? state.counts : nil, state.stale)
        }
        var counts: Counts
        if let known {
            counts = known
            for project in stale {
                let count = try SQLiteQueries.completedCount(db, project: project)
                counts[project] = count > 0 ? count : nil
            }
        } else {
            counts = try SQLiteQueries.completedCountsByProject(db)
        }
        state.withLock { state in
            state.counts = counts
            state.dataVersion = dataVersion
            state.stale = []
        }
        return counts
    }

    /// Called by the triggers.
    private func mark(_ project: ProjectID?) {
        state.withLock { _ = $0.named.insert(project) }
    }

    // MARK: TransactionObserver

    func observes(eventsOfKind eventKind: DatabaseEventKind) -> Bool { false }

    func databaseDidChange(with event: DatabaseEvent) {}

    func databaseDidCommit(_ db: Database) {
        state.withLock { state in
            state.stale.formUnion(state.named)
            state.named = []
        }
    }

    func databaseDidRollback(_ db: Database) {
        state.withLock { $0.named = [] }
    }

    // MARK: Triggers

    /// `completedRow` of `SQLiteQueries`, for the `OLD` or `NEW` row.
    private static func isCompleted(_ row: String) -> String {
        "(\(row).completed_at IS NOT NULL AND \(row).deleted_at IS NULL AND \(row).skipped = 0)"
    }

    /// An update names both projects when the row enters or leaves the completed rows, or
    /// moves while in them. `REPLACE` is not used on `tasks`: its deletions fire no trigger.
    private static func triggers(calling function: String) -> String {
        let old = isCompleted("OLD")
        let new = isCompleted("NEW")
        return """
            CREATE TEMP TRIGGER \(function)_insert AFTER INSERT ON main.tasks WHEN \(new)
            BEGIN SELECT \(function)(NEW.project_id); END;
            CREATE TEMP TRIGGER \(function)_delete AFTER DELETE ON main.tasks WHEN \(old)
            BEGIN SELECT \(function)(OLD.project_id); END;
            CREATE TEMP TRIGGER \(function)_update
            AFTER UPDATE OF completed_at, deleted_at, skipped, project_id ON main.tasks
            WHEN \(old) IS NOT \(new) OR (\(new) AND OLD.project_id IS NOT NEW.project_id)
            BEGIN SELECT \(function)(OLD.project_id), \(function)(NEW.project_id); END;
            """
    }
}
