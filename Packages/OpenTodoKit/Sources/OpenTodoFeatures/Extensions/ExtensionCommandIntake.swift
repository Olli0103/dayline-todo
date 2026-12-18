import Foundation
import OpenTodoExtensionBridge
import OpenTodoModel
import OpenTodoRepository

/// What one intake did (``ExtensionCommandIntake/takeIn()``).
public struct ExtensionIntakeReport: Hashable, Sendable {
    /// Commands stored in the account's database now (to be sent with the next sync).
    public var stored: [CommandID] = []
    /// Completions whose task was stored but not every open subtask (issue #37): the
    /// command stays queued, and a later intake completes only the subtasks still open.
    public var partiallyStored: [CommandID] = []
    /// Commands taken in before (a repeated intake after a crash): removed, nothing written.
    public var alreadyTakenIn: [CommandID] = []
    /// Commands that can never be applied (another account's, an unknown or repeating task,
    /// an empty title): removed, nothing written.
    public var dropped: [CommandID] = []
    /// Old shares that need a shorter title or note. They remain queued for editing.
    public var needsEditing: [CommandID] = []
    /// `true` when the intake stopped at a command it could not store (the database could
    /// not be written); that command and the ones after it stay queued for the next intake.
    public var stoppedEarly = false

    public init() {}

    /// Something was written: the app should sync.
    public var hasChanges: Bool { !stored.isEmpty || !partiallyStored.isEmpty }
}

