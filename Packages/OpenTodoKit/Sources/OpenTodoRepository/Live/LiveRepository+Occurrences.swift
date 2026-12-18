import Foundation
import OpenTodoAPI
import OpenTodoModel
import OpenTodoPersistence
import OpenTodoSync

/// Sends an occurrence action to the server (issue #221), and reads a series' dates for its
/// repair (issue #223): ``OpenTodoClient``.
protocol OccurrenceTransport: Sendable {
    /// - Throws: `AppError`, `OpenTodoRefusal`, `CancellationError`.
    func actOnOccurrence(
        _ kind: OccurrenceAction.Kind, taskID: TaskID, date: CalendarDay, completedAt: Date
    ) async throws -> OccurrenceAnswer
    func actOnWatchOccurrence(_ action: OccurrenceAction) async throws -> OccurrenceAnswer

    /// `GET /api/v1/tasks/{id}/occurrences`.
    /// - Throws: `AppError`, `OpenTodoRefusal`, `CancellationError`.
    func seriesOccurrences(of taskID: TaskID, from: CalendarDay, to: CalendarDay) async throws -> SeriesOccurrences
}

extension OpenTodoClient: OccurrenceTransport {}

/// One occurrence action or its undo, for ``LiveRepository/undo(_:)``.
struct OccurrenceStep: Sendable {
    enum Kind: Sendable {
        /// Sent and answered. Undo writes ``OccurrenceUndo``. While it is being sent, the
        /// action is in ``LiveRepository/runningCommands`` and not here.
        case action(OccurrenceAction, OccurrenceUndo)
        /// The undo of `action`. Undoing it sends the action again (redo).
        case undo(OccurrenceAction)
    }

    var kind: Kind
    var isUndone = false
}

/// What an occurrence action changed, read from the registers before it was sent, so
/// that its undo can write every value back (docs/server-contract.md, "Repeating tasks",
/// "Undo of a complete or skip").
struct OccurrenceUndo: Sendable {
    var seriesID: TaskID
    /// The series' fields the server's plan writes, before the action (`nil`: no value).
    var series: [String: Data?]
    /// The server's answer: the record, or the series.
    var answer: OccurrenceAnswer
    /// The record's fields before the action, when it existed then; `nil` when the
    /// action created it (or wrote none).
    var recordBefore: [String: Data?]?

    /// The answer is a record of the series, not the series.
    var recordID: TaskID? { answer.id == seriesID ? nil : answer.id }
}

/// An occurrence of a task that a completion is being performed for
/// (``LiveRepository/takeOccurrence(of:)``, C-3).
struct CompletingOccurrence: Hashable, Sendable {
    var taskID: TaskID
    var date: CalendarDay
}

/// An occurrence action whose request failed without an answer (issue #223). Retry sends
/// the same action, for the same date, even when a pull has moved the series since, and
/// compares with the series as it was before the first attempt.
struct OccurrenceAttempt: Sendable, Codable {
    var action: OccurrenceAction
    var before: OccurrenceSnapshot
}

/// A series and its records as stored before an occurrence action was sent.
struct OccurrenceSnapshot: Sendable, Codable {
    /// The series' fields the server's plan writes (`nil`: no value).
    var series: [String: Data?]
    /// The fields of each record of the series.
    var records: [TaskID: [String: Data?]]
    /// The series' winning `due` register, with its clock and device.
    var seriesDue: FieldRegister?
    var seriesCompletion: FieldRegister?
    var generation: String?
}

