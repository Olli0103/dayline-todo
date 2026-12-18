import Foundation
import GRDB
import OpenTodoModel
import Synchronization

/// The subtask rows every window's outline shows (`SQLiteQueries.subtaskRows`), kept up to
/// date on the writer connection (audit R6). Before, every commit that touched a task, a
/// project or the outbox read and decoded all of them again: 22 ms per title edit in an
/// account with 35,000 completed tasks and 3,000 subtasks. Now a commit that changes no
/// subtask row reads none, and one that does reads only the children of the parents it
/// touched, from the `tasks_by_parent` index.
///
/// - Temporary triggers on the writer connection name a parent whose rows may have changed:
///   the old and new parent of a task with a parent that is inserted, deleted or changed; a
///   task that has children when it is inserted or deleted, or when its ID, project or
///   deletion changes (the same-project and live-parent rules); the parents of the tasks of
///   a project whose deletion changes; and the parent of a task whose outbox ops change,
///   its own or its reminders' (the sync state). They are not stored in the database file:
///   the schema stays as it is, and with it which versions of the app can open the file.
/// - A parent named in a transaction is read again after the commit, when the rows are next
///   read: its children replace the ones kept for it, merged in list order. A rollback
///   forgets the names; the database is as it was.
/// - Only a read on the writer connection, outside a transaction that named a parent, uses
///   the kept rows. The observation's reads after a commit run there. Any other read (an
///   observation's first value in a `DatabasePool`) may see another commit, so it reads
///   every row; ``prepare(in:)`` keeps the first commit after that from doing so too.
/// - A commit by another connection (`PRAGMA data_version`) has no triggers of these, so
///   after one every row is read again.
/// - Tasks that cannot be decoded are kept by parent, so the observation still reports all
///   of them (``QueryObservation``).
/// - The rows are kept while an observation runs (``retain()``, ``release()``).
/// - Each cache has triggers and a function of its own, so two stores on one connection
///   (tests) do not share rows.
final class SubtaskRowsCache: TransactionObserver, Sendable {
    /// What a read returns, and what is kept between reads.
    private struct Rows {
        /// In list order, `sortedForList()`.
        var tasks: [TaskItem]
        /// The children that cannot be decoded, by parent ID.
        var unreadable: [String: Set<String>]
    }

    private struct State {
        /// `nil` until read in full on the writer, and after the last observation ended.
        var rows: Rows?
        /// `PRAGMA data_version` when `rows` was last read.
        var dataVersion: Int64?
        /// Named by the transaction in progress.
        var named: Set<String> = []
        /// Named by committed transactions, not read again yet.
        var stale: Set<String> = []
        var writer: ObjectIdentifier?
        var observers = 0
        var isPreparing = false
    }

    /// The tables the rows are read from: a change to any of them runs the observation's
    /// read, which reads only what the triggers named.
    private static let tables = ["tasks", "projects", "pending_ops", "reminders"]

    private static let instances = Atomic<Int>(0)

    private let state = Mutex(State())
    /// The SQL function the triggers call.
    private let function: String

    /// Installs the cache on `writer`'s connection.
    init(installingOn writer: any DatabaseWriter) throws {
        function = "opentodo_subtask_parent_changed_\(Self.instances.add(1, ordering: .relaxed).newValue)"
        try writer.writeWithoutTransaction { db in
            state.withLock { $0.writer = ObjectIdentifier(db) }
            db.add(function: DatabaseFunction(function, argumentCount: 1) { [weak self] arguments in
                if let parent = String.fromDatabaseValue(arguments[0]) { self?.mark(parent) }
                return nil
            })
            try db.execute(sql: Self.triggers(calling: function))
            db.add(transactionObserver: self, extent: .observerLifetime)
        }
    }

    /// The subtask rows for an observation's read on `db`; the tasks that cannot be decoded
    /// go to `unreadable`. Reads only the named parents when it can (see the type).
    func rows(_ db: Database, unreadable: UnreadableTasks) throws -> [TaskItem] {
        for table in Self.tables { try db.registerAccess(to: Table(table)) }
        let usable = state.withLock { $0.writer == ObjectIdentifier(db) && $0.named.isEmpty }
        guard usable else { return try SQLiteQueries.subtaskRows(db, unreadable: unreadable) }
        let dataVersion = try Int64.fetchOne(db, sql: "PRAGMA data_version")
        let (known, stale) = state.withLock { state in
            (state.dataVersion == dataVersion ? state.rows : nil, state.stale)
        }
        let rows: Rows
        if let known {
            rows = stale.isEmpty ? known : try Self.replacing(stale, in: known, db)
        } else {
            rows = try Self.all(db)
        }
        state.withLock { state in
            if state.observers > 0 {
                state.rows = rows
                state.dataVersion = dataVersion
            }
            state.stale = []
        }
        for ids in rows.unreadable.values { unreadable.ids.formUnion(ids) }
        return rows.tasks
    }

