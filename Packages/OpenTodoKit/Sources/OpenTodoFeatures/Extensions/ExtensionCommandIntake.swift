import Foundation
import OpenTodoExtensionBridge
import OpenTodoModel
import OpenTodoRepository

/// What one intake did (``ExtensionCommandIntake/takeIn()``).
public struct ExtensionIntakeReport: Hashable, Sendable {
    /// Commands stored in the account's database now (to be sent with the next sync).
    public var stored: [CommandID] = []
    /// Commands taken in before (a repeated intake after a crash): removed, nothing written.
    public var alreadyTakenIn: [CommandID] = []
    /// Commands that can never be applied (another account's, an unknown or repeating task,
    /// an empty title): removed, nothing written.
    public var dropped: [CommandID] = []
    /// `true` when the intake stopped at a command it could not store (the database could
    /// not be written); that command and the ones after it stay queued for the next intake.
    public var stoppedEarly = false

    public init() {}

    /// Something was written: the app should sync.
    public var hasChanges: Bool { !stored.isEmpty }
}

/// The app's side of the extensions' queue (WP-51; docs/architecture.md, "Widgets and
/// extensions"): takes in the commands that the widget (and later the Share extension)
/// queued in the App Group folder and performs them on the account's repository, so they
/// are stored, synced and undone like any other change. An extension never sends anything.
///
/// **Exactly once.** Each queued command becomes a ``Command`` with the queued command's ID
/// (for a completion, the task's own command; its subtasks' commands get new IDs). The
/// order per command is: perform, record its ID in the account's ledger (on disk, in the
/// account's data folder), remove the file. So:
/// - a command taken in before is recognised by the ledger and only its file is removed;
/// - should the app stop between performing and recording, the repository recognises the
///   repeated command ID while its ops are queued, a created task by its task ID (generated
///   in the extension), and a completion by the task being completed already;
/// - a command that could not be stored stays queued, and so do the ones after it, so the
///   commands are applied in the order they were made.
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

    /// Takes in every queued command, oldest first. Concurrent calls are folded into one
    /// more pass of the running call, which then reports for both.
    @discardableResult
    public func takeIn() async -> ExtensionIntakeReport {
        if isRunning {
            runAgain = true
            return ExtensionIntakeReport()
        }
        isRunning = true
        var report = ExtensionIntakeReport()
        repeat {
            runAgain = false
            await pass(into: &report)
        } while runAgain && !report.stoppedEarly
        isRunning = false
        return report
    }

    /// The IDs of every command taken in, oldest first (tests, diagnostics).
    public var takenInCommandIDs: [CommandID] { ledger.entries.map(\.id) }

    private func pass(into report: inout ExtensionIntakeReport) async {
        for command in container.queuedCommands() {
            if ledger.contains(command.id) {
                container.removeCommand(command.id)
                report.alreadyTakenIn.append(command.id)
                continue
            }
            guard command.accountID == accountID else {
                container.removeCommand(command.id)
                report.dropped.append(command.id)
                continue
            }
            switch await perform(command) {
            case .stored:
                // No suspension from here to the removal: the ledger is on disk before the
                // file goes.
                ledger.record(command.id, at: now())
                persistLedger()
                container.removeCommand(command.id)
                report.stored.append(command.id)
            case .nothingToDo:
                ledger.record(command.id, at: now())
                persistLedger()
                container.removeCommand(command.id)
                report.alreadyTakenIn.append(command.id)
            case .refused:
                container.removeCommand(command.id)
                report.dropped.append(command.id)
            case .notStored:
                report.stoppedEarly = true
                return
            }
        }
    }

    private enum Outcome {
        case stored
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
        case let .create(taskID, title, notes):
            let trimmedNotes = notes?.trimmingCharacters(in: .whitespacesAndNewlines)
            let draft = TaskDraft(title: title, notes: trimmedNotes?.isEmpty == false ? trimmedNotes : nil)
            guard draft.canSave, taskID.isWellFormed else { return .refused }
            let task = TaskItem(draft: draft, id: taskID, createdAt: command.issuedAt)
            do {
                // Created by an earlier intake (the ID was generated in the extension).
                if try await repository.currentTask(taskID) != nil { return .nothingToDo }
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
    private func complete(_ taskID: TaskID, commandID: CommandID, at date: Date) async -> Outcome {
        let stored: TaskItem?
        // A task that cannot be read now is not gone: the command stays queued.
        do { stored = try await repository.currentTask(taskID) } catch { return .notStored }
        guard let task = stored, !task.isDeleted else { return .refused }
        if task.isCompleted { return .nothingToDo }
        // The widget queues task completions. A series needs an occurrence action.
        guard !task.isRecurring, task.canChangeCompletion else { return .refused }
        guard var commands = try? await SubtreeCompletion.commands(completing: task, at: date, repository: repository),
            !commands.isEmpty
        else { return .notStored }
        commands[0] = .complete(task, at: date, id: commandID)
        do {
            try await repository.perform(commands[0])
        } catch is CommandError {
            return .refused
        } catch {
            return .notStored
        }
        // A subtask that cannot be stored stays open, as in the lists.
        for command in commands.dropFirst() {
            _ = try? await repository.perform(command)
        }
        return .stored
    }

    private func persistLedger() {
        ledger.prune(now: now())
        guard let ledgerFile else { return }
        ledger.save(to: ledgerFile)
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

    func contains(_ id: CommandID) -> Bool {
        entries.contains { $0.id == id }
    }

    mutating func record(_ id: CommandID, at date: Date) {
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

    func save(to file: URL) {
        guard let data = try? JSONEncoder().encode(self) else { return }
        try? FileManager.default.createDirectory(
            at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: file, options: .atomic)
    }
}