/// Completing and skipping occurrences of a repeating series (issue #221; rules and
/// sources: docs/server-contract.md, "Repeating tasks: complete, skip, reopen and
/// reschedule (D9)").
///
/// - **Send.** The server plans the next date with the full rule grammar, which this
///   client does not have, so the action is a REST request
///   (``OpenTodoClient/actOnOccurrence(_:taskID:date:completedAt:)``) that names the
///   occurrence. The series' unsent changes are sent first; the action is refused while
///   any remain. Nothing is written locally: a sync run pulls what the server wrote.
/// - **A series on a recorded date** (issue #223) is repaired first
///   (``repairSeries(_:beforeAction:)``), and its repair sent, so that the action names
///   the free date the series moved to instead of the recorded one, which the server
///   would refuse (`not_an_occurrence`). A retry after a lost answer is not repaired: it
///   names the same date as the first attempt.
/// - **A lost answer** (issue #223). A repeat of an applied action is refused with
///   `not_an_occurrence`; after a pull the client looks for what the first request wrote:
///   the record with the action's completion time, or for a plain series' skip (which
///   writes no record) the series' due moved past the action's date by a REST write
///   (device `server:…`) newer than the due it had, with no record on that date. Then the
///   action counts as done. Retry after a failure without an answer compares with the
///   series as it was before the first attempt (``LiveRepository/occurrenceAttempts``).
/// - **Undo** writes ordinary sync ops in one batch, as the web app's undo of a
///   completion does (web/src/lib/undoActions.ts v1.15.0, `completeUndoable`): the
///   series' dates (and completion, when the action ended it) back, the record the action
///   created trashed and marked undone (`deleted_at`, `completed_at: null`,
///   `skipped: true`), a record that existed before back to its values. It waits until the
///   action's ops were pulled, so that its own ops are newer. Redo sends the action again.
extension LiveRepository {
    /// The series fields an action may write: the dates moved to the next occurrence,
    /// `completed_at` and `completed_by` when it ends the series, `assignee_id` when a
    /// rotation passes it on (upstream internal/httpapi/occurrence_actions.go v1.15.0,
    /// `writeOccurrencePlan`; internal/sync/occurrences.go, `PlanActOn`).
    static let seriesFields = ["due", "deadline", "start", "completed_at", "completed_by", "assignee_id"]
    /// The record fields an action writes on a record that already exists.
    static let recordFields = ["completed_at", "completed_by", "skipped", "deleted_at"]

    /// Sends `action` to the server and pulls its result. See the extension's notes. A
    /// call with the ID of an action being sent waits for its result
    /// (``performOnce(_:start:)``).
    ///
    /// - Throws: ``CommandError/taskNotFound(_:)`` for an unknown or deleted series;
    ///   ``CommandError/unsupported(_:_:)`` with ``UnsupportedWrite/recurringCompletion``
    ///   for a task that is not an open series, or when no server is configured; the
    ///   sync run's ``AppError`` (``AppError/offline`` when there is none) while the
    ///   series has unsent changes; whatever the request throws.
    @discardableResult
    public func actOnOccurrence(_ action: OccurrenceAction) async throws -> CommandID {
        try await performOnce(action.id) { { repository in try await repository.actOnOccurrenceNow(action) } }
    }

    /// The run of ``actOnOccurrence(_:)`` and of a completion of a series
    /// (``perform(_:)``), whose ID is reserved: the step is recorded once the server
    /// answered.
    func actOnOccurrenceNow(_ action: OccurrenceAction) async throws -> Bool {
        guard let occurrences else { throw CommandError.unsupported(action.seriesID, .recurringCompletion) }
        let (sent, undo) = try await send(action, through: occurrences)
        occurrenceSteps[action.id] = OccurrenceStep(kind: .action(sent, undo))
        return true
    }

