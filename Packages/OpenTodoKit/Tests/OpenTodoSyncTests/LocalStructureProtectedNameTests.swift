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
            await #expect(throws: StructureError.notAllowed) {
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
        await #expect(throws: StructureError.notAllowed) {
            try await store.write { tx in
                try LocalStructure.refuseProtectedNames(
                    [FieldWrite(.project, "plain", "name", .string(Self.sealed), previous: .string("Home"))], in: tx)
            }
        }
    }
}
