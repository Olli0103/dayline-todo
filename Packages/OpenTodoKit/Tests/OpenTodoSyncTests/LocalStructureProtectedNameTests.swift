import Foundation
import OpenTodoModel
import Testing

@testable import OpenTodoPersistence
@testable import OpenTodoSync

/// Issue #32: ``LocalStructure/apply(_:commandID:now:in:)``, which every structure change,
/// undo and redo passes, refuses a write that would change a protected name inside the write
/// transaction, in both stores, and queues none of the change's other writes.
@Suite("LocalStructure: protected names")
struct LocalStructureProtectedNameTests {
    static let sealed = "enc:v2:c2VhbGVk"
    private static let now = Date(timeIntervalSince1970: 1_773_223_200)

    enum Kind: String, CaseIterable, Sendable {
        case inMemory, sqlite
    }

    @Test("When sign-in releases an edit, its name must still be writable on the server")
    func releasedAfterSignIn() async throws {
        let server = FakeSyncServer()
        let device = Device("opentodo-apple:device-a")
        server.write("project", "p", "name", .string("Home"), ts: 1)
        #expect(await device.engine(server).sync().outcome == .completed)
        let command = CommandID.generate()
        try await device.store.write { tx in
            let edits = [
                FieldWrite(.project, "p", "name", .string("House"), previous: .string("Home")),
                FieldWrite(.project, "p", "color", .string("#ef4444"), previous: nil),
            ]
            try LocalStructure.apply(edits, commandID: command, now: Self.now, in: tx)
        }
        server.update { $0.faults = [.failure(.accessExpired)] }
        #expect(await device.engine(server).sync().outcome == .stopped(.accessExpired))
        server.write("project", "p", "name", .string(Self.sealed), ts: 5)
        let afterSignIn = device.engine(server)
        #expect(await afterSignIn.sync().outcome == .completed)
        #expect(await afterSignIn.sync().outcome == .completed)
        #expect(server.values("project", "p")["name"] == .string(Self.sealed))
        #expect(server.values("project", "p")["color"] == nil)
        #expect(try await device.store.read { try $0.project("p")?.color } == nil)
        #expect(server.applied == 0)
        let changes = try await device.store.write { try RefusedStructureChanges.changes(in: $0) }
        let change = try #require(changes.first)
        #expect(change.name == "House")
        #expect(change.color == "#ef4444")
        #expect(!change.canCorrect(with: .personal))
    }

    /// Rows as an older store or a migration holds them: stored, without registers.
    private func store(_ kind: Kind) async throws -> any LocalStore {
        let store: any LocalStore =
            switch kind {
            case .inMemory: InMemoryLocalStore(deviceID: "opentodo-apple:test-device")
            case .sqlite: try SQLiteLocalStore.inMemory()
            }
        try await store.write { tx in
            try tx.upsertProject(Project(id: "sealed", name: Self.sealed, position: 1))
            try tx.upsertProject(Project(id: "plain", name: "Home", position: 2))
            try tx.upsertSection(ProjectSection(id: "sealed", name: Self.sealed, projectID: "plain", position: 1))
            try tx.upsertLabel(TaskLabel(id: "sealed", name: Self.sealed, position: 1))
        }
        return store
    }

    @Test("A server restore replays protected names byte for byte and creates no refusal", arguments: Kind.allCases)
    func protectedReplay(kind: Kind) async throws {
        let store = try await store(kind)
        let value = try JSONEncoder().encode(Self.sealed)
        let plan = try await store.write { tx in
            _ = try tx.recordFieldRegister(
                FieldRegister(entity: .label("sealed"), field: "name", value: value, ts: 5, device: "web-device"))
            try tx.resetForNewGeneration("restored", now: Self.now)
            return try ExchangePlan.prepare(in: tx, opLimit: 500, byteLimit: .max, timeZone: .gmt, now: Self.now)
        }
        try #require(plan.sent.count == 1)
        #expect(plan.sent[0].value == value)
        #expect(plan.sent[0].ts == 5)
        #expect(plan.sent[0].device == "web-device")
        #expect(try await store.write { try RefusedStructureChanges.changes(in: $0) }.isEmpty)
    }