    /// The occurrence action that a `complete` of an open series stands for, or `nil` for
    /// every other command (``perform(_:)`` sends those as field writes).
    ///
    /// A completion that names an occurrence (``Command/occurrence``) the task as stored no
    /// longer stands on is dropped (C-3): that occurrence was completed, skipped or moved
    /// on since, here or on another device, or the series ended. Sending it for the stored
    /// series would complete the next occurrence, which the user never saw.
    ///
    /// - Throws: ``CommandError/occurrenceMoved(_:)`` for such a completion;
    ///   ``CommandError/unsupported(_:_:)`` with
    ///   ``UnsupportedWrite/recurringCompletion`` for a series without a due date, and for
    ///   a completion made more than a minute ago (a late delivery from the Watch) when
    ///   the series' due date has changed since: it would complete another occurrence.
    func occurrenceAction(for command: Command, expected: CompletionRevision? = nil) async throws -> OccurrenceAction? {
        guard case let .complete(id, taskID, completedAt, _) = command else { return nil }
        // Retry of a completion that got no answer: the same occurrence, whatever was
        // pulled since (issue #223).
        if let attempt = occurrenceAttempts[id] { return attempt.action }
        let now = clock.now()
        return try await store.write { tx -> OccurrenceAction? in
            let current = try WriteSafety.current(taskID, in: tx)
            if command.missesOccurrence(of: current) { throw CommandError.occurrenceMoved(taskID) }
            guard let series = current, series.isRecurring, !series.isCompleted, !series.isDeleted else {
                return nil
            }
            if let expected, try Self.completionRevision(of: taskID, in: tx) != expected {
                throw CompletionSuperseded()
            }
            // A viewer completes nothing in a shared project (issue #159).
            if Team(me: nil, memberships: try TeamDirectory.read(tx)).isReadOnly(series) {
                throw CommandError.unsupported(taskID, .readOnlyProject)
            }
            guard let date = series.currentOccurrence else {
                throw CommandError.unsupported(taskID, .recurringCompletion)
            }
            if now.timeIntervalSince(completedAt) > 60 {
                let entity = EntityRef.task(taskID)
                let winners = RowMaterializer.winners(
                    registers: try tx.fieldRegisters(of: entity),
                    pending: try tx.pendingOps(.entity(entity), limit: nil))
                if let due = winners[TaskField.due.rawValue], due.ts > JSONCoding.milliseconds(completedAt) {
                    throw CommandError.unsupported(taskID, .recurringCompletion)
                }
            }
            return OccurrenceAction(id: id, kind: .complete, seriesID: taskID, date: date, at: completedAt)
        }
    }

    /// Takes the occurrence that `command` completes, when it names one
    /// (``Command/occurrence``), for as long as ``perform(_:)`` performs it; the run gives
    /// it back. Taken before the first suspension, so that of two completions of one
    /// occurrence that come in at once (two windows, a row and the detail) the second finds
    /// it taken and is dropped (C-3): until the first one's result is pulled, the series as
    /// stored still stands on that occurrence, and the second would be sent as well.
    /// - Returns: The occurrence to give back, or `nil` when nothing was taken: `command`
    ///   names no occurrence, or it is a repeat of the command that holds it, which waits
    ///   for that command's result (``performOnce(_:start:)``) and takes nothing.
    /// - Throws: ``CommandError/occurrenceMoved(_:)`` while another completion of the
    ///   occurrence is being performed.
    func takeOccurrence(of command: Command) throws(CommandError) -> CompletingOccurrence? {
        guard let date = command.occurrence else { return nil }
        let occurrence = CompletingOccurrence(taskID: command.taskID, date: date)
        if let holder = completingOccurrences[occurrence] {
            guard holder == command.id else { throw .occurrenceMoved(command.taskID) }
            return nil
        }
        completingOccurrences[occurrence] = command.id
        return occurrence
    }

    /// Undoes an occurrence action, or redoes one (the undo of its undo).
    func undoOccurrenceStep(_ id: CommandID) async throws -> CommandID {
        guard let step = occurrenceSteps[id] else { throw CommandError.unknownCommand(id) }
        guard !step.isUndone else { throw CommandError.alreadyUndone(id) }
        switch step.kind {
        case let .action(action, undo):
            occurrenceSteps[id]?.isUndone = true
            do {
                let undoID = try await writeUndo(undo)
                occurrenceSteps[undoID] = OccurrenceStep(kind: .undo(action))
                await syncEngine.trigger(.localChange)
                return undoID
            } catch {
                occurrenceSteps[id]?.isUndone = false
                throw error
            }
        case let .undo(action):
            occurrenceSteps[id]?.isUndone = true
            do {
                return try await actOnOccurrence(action.withID(.generate()))
            } catch {
                occurrenceSteps[id]?.isUndone = false
                throw error
            }
        }
    }

