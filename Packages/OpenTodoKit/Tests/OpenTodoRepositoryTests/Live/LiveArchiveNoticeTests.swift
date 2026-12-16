import OpenTodoAPI
import OpenTodoFeatures
import OpenTodoModel
import OpenTodoPersistence
import Testing
@testable import OpenTodoRepository

/// Archive and restore (issue #418) together with the notices of refused changes (issue
/// #26): what the notice lists, and what Undo takes back before and after it is gone.
@Suite("LiveRepository: notices of a refused archive")
struct LiveArchiveNoticeTests {
    /// How the notice of the refusal went before Undo.
    enum Notice: String, CaseIterable, Sendable, CustomTestStringConvertible {
        case shown
        case dismissed
        /// A later refusal for the same project took its place.
        case superseded
        var testDescription: String { rawValue }
    }

    private func archiveHarness(_ kind: StoreKind, archived: Bool? = nil) async throws -> Harness {
        let h = try await Harness(kind)
        for (id, parent) in [("work", JSONValue.null), ("report", .string("work")), ("travel", .string("work"))] {
            h.server.write("project", id, "name", .string(id.capitalized), ts: 1)
            h.server.write("project", id, "position", .number(1_000), ts: 1)
            h.server.write("project", id, "parent_id", parent, ts: 1)
            if let archived { h.server.write("project", id, "archived", .bool(archived), ts: 1) }
        }
        await h.repository.refresh()
        return h
    }

    private func archivedProjects(_ h: Harness) async throws -> [String] {
        try await h.store.write { tx in try tx.liveProjects() }.filter(\.isArchived).map(\.id.rawValue).sorted()
    }

    private func sentArchiveOps(_ h: Harness) -> [String] {
        h.server.syncCalls.flatMap(\.ops).filter { $0.field == "archived" }
            .map { "\($0.entityId) \($0.value == .bool(true))" }.sorted()
    }

    @Test("The notice of a partly refused archive names every refused project and what was refused",
          arguments: StoreKind.allCases)
    func partialNotice(kind: StoreKind) async throws {
        let h = try await archiveHarness(kind)
        h.server.update { $0.refuse = { $0.entityId == "work" ? nil : "forbidden" } }
        let id = try await h.repository.perform(StructureCommand(.archiveProject("work")))
        await h.repository.flush()

        let changes = try #require(await firstValue(from: h.repository.refusedStructureChanges()) { !$0.isEmpty })
        #expect(changes.count == 1, "One notice for the command")
        let change = try #require(changes.first)
        #expect(change.id == id)
        #expect(change.kind == .project)
        #expect(change.archived == true)
        #expect(Set([change.currentName] + change.otherNames) == ["Report", "Travel"], "Work was archived")
        #expect(change.reason == "forbidden")
        #expect(!change.canCorrect(with: .personal), "There is no value to enter again")
    }

    @Test("The notice of a refused restore says so", arguments: StoreKind.allCases)
    func restoreNotice(kind: StoreKind) async throws {
        let h = try await archiveHarness(kind, archived: true)
        h.server.update { $0.refuse = { _ in "forbidden" } }
        try await h.repository.perform(StructureCommand(.unarchiveProject("work")))
        await h.repository.flush()
        let change = try #require(await firstValue(from: h.repository.refusedStructureChanges()) { !$0.isEmpty }?.first)
        #expect(change.archived == false)
        #expect(change.currentName == "Work")
        #expect(change.otherNames.isEmpty)
        #expect(try await archivedProjects(h) == ["report", "travel", "work"])
    }

    @Test("Undo of a partly refused archive restores the accepted projects only, whatever became of the notice",
          arguments: StoreKind.allCases, Notice.allCases)
    func undoPartial(kind: StoreKind, notice: Notice) async throws {
        let h = try await archiveHarness(kind)
        h.server.update { $0.refuse = { $0.entityId == "report" ? "forbidden" : nil } }
        let id = try await h.repository.perform(StructureCommand(.archiveProject("work")))
        await h.repository.flush()
        #expect(try await archivedProjects(h) == ["travel", "work"])
        switch notice {
        case .shown: break
        case .dismissed:
            await h.repository.dismissRefusedStructureChange(id)
            let stored = try await h.store.write { tx in try tx.syncMetadata("refused_structure_changes") }
            #expect(stored == nil)
        case .superseded:
            try await h.repository.perform(StructureCommand(.editProject("report", name: "Summary", color: nil)))
            await h.repository.flush()
            let listed = await firstValue(from: h.repository.refusedStructureChanges()) { $0.first?.id != id }
            #expect(listed?.map(\.name) == ["Summary"])
        }

        let undone = try await h.repository.undo(id)
        #expect(try await archivedProjects(h) == [])
        await h.repository.flush()
        #expect(try await h.outbox().isEmpty)
        #expect(h.server.entity("project", "work")?["archived"] == .bool(false))
        #expect(h.server.entity("project", "travel")?["archived"] == .bool(false))
        #expect(sentArchiveOps(h) == ["report true", "travel false", "travel true", "work false", "work true"],
                "The refused project is not written again")

        // Redo archives the same projects again, still without the refused one.
        _ = try await h.repository.undo(undone)
        await h.repository.flush()
        #expect(try await archivedProjects(h) == ["travel", "work"])
        #expect(sentArchiveOps(h).filter { $0.hasPrefix("report") } == ["report true"])
    }

    @Test("Undo of a wholly refused archive sends nothing, also after the notice was dismissed",
          arguments: StoreKind.allCases, [false, true])
    func undoWhole(kind: StoreKind, dismissed: Bool) async throws {
        let h = try await archiveHarness(kind)
        h.server.update { $0.refuse = { _ in "forbidden" } }
        let id = try await h.repository.perform(StructureCommand(.archiveProject("work")))
        await h.repository.flush()
        if dismissed { await h.repository.dismissRefusedStructureChange(id) }
        await #expect(throws: CommandError.alreadyUndone(id)) { _ = try await h.repository.undo(id) }
        #expect(try await archivedProjects(h) == [])
        #expect(try await h.outbox().isEmpty)
    }

    @Test("The window's notice, its dismissal and the visible Undo work together", arguments: StoreKind.allCases)
    @MainActor
    func window(kind: StoreKind) async throws {
        let h = try await archiveHarness(kind)
        h.server.update { $0.refuse = { $0.entityId == "report" ? "forbidden" : nil } }
        let undo = UndoCoordinator(repository: h.repository, sleep: { _ in try await Task.sleep(for: .seconds(600)) })
        let structure = StructureModel(repository: h.repository, undo: undo)
        let status = StatusModel(repository: h.repository)
        let work = Project(id: "work", name: "Work", position: 1_000)

        #expect(await structure.archiveProject(work) == nil)
        await h.repository.flush()
        let change = try #require(await firstValue(from: h.repository.refusedStructureChanges()) { !$0.isEmpty }?.first)
        #expect(!structure.canCorrect(change))
        #expect(undo.latestUndo?.action == .projectArchived(name: "Work"), "Undo stays on offer")

        await status.dismissRefusedStructureChange(change)
        #expect(await firstValue(from: h.repository.refusedStructureChanges()) == [])
        await undo.undo()
        #expect(undo.failure == nil)
        #expect(undo.latestUndo == nil)
        #expect(try await archivedProjects(h) == [])
        await h.repository.flush()
        #expect(h.server.entity("project", "work")?["archived"] == .bool(false))
    }
}
