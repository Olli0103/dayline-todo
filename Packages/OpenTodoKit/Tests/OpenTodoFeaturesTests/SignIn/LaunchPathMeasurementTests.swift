import Foundation
import GRDB
import OpenTodoAPI
import OpenTodoCredentials
import OpenTodoFixtures
import OpenTodoModel
@testable import OpenTodoPersistence
import OpenTodoRepository
import Synchronization
import Testing
@testable import OpenTodoFeatures

/// The account part of a launch on real files (audit R8): the account list, the Keychain
/// (a fake that counts its calls, never the device's), the clean-up of what earlier
/// sessions left behind, opening the account's database and reading its first list.
///
/// A small run in the normal suite checks the steps and the Keychain calls.
/// `DAYLINE_LAUNCH_MEASURE=1` uses the audit's large account and prints each step's p50
/// and p95 over many launches (docs/performance-launch-undo.md). The numbers are this
/// host's; the Keychain's are a fake's, so only its call counts carry over to a device.
/// Every file is synthetic and lives in a temporary folder.
@Suite("Launch path: account store, database and first list", .serialized)
struct LaunchPathMeasurementTests {
    fileprivate static let measures = ProcessInfo.processInfo.environment["DAYLINE_LAUNCH_MEASURE"] == "1"

    @Test("A launch with a stored account: one read of the list, the Keychain, no clean-up work")
    func cleanLaunch() async throws {
        let files = try await AccountFiles(workload: .current)
        defer { files.remove() }
        var launches: [Launch] = []
        for _ in 0..<Workload.current.rounds {
            launches.append(try await files.launch(on: try files.device()))
        }

        let launch = try #require(launches.first)
        // The manager's steps in order, then the client's own read of the credentials.
        #expect(launch.steps.map(\.0) == [.registry, .backupExclusion, .credentials, .cleanup, .credentials])
        // An Access-login account: the check reads both credentials, and the account's
        // client reads them again. The clean-up asks once which accounts have credentials.
        #expect(launch.keychain == .init(reads: 4, writes: 0, deletes: 0, lists: 1))
        #expect(launch.firstListTaskIDs.isSubset(of: files.taskIDs))
        #expect(!launch.firstListTaskIDs.isEmpty)
        report("clean launch", launches)
    }

    @Test("A launch that finds another account's credentials and data folder deletes them before the account opens")
    func launchWithLeftovers() async throws {
        let files = try await AccountFiles(workload: .current)
        defer { files.remove() }
        let leftovers = Self.measures ? Leftovers(folders: 3, avatars: 300) : Leftovers(folders: 1, avatars: 5)
        var launches: [Launch] = []
        for _ in 0..<Workload.current.rounds {
            let device = try files.device()
            let orphans = try files.leaveBehind(leftovers, on: device)
            let launch = try await files.launch(on: device)
            // Gone before the first window could show anything.
            for orphan in orphans {
                #expect(!FileManager.default.fileExists(atPath: orphan.folder.path))
                #expect(try files.keychain.credential(.openTodoToken, for: orphan.id) == nil)
            }
            // The first list is the stored account's, never one of the left-over accounts'.
            #expect(launch.firstListTaskIDs.isSubset(of: files.taskIDs))
            launches.append(launch)
        }

        let launch = try #require(launches.first)
        #expect(launch.keychain.deletes == leftovers.folders * CredentialKind.allCases.count)
        #expect(launch.keychain.writes == 0)
        report("launch with \(leftovers.folders) left-over accounts", launches)
    }