    // MARK: - Watch occurrence receipts

    func watchOccurrenceAttempt(_ id: CommandID) async throws -> OccurrenceAttempt? {
        try await store.write { tx in
            try tx.syncMetadata(Self.watchOccurrenceKey(id)).map {
                try JSONDecoder().decode(OccurrenceAttempt.self, from: $0)
            }
        }
    }

    private static func watchOccurrenceKey(_ id: CommandID) -> String { "watch_occurrence." + id.rawValue }

    func finalizeWatchReceipt(_ id: CommandID, outcome: CommandOutcome) async throws {
        try await store.write { tx in
            try tx.saveWatchCommandReceipt(id, outcome: outcome)
            try tx.setSyncMetadata(nil, for: Self.watchOccurrenceKey(id))
        }
    }

    /// Persist the exact REST operation before sending it. A retry first pulls and looks
    /// for the original completion, and never resolves a different occurrence date.
    func performWatchOccurrence(_ requested: OccurrenceAction, retrying saved: OccurrenceAttempt? = nil) async throws {
        guard let occurrences else { throw CommandError.unsupported(requested.seriesID, .recurringCompletion) }
        let attempt: OccurrenceAttempt
        if let saved {
            attempt = saved
            guard case .completed = try await syncEngine.syncForOccurrence() else {
                throw syncEngine.currentActivity.lastError ?? AppError.offline
            }
        } else {
            let action = try await prepare(requested)
            attempt = OccurrenceAttempt(action: action, before: try await snapshot(of: action.seriesID))
            try await store.write { tx in
                let key = Self.watchOccurrenceKey(action.id)
                guard try tx.syncMetadata(key) == nil, try !tx.hasWatchCommandReceipt(action.id) else {
                    throw AppError.offline
                }
                try tx.setSyncMetadata(JSONEncoder().encode(attempt), for: key)
            }
        }
        let action = attempt.action
        let before = attempt.before
        let answer: OccurrenceAnswer
        if saved != nil, let reconciled = try await watchCompletionEvidence(attempt) {
            answer = reconciled
        } else {
            if saved != nil {
                let current = try await snapshot(of: action.seriesID)
                guard current.generation == before.generation, current.seriesDue == before.seriesDue,
                    current.seriesCompletion == before.seriesCompletion, current.records == before.records,
                    try await checkSeries(action.seriesID)
                else { throw WatchCommandRefusal(reason: "occurrence_unverified") }
            }
            try await syncEngine.requireCheckedConnection()
            do {
                answer = try await occurrences.actOnWatchOccurrence(action)
            } catch let refusal as OpenTodoRefusal {
                guard case .completed = try await syncEngine.syncForOccurrence() else {
                    throw syncEngine.currentActivity.lastError ?? AppError.offline
                }
                guard let reconciled = try await watchCompletionEvidence(attempt) else {
                    switch refusal.code {
                    case .notFound: throw WatchCommandRefusal(reason: "not_found")
                    case .notAnOccurrence, .notRecurring, .forbidden, .invalidInput:
                        throw WatchCommandRefusal(reason: "occurrence_unverified")
                    default: throw refusal
                    }
                }
                answer = reconciled
            }
        }
        try await finalizeWatchReceipt(action.id, outcome: .confirmed)
        await syncEngine.sync()
        let undo = OccurrenceUndo(
            seriesID: action.seriesID, series: before.series, answer: answer,
            recordBefore: answer.id == action.seriesID ? nil : before.records[answer.id])
        occurrenceSteps[action.id] = OccurrenceStep(kind: .action(action, undo))
    }