/// The app's side of the extensions' queue (WP-51; docs/architecture.md, "Widgets and
/// extensions"): takes in the commands that the widget (a completion, or the reopen of one,
/// audit G-3) and the Share extension (a new task) queued in the App Group folder and
/// performs them on the account's repository, so they are stored, synced and undone like
/// any other change. An extension never sends anything.
///
/// **Exactly once.** Each queued command becomes a ``Command`` with the queued command's ID
/// (for a completion, the task's own command; its subtasks' commands get new IDs). The
/// order per command is: perform, record its ID in the account's ledger (on disk, in the
/// account's data folder), remove the file. So:
/// - a command taken in before is recognised by the ledger and only its file is removed;
/// - should the app stop between performing and recording, the repository recognises the
///   repeated command ID while its ops are queued, a created task by its task ID (generated
///   in the extension), a completion by the task being completed already, and a reopen
///   (audit G-3) by the task being open already;
/// - a command that could not be stored stays queued, and so do the ones after it, so the
///   commands are applied in the order they were made;
/// - a completion whose task was stored but not every subtask stays queued and is marked
///   in the ledger (``ExtensionCommandLedger/unfinished``): the next intake, also after a
///   restart, completes only the subtasks still open, and none once the task was reopened.
///
/// **Only the open account.** A command queued for another account is dropped (the account
/// signed out meanwhile, or another one signed in): nothing is kept for a later account,
/// as with Siri. The app runs no intake while signed out; sign-out empties the queue.
public actor ExtensionCommandIntake {
    private let container: SharedContainer
    private let accountID: String
    private let repository: any Repository
    private let ledgerFile: URL?
    private var ledger: ExtensionCommandLedger
    private let now: @Sendable () -> Date
    private var isRunning = false
    private var runAgain = false
    /// The calls that came while an intake ran: they wait for its extra pass and get its report.
    private var followers: [CheckedContinuation<ExtensionIntakeReport, Never>] = []

    /// - Parameters:
    ///   - container: the shared folder.
    ///   - accountID: the open account's ID (``SharedAccount/id``).
    ///   - repository: the open account's repository.
    ///   - ledgerFile: where the IDs taken in are kept (``AccountDataFolder/extensionCommandLedger``);
    ///     `nil` keeps them in memory (tests).
    public init(
        container: SharedContainer, accountID: String, repository: any Repository, ledgerFile: URL?,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.container = container
        self.accountID = accountID
        self.repository = repository
        self.ledgerFile = ledgerFile
        self.now = now
        var ledger = ledgerFile.flatMap(ExtensionCommandLedger.load(from:)) ?? ExtensionCommandLedger()
        ledger.prune(now: now())
        self.ledger = ledger
    }

    /// Takes in every queued command, oldest first, and returns once they are stored (or the
    /// intake stopped at one it could not store).
    ///
    /// A call while an intake runs is folded into one more pass of the running intake, and
    /// returns with it, with the report of both (audit VC-2): the background flush, for
    /// example, syncs right after this returns, so it must not return before the commands
    /// queued meanwhile are stored.
    @discardableResult
    public func takeIn() async -> ExtensionIntakeReport {
        if isRunning {
            runAgain = true
            return await withCheckedContinuation { followers.append($0) }
        }
        isRunning = true
        var report = ExtensionIntakeReport()
        repeat {
            runAgain = false
            await pass(into: &report)
        } while runAgain && !report.stoppedEarly
        // No suspension from the last check of `runAgain` to here: a later call starts a
        // new intake.
        isRunning = false
        let waiting = followers
        followers.removeAll()
        for follower in waiting { follower.resume(returning: report) }
        return report
    }

    /// The IDs of every command taken in, oldest first (tests, diagnostics).
    public var takenInCommandIDs: [CommandID] { ledger.entries.map(\.id) }

    /// Only the oldest draft is presented. A successful edit starts another pass.
    /// Keep the text out of the report, which is also used for diagnostics.
    public private(set) var shareForReview: ExtensionCommand?

    public func reviseShare(_ original: ExtensionCommand, with draft: SharedTaskDraft) throws -> Bool {
        guard shareForReview == original,
            try container.reviseShare(original, for: accountID, with: draft)
        else { return false }
        shareForReview = nil
        return true
    }

    /// A call came while an intake ran: the running intake takes one more pass (tests).
    var hasFollowUpPass: Bool { runAgain }

    private func pass(into report: inout ExtensionIntakeReport) async {
        shareForReview = nil
        report.needsEditing.removeAll()
        for command in container.queuedCommands() {
            if ledger.contains(command.id) {
                // Only once the ledger on disk knows it (a write that failed before): the
                // sign-out question finds every save in the queue or in that file (audit 1).
                if persistLedger() { container.removeCommand(command.id) }
                report.alreadyTakenIn.append(command.id)
                continue
            }
            guard command.accountID == accountID else {
                container.removeCommand(command.id)
                report.dropped.append(command.id)
                continue
            }
            switch await perform(command) {
            case .needsEditing:
                // Never discard an older share as refused or block unrelated saves.
                if shareForReview == nil { shareForReview = command }
                report.needsEditing.append(command.id)
            case .stored:
                // No suspension from here to the removal: the ledger is on disk before the
                // file goes, and the file stays when it could not be written.
                ledger.record(command.id, at: now())
                if persistLedger() { container.removeCommand(command.id) }
                report.stored.append(command.id)
            case .nothingToDo:
                ledger.record(command.id, at: now())
                if persistLedger() { container.removeCommand(command.id) }
                report.alreadyTakenIn.append(command.id)
            case .refused:
                if ledger.isUnfinished(command.id) {
                    ledger.forgetUnfinished(command.id)
                    persistLedger()
                }
                container.removeCommand(command.id)
                report.dropped.append(command.id)
            case let .partiallyStored(failed):
                // The task's own completion is stored, in order with the commands after it;
                // the file stays for the subtasks still to store.
                ledger.markUnfinished(command.id, failed: failed)
                persistLedger()
                report.partiallyStored.append(command.id)
            case .notStored:
                report.stoppedEarly = true
                return
            }
        }
    }

    private enum Outcome {
        case stored
        case needsEditing
        /// The task's completion was stored, but a subtask's could not be; try that again
        /// later.
        case partiallyStored([TaskID])
        /// The change is there already (an earlier intake that stopped before the ledger
        /// was written).
        case nothingToDo
        /// It can never be applied.
        case refused
        /// It could not be stored now; try again later.
        case notStored
    }

    private func perform(_ command: ExtensionCommand) async -> Outcome {
        switch command.action {
        case let .complete(taskID):
            return await complete(taskID, commandID: command.id, at: command.issuedAt)
        case let .reopen(taskID):
            return await reopen(taskID, commandID: command.id, tappedAt: command.issuedAt)
        case let .create(taskID, title, notes):
            let trimmedNotes = notes?.trimmingCharacters(in: .whitespacesAndNewlines)
            let draft = TaskDraft(title: title, notes: trimmedNotes?.isEmpty == false ? trimmedNotes : nil)
            guard taskID.isWellFormed else { return .refused }
            do {
                // Created by an earlier intake (the ID was generated in the extension).
                if try await repository.currentTask(taskID) != nil { return .nothingToDo }
                if command.source == .share, !draft.fieldsTooLongToSync.isEmpty { return .needsEditing }
                guard draft.canSave else { return .refused }
                let task = TaskItem(draft: draft, id: taskID, createdAt: command.issuedAt)
                try await repository.perform(.create(id: command.id, task: task))
                return .stored
            } catch CommandError.taskAlreadyExists(_) {
                return .nothingToDo
            } catch is CommandError {
                return .refused
            } catch {
                return .notStored
            }
        }
    }

    /// Completes the task as a list does (with its open subtasks unless the account keeps
    /// them, ``SubtreeCompletion``); the task's own command carries `commandID`.
    ///
    /// A command marked unfinished (an earlier intake stored the task but not every
    /// subtask) completes only the subtasks still open, as the account's setting says now;
    /// once the task was reopened meanwhile (Undo), nothing more.
    private func complete(_ taskID: TaskID, commandID: CommandID, at date: Date) async -> Outcome {
        let stored: TaskItem?
        // A task that cannot be read now is not gone: the command stays queued.
        do { stored = try await repository.currentTask(taskID) } catch { return .notStored }
        guard let task = stored, !task.isDeleted else { return .refused }
        let resumes = ledger.isUnfinished(commandID)
        if resumes != task.isCompleted { return .nothingToDo }
        // The widget queues task completions. A series needs an occurrence action.
        guard !task.isRecurring, task.canChangeCompletion else { return .refused }
        let subtasks: [Command]
        if resumes {
            let keeps = await repository.currentKeepsOpenSubtasks()
            guard let subtree = try? await repository.subtree(of: task.id) else { return .notStored }
            // Never complete a new or deliberately reopened sibling on a later delivery.
            let failed = ledger.unfinished?[commandID] ?? []
            subtasks = Array(SubtreeCompletion.commands(
                completing: task, at: date, subtree: subtree.filter { failed.contains($0.id) }, keepsOpenSubtasks: keeps
            ).dropFirst())
        } else {
            guard
                let commands = try? await SubtreeCompletion.commands(
                    completing: task, at: date, repository: repository),
                !commands.isEmpty
            else { return .notStored }
            do {
                try await repository.perform(.complete(task, at: date, id: commandID))
            } catch is CommandError {
                return .refused
            } catch {
                return .notStored
            }
            subtasks = Array(commands.dropFirst())
        }
        // A subtask this client refuses (read-only, a series) stays open, as in the lists;
        // one that could not be stored now is tried again by a later intake.
        var failed: [TaskID] = []
        for command in subtasks {
            do {
                try await repository.perform(command)
            } catch is CommandError {
                continue
            } catch {
                failed.append(command.taskID)
            }
        }
        return failed.isEmpty ? .stored : .partiallyStored(failed)
    }

    /// Reopens a task completed in the widget (audit G-3), also when an earlier intake took
    /// that completion in: only the task, as unchecking it in a list does
    /// (``SubtreeCompletion``). The command carries the queued command's ID.
    ///
    /// Nothing to do when the task is open (the completion was withdrawn before the app took
    /// it in, or the task was reopened elsewhere), and when it was completed again after the
    /// tap (`tappedAt`): that later completion is not the one the user took back. A repeated
    /// delivery is recognised by the ledger, or else by the task being open already.
    private func reopen(_ taskID: TaskID, commandID: CommandID, tappedAt: Date) async -> Outcome {
        let stored: TaskItem?
        do { stored = try await repository.currentTask(taskID) } catch { return .notStored }
        guard let task = stored, !task.isDeleted else { return .refused }
        // The widget completes no series, so it reopens none either.
        guard !task.isRecurring else { return .refused }
        guard let completedAt = task.completedAt, completedAt <= tappedAt,
            let command = Command.uncomplete(task, id: commandID)
        else { return .nothingToDo }
        do {
            try await repository.perform(command)
            return .stored
        } catch is CommandError {
            return .refused
        } catch {
            return .notStored
        }
    }

    /// - Returns: `false` when the ledger file could not be written.
    @discardableResult
    private func persistLedger() -> Bool {
        ledger.prune(now: now())
        guard let ledgerFile else { return true }
        return ledger.save(to: ledgerFile)
    }
}