    @Test("A first launch without an account reads only the list")
    func launchWithoutAccount() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(
            "dayline-launch-empty-" + UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let keychain = CountingCredentialStore()
        var launches: [Launch] = []
        for _ in 0..<Workload.current.rounds {
            let log = StepLog()
            let start = ContinuousClock.now
            let manager = AccountManager(
                registry: LiveAccounts.registry(in: root), credentials: keychain, presenter: nil,
                transport: ScriptedTransport(), environment: testEnvironment,
                dataDirectory: root.appendingPathComponent("Accounts", isDirectory: true), launchSteps: log.steps)
            var launch = Launch(manager: ContinuousClock.now - start)
            #expect(manager.currentAccount == nil)
            launch.steps = log.take()
            launch.keychain = keychain.takeCalls()
            launches.append(launch)
        }
        #expect(launches.first?.keychain == .init(reads: 0, writes: 0, deletes: 0, lists: 1))
        report("first launch without an account", launches)
    }

    // MARK: - Report

    private func report(_ name: String, _ launches: [Launch]) {
        guard Self.measures else { return }
        func line(_ label: String, _ values: [Duration]) {
            print("PERF launch, \(name), \(label): \(Self.percentiles(values)) over \(values.count) launches")
        }
        for step in AccountLaunchStep.allCases {
            // The first time a step ran is the manager's; a second `credentials` is the client's.
            let first = launches.compactMap { launch in launch.steps.first { $0.0 == step }?.1 }
            if !first.isEmpty { line("manager \(step.rawValue)", first) }
        }
        line("manager total", launches.map(\.manager))
        if launches.contains(where: { $0.client > .zero }) {
            line("client credentials", launches.map(\.client))
            line("open database", launches.map(\.openDatabase))
            line("first Today list", launches.map(\.firstList))
            print("PERF launch, \(name), first Today list: \(launches.first?.firstListTaskIDs.count ?? 0) tasks")
        }
        if let calls = launches.first?.keychain {
            print(
                "PERF launch, \(name), Keychain calls per launch: \(calls.reads) reads, \(calls.lists) lists, "
                    + "\(calls.deletes) deletes, \(calls.writes) writes")
        }
    }

    /// p50 and p95, nearest rank.
    private static func percentiles(_ values: [Duration]) -> String {
        let sorted = values.map { Double($0.components.attoseconds) / 1e15 + Double($0.components.seconds) * 1e3 }
            .sorted()
        guard !sorted.isEmpty else { return "no values" }
        func rank(_ p: Double) -> Double { sorted[max(0, Int((p * Double(sorted.count)).rounded(.up)) - 1)] }
        return String(format: "p50 %.3f ms, p95 %.3f ms, max %.3f ms", rank(0.5), rank(0.95), sorted.last ?? 0)
    }
}

// MARK: - Synthetic files

/// The account's tasks and the number of launches: the audit's large account, or a small one.
private struct Workload {
    var open: Int
    var subtasksPerOpen: Int
    var completed: Int
    var rounds: Int

    static let current =
        LaunchPathMeasurementTests.measures
        ? Workload(open: 1_000, subtasksPerOpen: 3, completed: 35_000, rounds: 30)
        : Workload(open: 20, subtasksPerOpen: 3, completed: 200, rounds: 2)
}

/// What one launch took, step by step.
private struct Launch {
    var steps: [(AccountLaunchStep, Duration)] = []
    var manager: Duration = .zero
    var client: Duration = .zero
    var openDatabase: Duration = .zero
    var firstList: Duration = .zero
    var keychain = CountingCredentialStore.Calls()
    var firstListTaskIDs: Set<TaskID> = []
}

/// What a launch can find left over: data folders and credentials of accounts that are not
/// on the list (a sign-out whose deletion was cut short, a late write after it).
private struct Leftovers {
    var folders: Int
    /// Cached profile pictures in each folder (`Avatars/`), 4 KB each.
    var avatars: Int
}

/// One stored account on disk, as the app keeps it: the account list, the account's
/// database in `Accounts/<ID>/`, and its credentials in a fake Keychain. Written once into
/// `template` and closed; every launch gets a copy of its own (``device()``), as a new
/// process finds the files, so that no launch opens a database that another is still
/// closing.
private struct AccountFiles {
    let root: URL
    let keychain = CountingCredentialStore()
    let transport = ScriptedTransport()
    let taskIDs: Set<TaskID>