    @Test("Only the original account offers its offline name after a restart")
    func accountChange() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let first = directory.appendingPathComponent("a.sqlite")
        let second = directory.appendingPathComponent("b.sqlite")
        let command = CommandID.generate()
        // Same project and command identifiers on purpose. Only A receives the encrypted name.
        for file in [first, second] {
            let store = try SQLiteLocalStore(fileURL: file)
            let isFirst = file == first
            let plan = try await store.write { tx in
                try tx.upsertProject(Project(id: "p", name: "Home"))
                let rename = FieldWrite(
                    .project, "p", "name", .string(isFirst ? "House" : "Flat"), previous: .string("Home"))
                try LocalStructure.apply([rename], commandID: command, now: Self.now, in: tx)
                if isFirst {
                    _ = try tx.recordFieldRegister(
                        FieldRegister(
                            entity: .project("p"), field: "name", value: JSONEncoder().encode(Self.sealed),
                            ts: 5, device: "web-device"))
                }
                return try ExchangePlan.prepare(in: tx, opLimit: 500, byteLimit: .max, timeZone: .gmt, now: Self.now)
            }
            if isFirst {
                #expect(plan.sent.isEmpty)
            } else {
                let expected = try JSONEncoder().encode("Flat")
                #expect(plan.sent.map(\.value) == [expected])
                let notices = try await store.write { try RefusedStructureChanges.changes(in: $0) }
                #expect(notices.isEmpty)
            }
        }
        let reopened = try SQLiteLocalStore(fileURL: first)
        let notices = try await reopened.write { try RefusedStructureChanges.changes(in: $0) }
        #expect(notices.map(\.name) == ["House"])
        #expect(notices.map(\.currentName) == [Self.sealed])
        #expect(try await reopened.pendingOps(.all, limit: nil).isEmpty)
    }

    @Test("An upload boundary cannot split a stopped rename from its colour", arguments: Kind.allCases)
    func protectedBatchBoundary(kind: Kind) async throws {
        let store = try await store(kind)
        let plan = try await store.write { tx in
            let edits = [
                FieldWrite(.project, "plain", "name", .string("House"), previous: .string("Home")),
                FieldWrite(.project, "plain", "color", .string("#ef4444"), previous: nil),
            ]
            try LocalStructure.apply(edits, commandID: .generate(), now: Self.now, in: tx)
            _ = try tx.recordFieldRegister(
                FieldRegister(
                    entity: .project("plain"), field: "name", value: JSONEncoder().encode(Self.sealed),
                    ts: 5, device: "web-device"))
            return try ExchangePlan.prepare(in: tx, opLimit: 500, byteLimit: 1, timeZone: .gmt, now: Self.now)
        }
        #expect(plan.sent.isEmpty)
        #expect(try await store.pendingOps(.all, limit: nil).isEmpty)
        let changes = try await store.write { try RefusedStructureChanges.changes(in: $0) }
        #expect(changes.first?.color == "#ef4444")
    }

    @Test("An offline rename cannot hide the server's protected name from a later edit", arguments: Kind.allCases)
    func protectedRegisterBehindLocalEdit(kind: Kind) async throws {
        let store = try await store(kind)
        let edit = FieldWrite(.project, "plain", "name", .string("House"), previous: .string("Home"))
        try await store.write { tx in
            try LocalStructure.apply([edit], commandID: .generate(), now: Self.now, in: tx)
            // A pull brings an older server register. The more recent local op still wins on screen.
            _ = try tx.recordFieldRegister(
                FieldRegister(
                    entity: .project("plain"), field: "name", value: JSONEncoder().encode(Self.sealed),
                    ts: 5, device: "web-device"))
            _ = try ExchangeApplier.materialize([.project("plain")], purged: [], in: tx)
        }
        #expect(try await store.read { try $0.project("plain")?.name } == "House")
        let before = try await store.pendingOps(.all, limit: nil)
        try #require(before.count == 1)
        await #expect(throws: StructureError.protectedName) {
            try await store.write { tx in
                let rename = FieldWrite(.project, "plain", "name", .string("Flat"), previous: .string("House"))
                try LocalStructure.apply([rename], commandID: .generate(), now: Self.now, in: tx)
            }
        }
        #expect(try await store.pendingOps(.all, limit: nil) == before)
        #expect(try await store.read { try $0.project("plain")?.name } == "House")
    }

    @Test("A queued rename stays available to copy when a pull brings a protected name", arguments: Kind.allCases)
    func protectedBeforeUpload(kind: Kind) async throws {
        let store = try await store(kind)
        let command = CommandID.generate()
        let plan = try await store.write { tx in
            let edit = FieldWrite(.project, "plain", "name", .string("House"), previous: .string("Home"))
            try LocalStructure.apply([edit], commandID: command, now: Self.now, in: tx)
            let color = FieldWrite(.project, "plain", "color", .string("#ef4444"), previous: nil)
            try LocalStructure.apply([color], commandID: .generate(), now: Self.now, in: tx)
            _ = try tx.recordFieldRegister(
                FieldRegister(
                    entity: .project("plain"), field: "name", value: JSONEncoder().encode(Self.sealed),
                    ts: 5, device: "web-device"))
            return try ExchangePlan.prepare(in: tx, opLimit: 500, byteLimit: .max, timeZone: .gmt, now: Self.now)
        }
        #expect(plan.sent.map(\.field) == ["color"])
        #expect(plan.request.ops.map(\.field) == ["color"])
        #expect(try await store.read { try $0.project("plain")?.name } == Self.sealed)
        let changes = try await store.write { try RefusedStructureChanges.changes(in: $0) }
        let change = try #require(changes.first)
        #expect(change.id == command)
        #expect(change.name == "House")
        #expect(change.currentName == Self.sealed)
        #expect(change.reason == "protected_name")
        let next = try await store.write { tx in
            try tx.acknowledgeOps(plan.sent.map(\.id))
            try tx.retryFailedOps()
            return try ExchangePlan.prepare(in: tx, opLimit: 500, byteLimit: .max, timeZone: .gmt, now: Self.now)
        }
        #expect(next.sent.isEmpty)
    }

    @Test(
        "A stored encrypted name refuses the whole change; the stored value again and ordinary names pass",
        arguments: Kind.allCases)
    func refuses(kind: Kind) async throws {
        let store = try await store(kind)
        for entity in [StructureEntity.project, .section, .label] {
            let writes = [
                FieldWrite(.project, "plain", "color", .string("#ef4444"), previous: nil),
                FieldWrite(entity, "sealed", "name", .string("Work"), previous: .string("Work")),
            ]
            await #expect(throws: StructureError.protectedName) {
                try await store.write { tx in
                    try LocalStructure.apply(writes, commandID: .generate(), now: Self.now, in: tx)
                }
            }
        }
        #expect(try await store.pendingOps(.all, limit: nil).isEmpty)

        try await store.write { tx in
            try LocalStructure.refuseProtectedNames(
                [
                    FieldWrite(.project, "sealed", "name", .string(Self.sealed), previous: .string("Work")),
                    FieldWrite(.label, "sealed", "color", .string("#ef4444"), previous: nil),
                    FieldWrite(.project, "plain", "name", .string("House"), previous: .string("Home")),
                    FieldWrite(.section, "new", "name", .string("Next"), previous: nil),
                ], in: tx)
        }
        await #expect(throws: StructureError.protectedName) {
            try await store.write { tx in
                try LocalStructure.refuseProtectedNames(
                    [FieldWrite(.project, "plain", "name", .string(Self.sealed), previous: .string("Home"))], in: tx)
            }
        }
    }
}