    private func watchCompletionEvidence(_ attempt: OccurrenceAttempt) async throws -> OccurrenceAnswer? {
        let action = attempt.action
        if let record = try await ownRecord(action, before: attempt.before) {
            let confirmed = try await store.write { tx in
                let completion = try tx.fieldRegister(.task(record), field: "completed_at")
                let row = try tx.task(record)
                return completion?.device.hasPrefix("server:") == true && row?.serverFacts.isSkipped == false
            }
            if confirmed { return OccurrenceAnswer(id: record, fields: [:]) }
        }
        // At the end of a series the server completes the series itself without a record.
        let at = JSONValue.number(Double(JSONCoding.milliseconds(action.at)))
        let before = attempt.before.seriesCompletion
        return try await store.write { tx in
            guard let row = try WriteSafety.current(action.seriesID, in: tx), row.due?.date == action.date,
                let completed = try tx.fieldRegister(.task(action.seriesID), field: "completed_at"),
                completed.device.hasPrefix("server:"), Self.json(completed.value) == at,
                Self.json(before?.value) != at
            else { return nil }
            return OccurrenceAnswer(id: action.seriesID, fields: [:])
        }
    }

    // MARK: - Sending

    /// Sends `action` (after a repair of its series, the action for the date the series
    /// moved to) and returns the action sent with what its undo needs.
    private func send(_ action: OccurrenceAction, through occurrences: any OccurrenceTransport) async throws
        -> (OccurrenceAction, OccurrenceUndo)
    {
        let seriesID = action.seriesID
        let action = try await prepare(action)
        var before = try await snapshot(of: seriesID)
        let answer: OccurrenceAnswer
        try await syncEngine.requireCheckedConnection()
        do {
            answer = try await occurrences.actOnOccurrence(
                action.kind, taskID: seriesID, date: action.date, completedAt: action.at)
        } catch let refusal as OpenTodoRefusal {
            let first = occurrenceAttempts.removeValue(forKey: action.id)?.before ?? before
            // Pull what the server holds, so the lists show it.
            await syncEngine.sync()
            // A retried request after a lost answer: the first one was applied.
            guard refusal.code == .notAnOccurrence, let applied = try await appliedEarlier(action, before: first)
            else { throw refusal }
            answer = applied
            before = first
        } catch {
            // No answer: the request may have been applied. Retry compares with this.
            if occurrenceAttempts[action.id] == nil {
                occurrenceAttempts[action.id] = OccurrenceAttempt(action: action, before: before)
            }
            throw error
        }
        occurrenceAttempts[action.id] = nil
        // Pull the result. Offline now, the next sync run pulls it; undo waits for it.
        await syncEngine.sync()
        let now = clock.now()
        _ = try await store.write { tx in
            // Issue #75: the action has no op of its own; the server stored it.
            try tx.applyLocalChange(LocalChange(commandID: action.id, now: now))
        }
        let recordBefore = before.records[answer.id] ?? nil
        let undo = OccurrenceUndo(
            seriesID: seriesID, series: before.series, answer: answer,
            recordBefore: answer.id == seriesID ? nil : recordBefore)
        return (action, undo)
    }

    /// `action` once its series can be acted on: the series as stored, and its unsent
    /// changes sent first (the server plans from its own copy, and a change sent after the
    /// action would be older than the server's ops and lose to them).
    ///
    /// A new action on a series that stands on a recorded date repairs the series first
    /// and sends the repair (issue #223), then names the date the series moved to. The
    /// repair waits for the series' unsent changes, and a pull can bring a record that
    /// needs one, so it is tried again after each sync run (at most three runs). A retry
    /// after a request without an answer names the first attempt's date, unrepaired.
    ///
    /// - Throws: the sync run's ``AppError`` (``AppError/offline`` when there is none)
    ///   while the series still has unsent changes; the ``AppError`` of the read of the
    ///   series' dates.
    private func prepare(_ action: OccurrenceAction) async throws -> OccurrenceAction {
        try await syncEngine.checkConnectionForOccurrence()
        let seriesID = action.seriesID
        if let attempt = occurrenceAttempts[action.id] {
            if !(try await checkSeries(seriesID)) {
                try await syncEngine.syncForOccurrence()
                guard try await checkSeries(seriesID) else {
                    throw syncEngine.currentActivity.lastError ?? AppError.offline
                }
            }
            return attempt.action
        }
        seriesRepairs.moved[seriesID] = nil
        var runs = 0
        while true {
            try await repairSeries(seriesID, beforeAction: true)
            if try await checkSeries(seriesID) { break }
            guard runs < 3 else { throw syncEngine.currentActivity.lastError ?? AppError.offline }
            runs += 1
            if case .completed = try await syncEngine.syncForOccurrence() { continue }
            // A run that stopped may still have sent the series' changes.
            guard try await checkSeries(seriesID) else {
                throw syncEngine.currentActivity.lastError ?? AppError.offline
            }
        }
        var action = action
        if let repair = seriesRepairs.moved[seriesID], repair.from == action.date { action.date = repair.to }
        return action
    }