    private var template: URL { root.appendingPathComponent("template", isDirectory: true) }

    init(workload: Workload) async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(
            "dayline-launch-" + UUID().uuidString, isDirectory: true)
        let template = root.appendingPathComponent("template", isDirectory: true)
        let setup = AccountManager(
            registry: LiveAccounts.registry(in: template), credentials: keychain, presenter: nil,
            transport: transport, environment: testEnvironment, dataDirectory: Self.dataDirectory(in: template))
        let (account, problem) = setup.store(signInResult())
        try #require(problem == nil)
        let url = try #require(setup.databaseURL(for: account.id))
        let tasks = Self.tasks(workload)
        taskIDs = Set(tasks.map(\.id))
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let pool = try DatabasePool(path: url.path)
        do {
            let store = try SQLiteLocalStore(writer: pool, faultInjector: nil)
            for chunk in stride(from: 0, to: tasks.count, by: 1_000) {
                let slice = tasks[chunk..<min(chunk + 1_000, tasks.count)]
                try await store.write { tx in
                    for task in slice { try tx.upsertTask(task) }
                }
            }
        }
        // Closed, as at the end of the process that wrote it.
        try pool.close()
        _ = keychain.takeCalls()
    }

    private static func dataDirectory(in folder: URL) -> URL {
        folder.appendingPathComponent("Accounts", isDirectory: true)
    }

    /// A copy of the template (APFS clones it): the account's files as a launch finds them.
    func device() throws -> URL {
        let device = root.appendingPathComponent("device-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.copyItem(at: template, to: device)
        return device
    }

    /// Open tasks due around today (Today shows them), three subtasks each, and completed
    /// tasks; every tenth with a 4 KB note. Invented text.
    private static func tasks(_ workload: Workload) -> [TaskItem] {
        let calendar = Calendar.current
        let now = Date()
        let today = CalendarDay(now, in: calendar)
        let note = String(repeating: "synthetic note. ", count: 256)
        var tasks: [TaskItem] = []
        for index in 0..<workload.open {
            let id = TaskID("open-\(index)")
            tasks.append(
                TaskItem(
                    id: id, title: "Synthetic open task \(index)", notes: index.isMultiple(of: 10) ? note : nil,
                    due: .allDay(today.adding(days: index % 7 - 3)), createdAt: now))
            for sub in 0..<workload.subtasksPerOpen {
                tasks.append(
                    TaskItem(
                        id: TaskID("open-\(index)-sub-\(sub)"), title: "Synthetic subtask \(sub)", parentID: id,
                        createdAt: now))
            }
        }
        for index in 0..<workload.completed {
            tasks.append(
                TaskItem(
                    id: TaskID("done-\(index)"), title: "Synthetic completed task \(index)",
                    notes: index.isMultiple(of: 10) ? note : nil,
                    completedAt: now.addingTimeInterval(-Double(index) * 60), createdAt: now))
        }
        return tasks
    }

    /// One launch on `device`: the account store (``AccountManager``, its steps recorded),
    /// the account's client, its database opened on a queue of its own as the app does
    /// (``LiveAccounts/openInBackground(databaseAt:client:userID:)``), and Today's first
    /// rows.
    func launch(on device: URL) async throws -> Launch {
        let log = StepLog()
        _ = keychain.takeCalls()
        var start = ContinuousClock.now
        let manager = AccountManager(
            registry: LiveAccounts.registry(in: device), credentials: keychain, presenter: nil, transport: transport,
            environment: testEnvironment, dataDirectory: Self.dataDirectory(in: device), launchSteps: log.steps)
        var launch = Launch(manager: ContinuousClock.now - start)
        let account = try #require(manager.currentAccount)

        start = ContinuousClock.now
        let client = try #require(manager.client(for: account, transport: transport))
        launch.client = ContinuousClock.now - start

        start = ContinuousClock.now
        let url = try #require(manager.databaseURL(for: account.id))
        let opened = try await LiveAccounts.openInBackground(
            databaseAt: url, client: client, userID: account.account.userID)
        launch.openDatabase = ContinuousClock.now - start

        start = ContinuousClock.now
        var rows = opened.repository.todayRows().makeAsyncIterator()
        let first = try #require(await rows.next())
        launch.firstList = ContinuousClock.now - start
        launch.firstListTaskIDs = Set(first.all.map(\.id))
        launch.steps = log.take()
        launch.keychain = keychain.takeCalls()
        return launch
    }

    /// Leaves data folders and credentials of accounts that are not on `device`'s list.
    func leaveBehind(_ leftovers: Leftovers, on device: URL) throws -> [(id: AccountID, folder: URL)] {
        let fileManager = FileManager.default
        let avatar = Data(repeating: 0xA5, count: 4 * 1_024)
        return try (0..<leftovers.folders).map { _ in
            let id = AccountID.generate()
            let folder = AccountDataFolder(
                url: Self.dataDirectory(in: device).appendingPathComponent(id.rawValue, isDirectory: true))
            try fileManager.createDirectory(at: folder.avatars, withIntermediateDirectories: true)
            let database = folder.database.path
            try Data(repeating: 0x5A, count: 4 * 1_024 * 1_024).write(to: URL(fileURLWithPath: database))
            try Data(repeating: 0x5B, count: 1_024 * 1_024).write(to: URL(fileURLWithPath: database + "-wal"))
            try Data(repeating: 0x5C, count: 32 * 1_024).write(to: URL(fileURLWithPath: database + "-shm"))
            for index in 0..<leftovers.avatars {
                try avatar.write(to: folder.avatars.appendingPathComponent("avatar-\(index).png"))
            }
            for kind in CredentialKind.allCases {
                try keychain.setCredential(StoredCredential(value: "ot_left-over-not-real"), kind, for: id)
            }
            return (id, folder.url)
        }
    }

    func remove() {
        try? FileManager.default.removeItem(at: root)
    }
}

