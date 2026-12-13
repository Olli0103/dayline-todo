import Foundation
import OpenTodoFixtures
import OpenTodoModel
import Testing
@testable import OpenTodoRepository

@Suite("LiveRepository: Trash")
struct LiveTrashTests {
    private let deletedAt = Fixtures.referenceDate.addingTimeInterval(-86_400)

    private func seedProject(in server: FakeServer, deletedAt: Date? = nil, sectionDeleted: Bool = false) {
        server.write("project", "home", "name", .string("Home"), ts: 1)
        if let deletedAt {
            server.write("project", "home", "deleted_at", .number(deletedAt.timeIntervalSince1970 * 1_000), ts: 1)
        }
        server.write("section", "plans", "name", .string("Plans"), ts: 1)
        server.write("section", "plans", "project_id", .string("home"), ts: 1)
        if sectionDeleted {
            server.write("section", "plans", "deleted_at", .number(self.deletedAt.timeIntervalSince1970 * 1_000), ts: 1)
        }
    }

    private func seedTree(in server: FakeServer) {
        let older = deletedAt.addingTimeInterval(-60)
        for (id, parent, date): (TaskID, TaskID?, Date) in [
            ("parent", nil, deletedAt), ("child", "parent", deletedAt), ("old", "parent", older),
            ("grandchild", "child", deletedAt),
        ] {
            server.seed(
                TaskItem(
                    id: id, title: id.rawValue, deletedAt: date, projectID: "home", sectionID: "plans",
                    parentID: parent,
                    createdAt: older))
        }
    }

    @Test(arguments: StoreKind.allCases)
    func restoresOnlyTheDeletionCohortInOneBatch(kind: StoreKind) async throws {
        let h = try await Harness(kind)
        seedProject(in: h.server)
        seedTree(in: h.server)
        await h.repository.refresh()
        let trash = try #require(await firstValue(from: h.repository.trash()))
        #expect(trash.map(\.id) == [.task("child"), .task("grandchild"), .task("parent"), .task("old")])
        #expect(trash.allSatisfy { $0.canRestore && $0.projectName == "Home" })

        try await h.repository.restore(.task("parent"))
        let remaining = await firstValue(from: h.repository.trash())
        #expect(remaining?.map(\.id) == [.task("old")])
        let ops = try await h.outbox()
        #expect(ops.count == 3)
        #expect(ops.allSatisfy { $0.field == "deleted_at" && jsonValue($0.value) == .null })
        #expect(Set(ops.compactMap(\.commandID)).count == 1)
        #expect(try await h.task("grandchild")?.parentID == "child")
        #expect(try await h.task("child")?.sectionID == "plans")
        await h.repository.flush()
        #expect(h.server.entity("task", "child")?["deleted_at"] == .null)
        #expect(h.server.entity("task", "old")?["deleted_at"] != .null)
    }

    @Test(arguments: StoreKind.allCases)
    func fallsBackToInboxIfTheOriginalSectionIsGone(kind: StoreKind) async throws {
        let h = try await Harness(kind)
        seedProject(in: h.server, sectionDeleted: true)
        seedTree(in: h.server)
        await h.repository.refresh()
        try await h.repository.restore(.task("parent"))
        await h.repository.flush()

        #expect(h.server.entity("task", "child")?["project_id"] == .null)
        #expect(h.server.entity("task", "child")?["section_id"] == .null)
        #expect(h.server.entity("task", "child")?["parent_id"] == .string("parent"))
        #expect(h.server.entity("task", "old")?["project_id"] == .string("home"))
    }

    @Test(arguments: StoreKind.allCases)
    func restoresProjectAndItsHiddenTasks(kind: StoreKind) async throws {
        let h = try await Harness(kind)
        seedProject(in: h.server, deletedAt: deletedAt)
        h.server.seed(TaskItem(id: "hidden", title: "Hidden", projectID: "home", createdAt: deletedAt))
        await h.repository.refresh()
        #expect(await firstValue(from: h.repository.trash())?.map(\.id) == [.project("home")])
        #expect(await firstValue(from: h.repository.project("home")) == [])

        try await h.repository.restore(.project("home"))
        #expect(try await h.outbox().map(\.field) == ["deleted_at"])
        #expect(await firstValue(from: h.repository.project("home"))?.map(\.id) == ["hidden"])
        await h.repository.flush()
        #expect(h.server.entity("project", "home")?["deleted_at"] == .null)
    }

