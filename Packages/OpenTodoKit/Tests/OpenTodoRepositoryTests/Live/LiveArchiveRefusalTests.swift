import OpenTodoAPI
import OpenTodoModel
import Testing
@testable import OpenTodoRepository

/// Archiving a project with its sub-projects when the server refuses all or part of it:
/// `archived` is optional in the sync log, so a project the server never had a value for
/// must still go back to active (issue #418).
@Suite("LiveRepository: refused archive and restore")
struct LiveArchiveRefusalTests {
    /// What the server stores for `archived` before the change.
    enum Stored: String, CaseIterable, Sendable, CustomTestStringConvertible {
        case absent
        case value
        var testDescription: String { rawValue }
    }

    private func archiveHarness(_ kind: StoreKind, _ stored: Stored, archived: Bool = false) async throws -> Harness {
        let h = try await Harness(kind)
        for (id, parent) in [("work", JSONValue.null), ("report", .string("work")), ("travel", .string("work"))] {
            h.server.write("project", id, "name", .string(id.capitalized), ts: 1)
            h.server.write("project", id, "position", .number(1_000), ts: 1)
            h.server.write("project", id, "parent_id", parent, ts: 1)
            if stored == .value { h.server.write("project", id, "archived", .bool(archived), ts: 1) }
        }
        await h.repository.refresh()
        return h
    }

    private func archivedProjects(_ h: Harness) async throws -> [String] {
        try await h.store.write { tx in try tx.liveProjects() }.filter(\.isArchived).map(\.id.rawValue).sorted()
    }

    @Test("A refused archive leaves every project active", arguments: StoreKind.allCases, Stored.allCases)
    func refusedArchive(kind: StoreKind, stored: Stored) async throws {
        let h = try await archiveHarness(kind, stored)
        h.server.update { $0.refuse = { $0.field == "archived" ? "forbidden" : nil } }
        let id = try await h.repository.perform(StructureCommand(.archiveProject("work")))
        #expect(try await archivedProjects(h) == ["report", "travel", "work"], "Shown at once")

        await h.repository.flush()

        #expect(try await archivedProjects(h) == [])
        #expect(try await h.outbox().isEmpty)
        #expect(try await h.repository.commandSyncStateSnapshot(id) == .rejected(reason: "forbidden"))
    }

    @Test("A partly refused archive keeps the accepted projects archived and the refused one active",
          arguments: StoreKind.allCases, Stored.allCases)
    func partlyRefusedArchive(kind: StoreKind, stored: Stored) async throws {
        let h = try await archiveHarness(kind, stored)
        h.server.update { $0.refuse = { $0.entityId == "report" ? "forbidden" : nil } }
        let id = try await h.repository.perform(StructureCommand(.archiveProject("work")))
        await h.repository.flush()
        #expect(try await archivedProjects(h) == ["travel", "work"])

        // Undo restores what was archived.
        _ = try await h.repository.undo(id)
        await h.repository.flush()
        #expect(try await archivedProjects(h) == [])
        #expect(h.server.entity("project", "work")?["archived"] == .bool(false))
        #expect(h.server.entity("project", "travel")?["archived"] == .bool(false))
        #expect(try await h.outbox().isEmpty)
    }

    @Test("A refused restore leaves the project archived", arguments: StoreKind.allCases)
    func refusedRestore(kind: StoreKind) async throws {
        let h = try await archiveHarness(kind, .value, archived: true)
        h.server.update { $0.refuse = { $0.field == "archived" ? "forbidden" : nil } }
        try await h.repository.perform(StructureCommand(.unarchiveProject("work")))
        #expect(try await archivedProjects(h) == ["report", "travel"])
        await h.repository.flush()
        #expect(try await archivedProjects(h) == ["report", "travel", "work"])
        #expect(try await h.outbox().isEmpty)
    }

    @Test("An archive still queued survives the refusal of another change to the project", arguments: StoreKind.allCases)
    func queuedArchiveStays(kind: StoreKind) async throws {
        let h = try await archiveHarness(kind, .absent)
        // The archive can't be stored yet; the rename is refused for good.
        h.server.update {
            $0.refuse = { $0.field == "archived" ? "rate_limited" : $0.field == "name" ? "forbidden" : nil }
        }
        try await h.repository.perform(StructureCommand(.editProject("work", name: "Office", color: nil)))
        try await h.repository.perform(StructureCommand(.archiveProject("work")))
        await h.repository.flush()
        #expect(try await archivedProjects(h) == ["report", "travel", "work"])
        #expect(Set(try await h.outbox().map(\.field)) == ["archived"])
    }
}
