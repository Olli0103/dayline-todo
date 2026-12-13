import Foundation
import GRDB
import OpenTodoFixtures
import OpenTodoModel
import Testing
@testable import OpenTodoPersistence

/// The store additions the sync engine needs (WP-30): registers of one entity, the
/// engine's metadata and restamping ops, on every store; and migration v3.
@Suite("LocalStore: sync engine support")
struct SyncSupportTests {
    let now = Fixtures.referenceDate

    @Test("Registers of one entity, sorted by field", arguments: StoreKind.allCases)
    func registersOfEntity(kind: StoreKind) async throws {
        let store = try kind.make()
        try await store.write { tx in
            for (entity, field) in [(EntityRef.task("a"), "title"), (.task("a"), "due"), (.task("b"), "title")] {
                try tx.writeFieldRegister(
                    FieldRegister(entity: entity, field: field, value: json("1"), ts: 1, device: "d"))
            }
        }
        let fields = try await store.write { tx in try tx.fieldRegisters(of: .task("a")).map(\.field) }
        #expect(fields == ["due", "title"])
        #expect(try await store.write { tx in try tx.fieldRegisters(of: .task("none")) }.isEmpty)
    }

    @Test("Sync metadata is stored, replaced and removed in the transaction", arguments: StoreKind.allCases)
    func metadata(kind: StoreKind) async throws {
        let store = try kind.make()
        #expect(try await store.write { tx in try tx.syncMetadata("k") } == nil)
        try await store.write { tx in try tx.setSyncMetadata(json("1"), for: "k") }
        try await store.write { tx in try tx.setSyncMetadata(json("2"), for: "k") }
        #expect(try await store.write { tx in try tx.syncMetadata("k") } == json("2"))

        // Rolled back with the rest of a failed transaction.
        struct Failure: Error {}
        await #expect(throws: Failure.self) {
            try await store.write { tx in
                try tx.setSyncMetadata(json("3"), for: "k")
                throw Failure()
            }
        }
        #expect(try await store.write { tx in try tx.syncMetadata("k") } == json("2"))

        try await store.write { tx in try tx.setSyncMetadata(nil, for: "k") }
        #expect(try await store.write { tx in try tx.syncMetadata("k") } == nil)
    }

    @Test(
        "Restamping changes the clock of the given ops only, keeping their IDs and order", arguments: StoreKind.allCases
    )
    func restamp(kind: StoreKind) async throws {
        let store = try kind.make()
        let ops = [
            LocalOp(entity: .task("a"), field: "title", value: json("\"A\"")),
            LocalOp(entity: .task("a"), field: "priority", value: json("2")),
        ]
        let enqueued = try await store.applyLocalChange(LocalChange(commandID: "c1", ops: ops, now: now))
        try await store.write { tx in try tx.setTimestamp(42, ofOps: [enqueued[0].id]) }
        let stored = try await store.pendingOps(.all, limit: nil)
        #expect(stored.map(\.id) == enqueued.map(\.id))
        #expect(stored.map(\.ts) == [42, enqueued[1].ts])
    }

    @Test("A version 2 database is migrated to version 3 and keeps its data")
    func migrationFromV1() async throws {
        let url = try TemporaryDatabase.makeURL()
        let queue = try DatabaseQueue(path: url.path)
        try SQLiteSchema.migrator(deviceID: { "opentodo-apple:v2-device" }).migrate(queue, upTo: "v2")
        try await queue.write { db in
            try db.execute(sql: "UPDATE sync_state SET cursor = 12")
        }
        try queue.close()

        let store = try SQLiteLocalStore(fileURL: url)

        #expect(try await store.appliedMigrations() == SQLiteLocalStore.knownMigrations)
        #expect(try await store.syncCheckpoint().deviceID == "opentodo-apple:v2-device")
        #expect(try await store.syncCheckpoint().cursor == 12)
        try await store.write { tx in try tx.setSyncMetadata(json("true"), for: "first_copy_complete") }
        #expect(try await store.write { tx in try tx.syncMetadata("first_copy_complete") } == json("true"))
    }
}