/// The IDs of the extension commands the app took in for one account, kept for 14 days in
/// the account's data folder (``AccountDataFolder/extensionCommandLedger``), so a command is
/// never performed twice, also after a restart.
struct ExtensionCommandLedger: Hashable, Sendable, Codable {
    struct Entry: Hashable, Sendable, Codable {
        var id: CommandID
        var takenInAt: Date
    }

    private(set) var entries: [Entry] = []
    /// Completions whose task was stored but not every subtask (issue #37), until their
    /// subtasks are stored too (``record(_:at:)``). Optional so that a ledger written
    /// before it existed still loads.
    private(set) var unfinished: [CommandID: Set<TaskID>]?

    func contains(_ id: CommandID) -> Bool {
        entries.contains { $0.id == id }
    }

    func isUnfinished(_ id: CommandID) -> Bool {
        unfinished?[id] != nil
    }

    mutating func markUnfinished(_ id: CommandID, failed: [TaskID]) {
        if unfinished == nil { unfinished = [:] }
        unfinished?[id] = Set(failed)
    }

    mutating func forgetUnfinished(_ id: CommandID) {
        unfinished?.removeValue(forKey: id)
        if unfinished?.isEmpty == true { unfinished = nil }
    }

    mutating func record(_ id: CommandID, at date: Date) {
        forgetUnfinished(id)
        guard !contains(id) else { return }
        entries.append(Entry(id: id, takenInAt: date))
    }

    /// Forgets entries older than `maximumAge`, and the oldest beyond `maximumCount`.
    mutating func prune(now: Date, maximumAge: TimeInterval = 14 * 24 * 3_600, maximumCount: Int = 1_000) {
        entries.removeAll { now.timeIntervalSince($0.takenInAt) > maximumAge }
        if entries.count > maximumCount {
            entries.removeFirst(entries.count - maximumCount)
        }
    }

    static func load(from file: URL) -> ExtensionCommandLedger? {
        guard let data = try? Data(contentsOf: file) else { return nil }
        return try? JSONDecoder().decode(ExtensionCommandLedger.self, from: data)
    }

    /// - Returns: `false` when the file could not be written.
    @discardableResult
    func save(to file: URL) -> Bool {
        guard let data = try? JSONEncoder().encode(self) else { return false }
        try? FileManager.default.createDirectory(
            at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        return (try? data.write(to: file, options: .atomic)) != nil
    }
}