    /// Reads the rows on the writer once, after an observation's first value came from
    /// another connection, so that the first commit after it reads only what it touched.
    func prepare(in writer: any DatabaseWriter) {
        let isNeeded = state.withLock { state in
            guard state.rows == nil, !state.isPreparing else { return false }
            state.isPreparing = true
            return true
        }
        guard isNeeded else { return }
        writer.asyncWriteWithoutTransaction { [self] db in
            // A failure is the observation's to report; it reads in full then.
            _ = try? rows(db, unreadable: UnreadableTasks())
            state.withLock { $0.isPreparing = false }
        }
    }

    /// An observation of the rows starts.
    func retain() {
        state.withLock { $0.observers += 1 }
    }

    /// An observation of the rows ended. After the last, the rows are not kept.
    func release() {
        state.withLock { state in
            state.observers -= 1
            guard state.observers == 0 else { return }
            state.rows = nil
            state.dataVersion = nil
            state.stale = []
        }
    }

    // MARK: Reads

    private static func all(_ db: Database) throws -> Rows {
        let unreadable = UnreadableTasks()
        let tasks = try SQLiteQueries.subtaskRows(db, unreadable: unreadable)
        return Rows(tasks: tasks, unreadable: try SQLiteQueries.parentIDs(of: unreadable.ids, db))
    }

    /// `rows` with the children of `parents` read again.
    private static func replacing(_ parents: Set<String>, in rows: Rows, _ db: Database) throws -> Rows {
        let unreadable = UnreadableTasks()
        let children = try SQLiteQueries.subtaskRows(db, parents: parents, unreadable: unreadable)
        var unreadableByParent = rows.unreadable
        for parent in parents { unreadableByParent[parent] = nil }
        for (parent, ids) in try SQLiteQueries.parentIDs(of: unreadable.ids, db) {
            unreadableByParent[parent, default: []].formUnion(ids)
        }
        let kept = rows.tasks.filter { task in task.parentID.map { !parents.contains($0.rawValue) } ?? true }
        return Rows(tasks: merged(kept, children), unreadable: unreadableByParent)
    }

    /// Two lists in list order as one, in the order of `sortedForList()`: `(position, id)`
    /// ascending. No task is in both: each is kept or read again with its parent.
    static func merged(_ kept: [TaskItem], _ read: [TaskItem]) -> [TaskItem] {
        guard !kept.isEmpty, !read.isEmpty else { return kept.isEmpty ? read : kept }
        var result: [TaskItem] = []
        result.reserveCapacity(kept.count + read.count)
        var (k, r) = (kept.startIndex, read.startIndex)
        while k < kept.endIndex, r < read.endIndex {
            if (read[r].position, read[r].id) < (kept[k].position, kept[k].id) {
                result.append(read[r])
                r += 1
            } else {
                result.append(kept[k])
                k += 1
            }
        }
        result += kept[k...]
        result += read[r...]
        return result
    }

    /// Called by the triggers.
    private func mark(_ parent: String) {
        state.withLock { _ = $0.named.insert(parent) }
    }

    // MARK: TransactionObserver

    func observes(eventsOfKind eventKind: DatabaseEventKind) -> Bool { false }

    func databaseDidChange(with event: DatabaseEvent) {}

    func databaseDidCommit(_ db: Database) {
        state.withLock { state in
            // Without kept rows the next read reads every row anyway.
            if state.rows != nil { state.stale.formUnion(state.named) }
            state.named = []
        }
    }

    func databaseDidRollback(_ db: Database) {
        state.withLock { $0.named = [] }
    }

    // MARK: Triggers

    /// The task whose sync state an outbox op (`OLD` or `NEW`) is part of: its own, or its
    /// reminder's task (`SQLiteQueries.taskStatuses`).
    private static func task(ofOp op: String) -> String {
        """
        CASE \(op).entity WHEN 'task' THEN \(op).entity_id
            WHEN 'reminder' THEN (SELECT r.task_id FROM main.reminders r WHERE r.id = \(op).entity_id) END
        """
    }

    /// Whether a reminder ID (`OLD.id`, `NEW.id`) has outbox ops.
    private static func hasOps(_ reminders: String) -> String {
        "EXISTS (SELECT 1 FROM main.pending_ops p WHERE p.entity = 'reminder' AND p.entity_id IN (\(reminders)))"
    }

    /// Whether a task ID has children.
    private static func hasChildren(_ tasks: String) -> String {
        "EXISTS (SELECT 1 FROM main.tasks c WHERE c.parent_id IN (\(tasks)))"
    }