    @Test(arguments: StoreKind.allCases)
    func sharedRolesAndProjectCascade(kind: StoreKind) async throws {
        let h = try await Harness(kind)
        seedProject(in: h.server, deletedAt: deletedAt)
        seedTree(in: h.server)
        setRole("viewer", in: h.server)
        await h.repository.refresh()
        let rows = try #require(await firstValue(from: h.repository.trash()))
        #expect(rows.count == 5)
        #expect(rows.allSatisfy { !$0.canRestore })
        await #expect(throws: TrashRestoreError.forbidden) { try await h.repository.restore(.task("parent")) }
        await #expect(throws: TrashRestoreError.forbidden) { try await h.repository.restore(.project("home")) }
        #expect(try await h.outbox().isEmpty)

        setRole("admin", in: h.server)
        await h.repository.refresh()
        await #expect(throws: TrashRestoreError.forbidden) { try await h.repository.restore(.project("home")) }

        setRole("owner", in: h.server)
        await h.repository.refresh()
        try await h.repository.restore(.project("home"))
        await h.repository.flush()
        #expect(h.server.entity("project", "home")?["deleted_at"] == .null)
        // The tasks deleted with the shared project stay deleted: its deletion copied the
        // open ones into the owner's Inbox (issue #334).
        #expect(h.server.entity("task", "child")?["deleted_at"] != .null)
        #expect(h.server.entity("task", "old")?["deleted_at"] != .null)
    }

    @Test(arguments: StoreKind.allCases)
    func purgedTaskDisappearsAndCannotBeRestored(kind: StoreKind) async throws {
        let h = try await Harness(kind)
        seedProject(in: h.server)
        seedTree(in: h.server)
        await h.repository.refresh()
        let stream = h.repository.trash()
        #expect(await firstValue(from: stream)?.contains { $0.id == .task("old") } == true)

        h.server.purge("task", "old")
        await h.repository.refresh()
        let updated = await firstValue(from: stream) { !$0.contains { $0.id == .task("old") } }
        #expect(updated != nil)
        await #expect(throws: TrashRestoreError.unavailable) { try await h.repository.restore(.task("old")) }
        #expect(try await h.outbox().isEmpty)
    }

    @Test(arguments: StoreKind.allCases)
    func sharedFallbackCreatesOneInboxCopyAndKeepsTheOriginal(kind: StoreKind) async throws {
        let h = try await Harness(kind, userID: "u-me")
        seedProject(in: h.server, deletedAt: deletedAt)
        seedTree(in: h.server)
        setRole("editor", in: h.server)
        await h.repository.refresh()
        let rows = try #require(await firstValue(from: h.repository.trash()))
        #expect(rows.first { $0.id == .task("parent") }?.restoresCopy == true)
        #expect(rows.first { $0.id == .project("home") }?.canRestore == false)

        try await h.repository.restore(.task("parent"))
        let ops = try await h.outbox()
        let ids = Set(ops.map(\.entity.id))
        #expect(ids.count == 3)
        #expect(ids.isDisjoint(with: ["parent", "child", "grandchild", "old"]))
        try await h.repository.restore(.task("parent"))
        #expect(try await h.outbox() == ops)
        await h.repository.flush()
        #expect(h.server.entity("task", "parent")?["deleted_at"] != .null)
        let copies = ids.compactMap { h.server.entity("task", $0) }
        #expect(copies.count == 3)
        #expect(copies.allSatisfy { $0["project_id"] == .null && $0["deleted_at"] == .null })
        let parentID = try #require(ids.first { h.server.entity("task", $0)?["title"] == .string("parent") })
        #expect(copies.first { $0["title"] == .string("child") }?["parent_id"] == .string(parentID))
    }

    private func setRole(_ role: String, in server: FakeServer) {
        server.update { $0.memberships = [.object(["projectId": .string("home"), "role": .string(role)])] }
    }
}
