import Foundation
import OpenTodoFixtures
import OpenTodoModel
@testable import OpenTodoPersistence

/// Every store implementation the shared suites run against.
enum StoreKind: String, CaseIterable, Sendable, CustomStringConvertible {
    case inMemory
    case sqliteInMemory
    case sqliteFile

    var description: String { rawValue }

    func make(faults: FaultSwitch = FaultSwitch()) throws -> any LocalStore {
        let injector: @Sendable (WriteStep) throws -> Void = { try faults.check($0) }
        switch self {
        case .inMemory:
            return InMemoryLocalStore(deviceID: "test-device", faultInjector: injector)
        case .sqliteInMemory:
            return try SQLiteLocalStore.inMemory(faultInjector: injector)
        case .sqliteFile:
            return try SQLiteLocalStore(fileURL: TemporaryDatabase.makeURL(), faultInjector: injector)
        }
    }
}

enum TemporaryDatabase {
    /// A fresh database file path in a new temporary directory.
    static func makeURL() throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("OpenTodoPersistenceTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory.appendingPathComponent("store.sqlite")
    }
}

/// The error thrown at a simulated crash.
struct SimulatedCrash: Error, Equatable {
    var step: WriteStep
}

/// Makes the store fail at one ``WriteStep`` until cleared.
final class FaultSwitch: @unchecked Sendable {
    private let lock = NSLock()
    private var failingStep: WriteStep?

    func fail(at step: WriteStep?) {
        lock.withLock { failingStep = step }
    }

    func check(_ step: WriteStep) throws {
        let failing = lock.withLock { failingStep }
        if failing == step { throw SimulatedCrash(step: step) }
    }
}

/// Raw JSON from a literal.
func json(_ text: String) -> Data {
    Data(text.utf8)
}

/// Writes the fixture sample into `store` as server data.
func seed(_ store: any LocalStore, _ data: FixtureDataset) async throws {
    try await store.write { tx in
        for project in data.projects { try tx.upsertProject(project) }
        for task in data.tasks { try tx.upsertTask(task) }
        for section in data.sections { try tx.upsertSection(section) }
        for label in data.labels { try tx.upsertLabel(label) }
        for place in data.places { try tx.upsertPlace(place) }
        for reminder in data.reminders { try tx.upsertReminder(reminder) }
    }
}

/// The first value from `stream` that satisfies `predicate`, or `nil` after `timeout`.
func value<Element: Sendable>(
    from stream: AsyncStream<Element>,
    timeout: Duration = .seconds(5),
    where predicate: @escaping @Sendable (Element) -> Bool = { _ in true }
) async -> Element? {
    await withTaskGroup(of: Element?.self) { group in
        group.addTask {
            for await element in stream where predicate(element) { return element }
            return nil
        }
        group.addTask {
            try? await Task.sleep(for: timeout)
            return nil
        }
        let result = await group.next() ?? nil
        group.cancelAll()
        return result
    }
}

typealias T = Fixtures.SampleTask

extension Fixtures.SampleTask {
    var en: TaskID { id(.english) }
    var de: TaskID { id(.german) }
}

/// Everything observable about a store, for "nothing changed" comparisons.
struct StoreDump: Equatable {
    var tasks: [TaskItem]
    var projects: [Project]
    var ops: [PendingOp]
    var registers: [FieldRegister]
    var checkpoint: SyncCheckpoint
    var drafts: [Draft]

    init(_ store: any LocalStore, taskIDs: [TaskID]) async throws {
        var tasks: [TaskItem] = []
        for id in taskIDs {
            if let task = try await store.task(id) { tasks.append(task) }
        }
        self.tasks = tasks
        projects = try await store.projectsSnapshot()
        ops = try await store.pendingOps(.all, limit: nil)
        registers = try await store.fieldRegisters()
        checkpoint = try await store.syncCheckpoint()
        drafts = try await store.drafts()
    }
}
