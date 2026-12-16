import Foundation
import OpenTodoAPI
import OpenTodoModel
import OpenTodoPersistence
import OpenTodoSync

/// Reads a workspace's activity from the server: ``OpenTodoClient``.
protocol ActivityTransport: Sendable {
    /// - Throws: `AppError`, `OpenTodoRefusal`, `CancellationError`.
    func workspaceActivity(
        _ workspace: WorkspaceID, query: ActivityQuery, cursor: String?, limit: Int
    ) async throws -> ActivityPage
}

extension OpenTodoClient: ActivityTransport {}

extension LiveRepository: ActivityReporting {
    /// ``OpenTodoClient/workspaceActivity(_:query:cursor:limit:)`` with the account's own
    /// client, the one that answers for its identity. Without a workspace the account's
    /// default one is read: an account always has one, also when it has no other.
    public func activity(
        _ query: ActivityQuery, in workspace: WorkspaceID?, after cursor: ActivityCursor?
    ) async throws -> ActivityPage {
        guard let transport = identityTransport as? any ActivityTransport else { throw ActivityReportError.noServer }
        var id = cursor?.workspaceID ?? workspace
        if id == nil {
            id = try await store.write { tx in try WorkspaceDirectory.read(tx).first(where: \.isDefault)?.id }
        }
        guard let id else { throw ActivityReportError.unavailable }
        do {
            return try await transport.workspaceActivity(
                id, query: query, cursor: cursor?.value, limit: OpenTodoClient.activityPageLimit)
        } catch let refusal as OpenTodoRefusal {
            throw refusal.isScopeProblem
                ? ActivityReportError.connection(.insufficientScope) : ActivityReportError.unavailable
        } catch let error as AppError {
            throw ActivityReportError.connection(error)
        }
    }

    /// From the synced field registers and the outbox, in one read.
    ///
    /// A register holds the last write of a field: its time and the device that wrote it,
    /// not the account. The author is therefore taken from, in this order:
    /// 1. the device: this installation's (or an unsent change) is the signed-in account's,
    ///    a public link, a task page or a rule is its own kind of actor;
    /// 2. what was stored with the change: the pulled author of a task, `completed_by`
    ///    written with that completion, a comment's author;
    /// 3. nobody (``ActivityActor/unknown``).
    public func deviceActivity(_ query: ActivityQuery, in workspace: WorkspaceID?) async throws -> [ActivityEvent] {
        await identity.resolve(store: store, server: nil)
        let me = identity.current
        return try await store.write { tx in
            try DeviceActivityReader(tx: tx, me: me, workspace: workspace).events(query)
        }
    }
}

/// Reads ``LiveRepository/deviceActivity(_:in:)`` inside one store transaction. Writes
/// nothing.
private struct DeviceActivityReader {
    /// The last write of a timestamp field.
    private struct Stamp {
        var id: String
        var date: Date
        var ts: Int64
        var device: String
    }

    private let tx: any LocalStoreTransaction
    private let me: UserID?
    private let ownDevice: String
    /// The changes not yet accepted, without those the server refused for good.
    private let unsent: [PendingOp]
    private let projects: [ProjectID: Project]
    private let partition: WorkspacePartition
    /// `nil` while the account has fewer than two workspaces: everything is in one.
    private let scope: WorkspaceID?

