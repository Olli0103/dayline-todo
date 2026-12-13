import Foundation
import GRDB
import OpenTodoFixtures
import OpenTodoModel
import Synchronization
import Testing
@testable import OpenTodoPersistence
@testable import OpenTodoSync

struct SQLiteOutboxPagingTests {
    @Test("SQLite prepares bounded pages, including interleaved ops, invalid IDs and a retry")
    func boundedPages() async throws {
        let scans = Mutex(0)
        var configuration = Configuration()
        configuration.prepareDatabase { db in
            db.trace { event in
                guard case let .statement(statement) = event else { return }
                if statement.sql == "SELECT * FROM pending_ops WHERE status = 'pending' ORDER BY sequence" {
                    scans.withLock { $0 += 1 }
                }
            }
        }
        let queue = try DatabaseQueue(configuration: configuration)
        let store = try SQLiteLocalStore(writer: queue, faultInjector: nil)
        let entities = ["bad id", "a", "b", "c", "a", "bad id", "b"] + (0..<80).map { "tail-\($0)" }
        let ops = try await enqueue(entities, in: store)
        let first = try await prepare(store, limit: 3)
        #expect(first.sent.map(\.id) == [ops[1].id, ops[4].id])
        #expect(first.unsendable.count == 2)

        let retry = try await prepare(store, limit: 3)
        #expect(retry.request.ops == first.request.ops)
        #expect(retry.unsendable.isEmpty)
        #expect(retry.sent.map(\.attempts) == [1, 1])

        try await store.write { try $0.acknowledgeOps(first.sent.map(\.id)) }
        let second = try await prepare(store, limit: 3)
        #expect(second.sent.map(\.id) == [ops[2].id, ops[3].id, ops[6].id])
        #expect(try await store.pendingOps(.sendable, limit: nil).count == 83)
        // The assertion above inspects the full queue once. Preparing pages should never do so.
        #expect(scans.withLock { $0 } == 1)
    }

    @Test("A large SQLite entity spans pages; a byte-limited first entity leaves other entities queued")
    func oversizedEntity() async throws {
        let store = try SQLiteLocalStore.inMemory()
        let ops = try await enqueue(["huge", "other"] + Array(repeating: "huge", count: 1_003), in: store)
        let first = try await prepare(store, limit: 500)
        #expect(first.sent.map(\.id) == [ops[0].id] + ops[2..<1_001].map(\.id))
        try await store.write { try $0.acknowledgeOps(first.sent.map(\.id)) }

        // The small budget sends one op at a time, beginning with the earliest remaining entity.
        let second = try await prepare(store, limit: 500, bytes: 280)
        #expect(second.sent.map(\.id) == [ops[1].id])
        try await store.write { try $0.acknowledgeOps(second.sent.map(\.id)) }
        let third = try await prepare(store, limit: 500, bytes: 280)
        #expect(third.sent.map(\.id) == [ops[1_001].id])
    }

    private func enqueue(_ ids: [String], in store: SQLiteLocalStore) async throws -> [PendingOp] {
        let ops = ids.map { LocalOp(entity: .task(TaskID($0)), field: "title", value: JSONCoding.encode("Synthetic")) }
        return try await store.write { try $0.enqueue(ops, commandID: nil, now: Fixtures.referenceDate) }
    }

    private func prepare(_ store: SQLiteLocalStore, limit: Int, bytes: Int = 2_000_000) async throws -> ExchangePlan {
        try await store.write {
            try ExchangePlan.prepare(
                in: $0, opLimit: limit, byteLimit: bytes, timeZone: Fixtures.referenceCalendar.timeZone,
                now: Fixtures.referenceDate)
        }
    }
}
