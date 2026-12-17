import Foundation
import OpenTodoFixtures
import OpenTodoModel
import Synchronization
import Testing
@testable import OpenTodoPersistence

/// ``LocalStore/read(_:)``: one consistent look at the store that changes nothing and does
/// not take the single writer.
@Suite("LocalStore: read")
struct StoreReadTests {
    private static let task = TaskItem(id: "t", title: "Synthetic", createdAt: Fixtures.referenceDate)

    @Test("A read sees what is committed and gives its value back", arguments: StoreKind.allCases)
    func readsCommittedState(kind: StoreKind) async throws {
        let store = try kind.make()
        #expect(try await store.read { try $0.task("t") } == nil)
        try await store.write { try $0.upsertTask(Self.task) }
        #expect(try await store.read { try $0.task("t")?.title } == "Synthetic")
    }

    @Test("What a read tries to write is never kept", arguments: StoreKind.allCases)
    func writesNothing(kind: StoreKind) async throws {
        let store = try kind.make()
        // SQLite refuses the write, the in-memory store drops it.
        try? await store.read { try $0.upsertTask(Self.task) }
        #expect(try await store.task("t") == nil)
        // The store still works afterwards.
        try await store.write { try $0.upsertTask(Self.task) }
        #expect(try await store.task("t") != nil)
    }

    @Test("An error of the body reaches the caller", arguments: StoreKind.allCases)
    func throwsTheBodysError(kind: StoreKind) async throws {
        struct Refused: Error {}
        let store = try kind.make()
        await #expect(throws: Refused.self) { try await store.read { _ in throw Refused() } }
    }

    @Test("A read of the database file does not wait for the writer")
    func notBlockedByAWriter() async throws {
        let store = try StoreKind.sqliteFile.make()
        let isWriting = Mutex(false)
        let mayCommit = DispatchSemaphore(value: 0)
        let write = Task {
            // The body blocks GRDB's writer queue, not a thread that Swift's tasks share.
            try await store.write { tx in
                try tx.upsertTask(Self.task)
                isWriting.withLock { $0 = true }
                // Bounded: a read that did wait would fail below instead of hanging the suite.
                _ = mayCommit.wait(timeout: .now() + 10)
            }
        }
        while !isWriting.withLock({ $0 }) { try await Task.sleep(for: .milliseconds(2)) }

        let seen = try await store.read { try $0.task("t") }
        #expect(seen == nil, "The change is not committed yet")
        mayCommit.signal()
        try await write.value
        #expect(try await store.read { try $0.task("t") } != nil)
    }
}