    /// `true` when the series can be acted on now: it has no change waiting to be sent.
    /// - Throws: ``CommandError`` when it is not an open series.
    private func checkSeries(_ seriesID: TaskID) async throws -> Bool {
        try await store.write { tx in
            guard let series = try WriteSafety.current(seriesID, in: tx), !series.isDeleted else {
                throw CommandError.taskNotFound(seriesID)
            }
            guard series.isRecurring, !series.isCompleted else {
                throw CommandError.unsupported(seriesID, .recurringCompletion)
            }
            return try tx.pendingOps(.entity(.task(seriesID)), limit: nil).allSatisfy(\.status.isRejected)
        }
    }

    /// The series' and its records' fields as stored now.
    private func snapshot(of seriesID: TaskID) async throws -> OccurrenceSnapshot {
        try await store.write { tx in
            let series = try Self.values(of: seriesID, fields: Self.seriesFields, in: tx)
            var records: [TaskID: [String: Data?]] = [:]
            for id in try Self.recordIDs(of: seriesID, in: tx) {
                records[id] = try Self.values(of: id, fields: Self.recordFields + ["due", "occurrence_date"], in: tx)
            }
            return OccurrenceSnapshot(
                series: series, records: records, seriesDue: try Self.register(of: seriesID, field: "due", in: tx),
                seriesCompletion: try Self.register(of: seriesID, field: "completed_at", in: tx),
                generation: try tx.syncCheckpoint().generation)
        }
    }

    /// After `not_an_occurrence` for a repeated request, and a pull: what the first request
    /// wrote, as the answer it would have had, or `nil` when the store shows nothing of
    /// it. See the extension's notes, "A lost answer".
    private func appliedEarlier(_ action: OccurrenceAction, before: OccurrenceSnapshot) async throws
        -> OccurrenceAnswer?
    {
        if let record = try await ownRecord(action, before: before) {
            return OccurrenceAnswer(id: record, fields: [:])
        }
        guard action.kind == .skip, try await seriesSkipped(action, before: before) else { return nil }
        return OccurrenceAnswer(id: action.seriesID, fields: [:])
    }

    /// The live record of the action's date that holds the action's completion time and did
    /// not hold it before, if the pull brought one: a completion, or a habit's skip
    /// (upstream internal/sync/occurrences.go v1.15.0, `actionFields`: both write the
    /// request's `completed_at`).
    private func ownRecord(_ action: OccurrenceAction, before: OccurrenceSnapshot) async throws -> TaskID? {
        let at = JSONValue.number(Double(JSONCoding.milliseconds(action.at)))
        return try await store.write { tx in
            for id in try Self.liveRecords(of: action.seriesID, on: action.date, in: tx) {
                let values = try Self.values(of: id, fields: ["completed_at"], in: tx)
                guard Self.json(values["completed_at"] ?? nil) == at else { continue }
                if let earlier = before.records[id], Self.json(earlier["completed_at"] ?? nil) == at { continue }
                return id
            }
            return nil
        }
    }