    /// A deletion that comes or goes, for `OLD` and `NEW` rows.
    private static let deletionChanges = "(OLD.deleted_at IS NULL) IS NOT (NEW.deleted_at IS NULL)"

    /// `REPLACE` is not used on these tables: its deletions fire no trigger. Names that are
    /// `NULL` are ignored by the function; a parent named needlessly is read again for
    /// nothing, never wrongly.
    private static func triggers(calling f: String) -> String {
        let parentOf = "SELECT \(f)(t.parent_id) FROM main.tasks t WHERE t.parent_id IS NOT NULL AND"
        return """
            CREATE TEMP TRIGGER \(f)_child_insert AFTER INSERT ON main.tasks WHEN NEW.parent_id IS NOT NULL
            BEGIN SELECT \(f)(NEW.parent_id); END;
            CREATE TEMP TRIGGER \(f)_child_delete AFTER DELETE ON main.tasks WHEN OLD.parent_id IS NOT NULL
            BEGIN SELECT \(f)(OLD.parent_id); END;
            CREATE TEMP TRIGGER \(f)_child_update AFTER UPDATE ON main.tasks
            WHEN OLD.parent_id IS NOT NULL OR NEW.parent_id IS NOT NULL
            BEGIN SELECT \(f)(OLD.parent_id), \(f)(NEW.parent_id); END;

            CREATE TEMP TRIGGER \(f)_parent_insert AFTER INSERT ON main.tasks WHEN \(hasChildren("NEW.id"))
            BEGIN SELECT \(f)(NEW.id); END;
            CREATE TEMP TRIGGER \(f)_parent_delete AFTER DELETE ON main.tasks WHEN \(hasChildren("OLD.id"))
            BEGIN SELECT \(f)(OLD.id); END;
            CREATE TEMP TRIGGER \(f)_parent_update AFTER UPDATE OF id, project_id, deleted_at ON main.tasks
            WHEN (OLD.id IS NOT NEW.id OR OLD.project_id IS NOT NEW.project_id OR \(deletionChanges))
                AND \(hasChildren("OLD.id, NEW.id"))
            BEGIN SELECT \(f)(OLD.id), \(f)(NEW.id); END;

            CREATE TEMP TRIGGER \(f)_project_insert AFTER INSERT ON main.projects WHEN NEW.deleted_at IS NOT NULL
            BEGIN \(parentOf) t.project_id = NEW.id; END;
            CREATE TEMP TRIGGER \(f)_project_delete AFTER DELETE ON main.projects WHEN OLD.deleted_at IS NOT NULL
            BEGIN \(parentOf) t.project_id = OLD.id; END;
            CREATE TEMP TRIGGER \(f)_project_update AFTER UPDATE OF id, deleted_at ON main.projects
            WHEN OLD.id IS NOT NEW.id OR \(deletionChanges)
            BEGIN \(parentOf) t.project_id IN (OLD.id, NEW.id); END;

            CREATE TEMP TRIGGER \(f)_op_insert AFTER INSERT ON main.pending_ops
            WHEN NEW.entity IN ('task', 'reminder')
            BEGIN \(parentOf) t.id = \(task(ofOp: "NEW")); END;
            CREATE TEMP TRIGGER \(f)_op_delete AFTER DELETE ON main.pending_ops
            WHEN OLD.entity IN ('task', 'reminder')
            BEGIN \(parentOf) t.id = \(task(ofOp: "OLD")); END;
            CREATE TEMP TRIGGER \(f)_op_update AFTER UPDATE OF entity, entity_id, status, status_detail
            ON main.pending_ops
            WHEN OLD.entity IN ('task', 'reminder') OR NEW.entity IN ('task', 'reminder')
            BEGIN \(parentOf) t.id IN (\(task(ofOp: "OLD")), \(task(ofOp: "NEW"))); END;

            CREATE TEMP TRIGGER \(f)_reminder_insert AFTER INSERT ON main.reminders WHEN \(hasOps("NEW.id"))
            BEGIN \(parentOf) t.id = NEW.task_id; END;
            CREATE TEMP TRIGGER \(f)_reminder_delete AFTER DELETE ON main.reminders WHEN \(hasOps("OLD.id"))
            BEGIN \(parentOf) t.id = OLD.task_id; END;
            CREATE TEMP TRIGGER \(f)_reminder_update AFTER UPDATE OF id, task_id ON main.reminders
            WHEN (OLD.id IS NOT NEW.id OR OLD.task_id IS NOT NEW.task_id) AND \(hasOps("OLD.id, NEW.id"))
            BEGIN \(parentOf) t.id IN (OLD.task_id, NEW.task_id); END;
            """
    }
}