    init(tx: any LocalStoreTransaction, me: UserID?, workspace: WorkspaceID?) throws {
        self.tx = tx
        self.me = me
        ownDevice = try tx.syncCheckpoint().deviceID
        unsent = try tx.pendingOps(.all, limit: nil).filter { !$0.status.isRejected }
        let rows = try tx.projectsWithDeletionDates().map(\.project)
        projects = Dictionary(rows.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let directory = try WorkspaceDirectory.read(tx)
        partition = WorkspacePartition(workspaces: directory, projects: rows)
        scope = directory.count > 1 ? workspace ?? partition.defaultID : nil
    }

    func events(_ query: ActivityQuery) throws -> [ActivityEvent] {
        let events = try taskEvents(query) + projectEvents(query) + commentEvents(query)
        return events.filter(query.matches).sorted(by: ActivityEvent.newestFirst)
    }

    private func taskEvents(_ query: ActivityQuery) throws -> [ActivityEvent] {
        var events: [ActivityEvent] = []
        for stamp in try stamps(.task, "created_at", query) {
            guard let task = try task(stamp.id), DeviceActivity.reportsCreation(of: task) else { continue }
            let actor = try deviceActor(stamp) ?? ActivityActor(accountID: tx.taskAuthor(task.id), device: nil)
            try events.append(DeviceActivity.task(.created, task, at: stamp.date, by: actor, in: project(of: task)))
        }
        for stamp in try stamps(.task, "completed_at", query) {
            guard let task = try task(stamp.id), DeviceActivity.reportsCompletion(of: task) else { continue }
            let actor = try deviceActor(stamp) ?? completer(stamp)
            try events.append(DeviceActivity.task(.completed, task, at: stamp.date, by: actor, in: project(of: task)))
        }
        for stamp in try stamps(.task, "deleted_at", query) {
            guard let task = try task(stamp.id), DeviceActivity.reportsDeletion(of: task) else { continue }
            try events.append(
                DeviceActivity.task(
                    .deleted, task, at: stamp.date, by: deviceActor(stamp) ?? .unknown, in: project(of: task)))
        }
        return events
    }

    private func projectEvents(_ query: ActivityQuery) throws -> [ActivityEvent] {
        let fields: [(String, ActivityKind)] = [("created_at", .created), ("deleted_at", .deleted)]
        return try fields.flatMap { field, kind in
            try stamps(.project, field, query).compactMap { stamp -> ActivityEvent? in
                guard let project = projects[ProjectID(stamp.id)] else { return nil }
                if let scope, partition.workspace(ofProject: project.id) != scope { return nil }
                return DeviceActivity.project(kind, project, at: stamp.date, by: deviceActor(stamp) ?? .unknown)
            }
        }
    }

    private func commentEvents(_ query: ActivityQuery) throws -> [ActivityEvent] {
        var events: [ActivityEvent] = []
        for stamp in try stamps(.comment, "created_at", query) {
            guard let comment = try tx.comment(CommentID(stamp.id)), let task = try task(comment.taskID.rawValue)
            else { continue }
            try events.append(
                DeviceActivity.comment(
                    .commented, comment, at: stamp.date, by: DeviceActivity.author(of: comment), on: task,
                    in: project(of: task)))
        }
        for stamp in try stamps(.comment, "deleted_at", query) {
            guard let comment = try tx.comment(CommentID(stamp.id)), let task = try task(comment.taskID.rawValue)
            else { continue }
            try events.append(
                DeviceActivity.comment(
                    .commentDeleted, comment, at: stamp.date, by: deviceActor(stamp) ?? .unknown, on: task,
                    in: project(of: task)))
        }
        return events
    }

    /// The times `field` holds inside the query's range, one per entity: the unsent value
    /// where there is one, since that is what the device shows. A cleared value is none.
    private func stamps(_ kind: EntityKind, _ field: String, _ query: ActivityQuery) throws -> [Stamp] {
        var latest: [String: (value: Data, ts: Int64, device: String)] = [:]
        for register in try tx.fieldRegisters(kind: kind, field: field) {
            latest[register.entity.id] = (register.value, register.ts, register.device)
        }
        for op in unsent where op.entity.kind == kind && op.field == field {
            latest[op.entity.id] = (op.value, op.ts, op.device)
        }
        return latest.compactMap { id, write in
            guard let milliseconds = try? JSONDecoder().decode(Double?.self, from: write.value) else { return nil }
            let date = JSONCoding.date(milliseconds: milliseconds)
            return query.includes(date) ? Stamp(id: id, date: date, ts: write.ts, device: write.device) : nil
        }
    }

    /// What the writing device alone says; `nil` for another person's device. A change of
    /// this device while the account's ID is not known yet stays unattributed.
    private func deviceActor(_ stamp: Stamp) -> ActivityActor? {
        if stamp.device == ownDevice { return me.map(ActivityActor.account) ?? .unknown }
        return ActivityActor(device: stamp.device)
    }

    /// `completed_by` when it was written with this completion or after it: an older value
    /// belongs to an earlier one.
    private func completer(_ stamp: Stamp) throws -> ActivityActor {
        guard let register = try tx.fieldRegister(.task(TaskID(stamp.id)), field: "completed_by"),
            register.ts >= stamp.ts
        else { return .unknown }
        let account = try? JSONDecoder().decode(String?.self, from: register.value)
        return ActivityActor(accountID: account, device: nil)
    }

    /// The task when it is in the chosen workspace, deleted or not.
    private func task(_ id: String) throws -> TaskItem? {
        guard let task = try tx.task(TaskID(id)) else { return nil }
        guard let scope else { return task }
        return partition.workspace(ofTask: task, parent: { try? tx.task($0) }) == scope ? task : nil
    }

    /// The task's project, else its parent's, as the server places it (upstream
    /// `projectOfTask`); `nil` in the Inbox.
    private func project(of task: TaskItem) throws -> Project? {
        var current = task
        var seen: Set<TaskID> = [task.id]
        while true {
            if let id = current.projectID { return projects[id] }
            guard let parent = current.parentID, seen.insert(parent).inserted, let next = try tx.task(parent)
            else { return nil }
            current = next
        }
    }
}