    /// `true` when the store shows a plain series' skip of the action's date, which writes
    /// no record (upstream `PlanActOn`, "A plain series' skip of its current occurrence
    /// writes no record"): the series stood on that date before, its due now stands
    /// later and was written by the server for a REST request (device `server:…`,
    /// docs/server-contract.md, "What comes back through sync") after the due it had, and
    /// no live record of the series is on that date.
    private func seriesSkipped(_ action: OccurrenceAction, before: OccurrenceSnapshot) async throws -> Bool {
        guard let earlier = before.seriesDue, Self.dueDate(earlier.value) == action.date else { return false }
        return try await store.write { tx in
            guard let series = try WriteSafety.current(action.seriesID, in: tx), series.isRecurring,
                !series.isCompleted, !series.isDeleted,
                let due = try Self.register(of: action.seriesID, field: "due", in: tx),
                due.device.hasPrefix("server:"), due.wins(over: earlier),
                let date = Self.dueDate(due.value), date > action.date
            else { return false }
            return try Self.liveRecords(of: action.seriesID, on: action.date, in: tx).isEmpty
        }
    }

    // MARK: - Undo

    private func writeUndo(_ undo: OccurrenceUndo) async throws -> CommandID {
        if !(try await isPulled(undo)) {
            try await syncEngine.syncForOccurrence()
            guard try await isPulled(undo) else { throw syncEngine.currentActivity.lastError ?? AppError.offline }
        }
        let undoID = CommandID.generate()
        let now = clock.now()
        let calendar = calendar
        try await store.write { tx in
            let ops = try Self.undoOps(undo, now: now, calendar: calendar, in: tx)
            var rows: [TaskItem] = []
            for id in Set(ops.map(\.entity).filter { $0.kind == .task }.map { TaskID($0.id) }) {
                guard var row = try tx.task(id) else { continue }
                for op in ops where op.entity == .task(id) {
                    try TaskField(rawValue: op.field)?.apply(op.value, to: &row)
                    if op.field == TaskFactField.skipped.rawValue { row.serverFacts.isSkipped = true }
                }
                rows.append(row)
            }
            try tx.applyLocalChange(LocalChange(commandID: undoID, tasks: rows, ops: ops, now: now))
            try WriteSafety.refreshReminderRows(touchedBy: ops, except: nil, in: tx)
        }
        return undoID
    }

    /// `true` when the store holds what the server answered: the answered task's
    /// `completed_at` and, for the series, its `due`.
    private func isPulled(_ undo: OccurrenceUndo) async throws -> Bool {
        guard !undo.answer.fields.isEmpty else { return true }
        let fields = undo.answer.id == undo.seriesID ? ["completed_at", "due"] : ["completed_at"]
        return try await store.write { tx in
            let values = try Self.values(of: undo.answer.id, fields: fields, in: tx)
            return fields.allSatisfy { Self.json(values[$0] ?? nil) == (undo.answer.fields[$0] ?? .null) }
        }
    }