/// The durations ``AccountLaunchSteps`` recorded, in order.
private final class StepLog: Sendable {
    private let entries = Mutex<[(AccountLaunchStep, Duration)]>([])

    var steps: AccountLaunchSteps {
        AccountLaunchSteps { [self] step, duration in entries.withLock { $0.append((step, duration)) } }
    }

    func take() -> [(AccountLaunchStep, Duration)] {
        entries.withLock { entries in
            defer { entries = [] }
            return entries
        }
    }
}

/// A fake Keychain that counts its calls: an ``InMemoryCredentialStore`` underneath.
final class CountingCredentialStore: CredentialStore {
    struct Calls: Hashable, Sendable {
        var reads = 0
        var writes = 0
        var deletes = 0
        var lists = 0
    }

    private let store = InMemoryCredentialStore()
    private let calls = Mutex(Calls())

    /// The calls since the last time they were taken.
    func takeCalls() -> Calls {
        calls.withLock { calls in
            defer { calls = Calls() }
            return calls
        }
    }

    func credential(_ kind: CredentialKind, for account: AccountID) throws(CredentialStoreError) -> StoredCredential? {
        calls.withLock { $0.reads += 1 }
        return try store.credential(kind, for: account)
    }

    func setCredential(
        _ credential: StoredCredential, _ kind: CredentialKind, for account: AccountID
    ) throws(CredentialStoreError) {
        calls.withLock { $0.writes += 1 }
        try store.setCredential(credential, kind, for: account)
    }

    func removeCredential(_ kind: CredentialKind, for account: AccountID) throws(CredentialStoreError) {
        calls.withLock { $0.deletes += 1 }
        try store.removeCredential(kind, for: account)
    }

    func accountsWithCredentials() throws(CredentialStoreError) -> Set<AccountID> {
        calls.withLock { $0.lists += 1 }
        return try store.accountsWithCredentials()
    }
}
