import Foundation
import OpenTodoAPI
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoPersistence
import Testing
@testable import OpenTodoRepository

@Suite("LiveRepository: commands")
struct LiveCommandTests {
    @Test("A command writes the row and enqueues its field ops in one transaction", arguments: StoreKind.allCases)
    func applyLocally(kind: StoreKind) async throws {
        let h = try await Harness(kind)
        let inbox = h.repository.inbox()
        let (id, commandID) = try await h.create("Buy oat milk")

        let stored = try #require(try await h.task(id))
        #expect(stored.title == "Buy oat milk")
        #expect(stored.syncState == .notSynced)
        let shown = await firstValue(from: inbox) { $0.contains { $0.id == id } }
        #expect(shown?.first?.syncState == .notSynced)

        let ops = try await h.store.pendingOps(.command(commandID), limit: nil)
        #expect(
            ops.map(\.field) == [
                "title", "description", "due", "priority", "labels", "project_id", "section_id", "parent_id",
                "position", "created_at", "completed_at", "deleted_at",
            ])
        #expect(Set(ops.map(\.id)).count == ops.count)
        #expect(ops.allSatisfy { $0.id.rawValue != commandID.rawValue && $0.entity == .task(id) })
        #expect(Set(ops.map(\.ts)).count == 1)
        let device = try await h.store.syncCheckpoint().deviceID
        #expect(ops.allSatisfy { $0.device == device })
        #expect(h.server.syncCalls.isEmpty)
    }

    @Test("Each command maps to the op-schema fields and wire values")
    func mapping() async throws {
        let h = try await Harness()
        let project = ProjectID("project-1")
        let (id, _) = try await h.create("Draft", due: .floating(CalendarDay(year: 2026, month: 3, day: 12), hour: 9))
        let created = try #require(try await h.task(id))

        func ops(_ command: Command) async throws -> [String: JSONValue] {
            try await h.repository.perform(command)
            let ops = try await h.store.pendingOps(.command(command.id), limit: nil)
            return Dictionary(uniqueKeysWithValues: ops.map { ($0.field, jsonValue($0.value) ?? .null) })
        }

        let completedAt = Fixtures.referenceDate.addingTimeInterval(60)
        // `completed_by` "written in the same batch as `completed_at` … null when unknown".
        #expect(
            try await ops(.complete(created, at: completedAt))
                == ["completed_at": .number(1_773_223_260_000), "completed_by": .null])
        let completed = try #require(try await h.task(id))
        #expect(
            try await ops(try #require(Command.uncomplete(completed))) == ["completed_at": .null, "completed_by": .null])

        var edited = try #require(try await h.task(id))
        edited.title = "Final"
        edited.notes = nil
        edited.priority = 1
        edited.labelIDs = ["label-1"]
        let before = try #require(try await h.task(id))
        var withNote = before
        withNote.notes = "Two litres"
        _ = try await ops(try #require(Command.update(before, to: withNote)))
        let update = try #require(Command.update(withNote, to: edited))
        #expect(
            try await ops(update) == [
                "title": .string("Final"), "description": .string(""), "priority": .number(1),
                "labels": .array([.string("label-1")]),
            ])

        let current = try #require(try await h.task(id))
        let move = try #require(Command.move(current, to: TaskPlacement(projectID: project)))
        #expect(
            try await ops(move) == ["project_id": .string("project-1"), "section_id": .null, "parent_id": .null])
        // Leaving the project for the Inbox while keeping its workspace (issue #196): the
        // placement's `workspace_id` goes in the same batch; the undo writes the old value.
        let inProject = try #require(try await h.task(id))
        let toInbox = Command.move(
            id: .generate(), taskID: id, from: inProject.placement,
            to: TaskPlacement(workspace: WorkspaceAssignment("ws-work")))
        #expect(
            try await ops(toInbox) == [
                "project_id": .null, "section_id": .null, "parent_id": .null, "workspace_id": .string("ws-work"),
            ])
        #expect(try await h.task(id)?.workspaceID == "ws-work")
        let back = Command.move(
            id: .generate(), taskID: id, from: TaskPlacement(workspace: WorkspaceAssignment("ws-work")),
            to: TaskPlacement(projectID: project, workspace: WorkspaceAssignment(nil)))
        #expect(
            try await ops(back) == [
                "project_id": .string("project-1"), "section_id": .null, "parent_id": .null, "workspace_id": .null,
            ])
        #expect(try await h.task(id)?.workspaceID == nil)
        // A drop into a section (issue #336): `section_id`, `parent_id` and `position` in one
        // batch ("Moving between sections/parents writes section_id/parent_id and position in
        // one batch with one timestamp"); the undo writes the old position back.
        let inSection = try #require(try await h.task(id))
        let drop = try #require(
            Command.move(
                inSection, to: TaskPlacement(projectID: project, sectionID: "section-1", position: 2_500)))
        #expect(
            try await ops(drop) == [
                "project_id": .string("project-1"), "section_id": .string("section-1"), "parent_id": .null,
                "position": .number(2_500),
            ])
        let dropOps = try await h.store.pendingOps(.command(drop.id), limit: nil)
        #expect(Set(dropOps.map(\.ts)).count == 1)
        #expect(try await h.task(id)?.position == 2_500)
        #expect(try await ops(drop.inverse.withID(.generate()))["position"] == .number(inSection.position))
        #expect(try await h.task(id)?.position == inSection.position)

        let toDelete = try #require(try await h.task(id))
        #expect(try await ops(.delete(toDelete)) == ["deleted_at": .number(1_773_223_200_000)])

        let createOps = try await h.store.pendingOps(.entity(.task(id)), limit: nil).filter { $0.field == "due" }
        #expect(
            createOps.first.flatMap { jsonValue($0.value) }
                == .object(["date": .string("2026-03-12"), "time": .string("09:00")]))
    }

    @Test("Performing the same command twice applies it once")
    func duplicateCommand() async throws {
        let h = try await Harness()
        let task = TaskItem(id: "task-1", title: "Once", createdAt: h.clock.now)
        let command = Command.create(id: "command-1", task: task)
        #expect(try await h.repository.perform(command) == "command-1")
        #expect(try await h.repository.perform(command) == "command-1")
        #expect(try await h.store.pendingOps(.command("command-1"), limit: nil).count == 12)
    }

    @Test("A command that does not fit the state throws and changes nothing")
    func invalidCommand() async throws {
        let h = try await Harness()
        let missing = TaskItem(id: "missing", title: "Gone", createdAt: h.clock.now)
        await #expect(throws: CommandError.taskNotFound("missing")) {
            try await h.repository.perform(.complete(missing, at: h.clock.now))
        }
        #expect(try await h.outbox().isEmpty)
    }
}