    /// The ops of an undo, in one batch.
    private static func undoOps(
        _ undo: OccurrenceUndo, now: Date, calendar: Calendar, in tx: any LocalStoreTransaction
    ) throws -> [LocalOp] {
        var ops: [LocalOp] = []
        let series = EntityRef.task(undo.seriesID)
        let current = try values(of: undo.seriesID, fields: seriesFields, in: tx)
        for field in seriesFields {
            let old = undo.series[field] ?? nil
            guard json(old) != json(current[field] ?? nil) else { continue }
            ops.append(LocalOp(entity: series, field: field, value: old ?? JSONCoding.encode(String?.none)))
        }
        // The reminders follow the series' dates back, as with every due and deadline change.
        if var row = try tx.task(undo.seriesID) {
            for op in ops { try TaskField(rawValue: op.field)?.apply(op.value, to: &row) }
            if ops.contains(where: { $0.field == TaskField.due.rawValue }) {
                ops += try WriteSafety.reminderOps(forDueOf: undo.seriesID, due: row.due, calendar: calendar, in: tx)
            }
            if ops.contains(where: { $0.field == TaskField.deadline.rawValue }) {
                ops += try WriteSafety.reminderOps(
                    forDeadlineOf: undo.seriesID, deadline: row.deadline, calendar: calendar, in: tx)
            }
        }
        guard let recordID = undo.recordID else { return ops }
        let record = EntityRef.task(recordID)
        if let before = undo.recordBefore {
            let current = try values(of: recordID, fields: recordFields, in: tx)
            for field in recordFields {
                let old = before[field] ?? nil
                guard json(old) != json(current[field] ?? nil) else { continue }
                ops.append(LocalOp(entity: record, field: field, value: old ?? JSONCoding.encode(String?.none)))
            }
        } else {
            // web/src/lib/undoActions.ts v1.15.0: the created record is trashed and marked
            // undone, "so no live record makes that date an exception and the Trash leaves
            // it out".
            ops += [
                LocalOp(entity: record, field: "deleted_at", value: JSONCoding.encode(JSONCoding.milliseconds(now))),
                LocalOp(entity: record, field: "completed_at", value: JSONCoding.encode(Int64?.none)),
                LocalOp(entity: record, field: "completed_by", value: JSONCoding.encode(String?.none)),
                LocalOp(entity: record, field: "skipped", value: JSONCoding.encode(true)),
            ]
        }
        return ops
    }

    // MARK: - Registers

    /// The IDs of the tasks whose `series_id` is `seriesID`.
    private static func recordIDs(of seriesID: TaskID, in tx: any LocalStoreTransaction) throws -> [TaskID] {
        try tx.fieldRegisters(kind: .task, field: TaskFactField.seriesID.rawValue).compactMap { register in
            guard register.entity.id != seriesID.rawValue, json(register.value) == .string(seriesID.rawValue)
            else { return nil }
            return TaskID(register.entity.id)
        }
    }

    /// The live records of `seriesID` that stand for `date`.
    private static func liveRecords(of seriesID: TaskID, on date: CalendarDay, in tx: any LocalStoreTransaction)
        throws -> [TaskID]
    {
        try recordIDs(of: seriesID, in: tx).filter { id in
            guard let record = try WriteSafety.current(id, in: tx), !record.isDeleted else { return false }
            return (record.serverFacts.occurrenceDate ?? record.due?.date) == date
        }
    }

    /// The winning raw value of each of `fields` of a task (register or unconfirmed op);
    /// `nil` for a field with neither.
    private static func values(of id: TaskID, fields: [String], in tx: any LocalStoreTransaction) throws
        -> [String: Data?]
    {
        let winners = try winners(of: id, in: tx)
        var result: [String: Data?] = [:]
        for field in fields { result[field] = winners[field]?.value }
        return result
    }

    /// The winning register of one field of a task (register or unconfirmed op), with its
    /// clock and device.
    private static func register(of id: TaskID, field: String, in tx: any LocalStoreTransaction) throws
        -> FieldRegister?
    {
        try winners(of: id, in: tx)[field]
    }

    private static func winners(of id: TaskID, in tx: any LocalStoreTransaction) throws -> [String: FieldRegister] {
        let entity = EntityRef.task(id)
        return RowMaterializer.winners(
            registers: try tx.fieldRegisters(of: entity), pending: try tx.pendingOps(.entity(entity), limit: nil))
    }

    /// The calendar date of a raw `due` value (`{"date": "YYYY-MM-DD", …}`), the date the
    /// server's occurrences count in.
    private static func dueDate(_ data: Data) -> CalendarDay? {
        guard case let .object(due) = json(data), case let .string(date)? = due["date"] else { return nil }
        return CalendarDay(date)
    }

    /// A raw value as JSON; no value reads as `null`, the default of every field.
    private static func json(_ data: Data?) -> JSONValue {
        guard let data else { return .null }
        return (try? JSONDecoder().decode(JSONValue.self, from: data)) ?? .null
    }
}
