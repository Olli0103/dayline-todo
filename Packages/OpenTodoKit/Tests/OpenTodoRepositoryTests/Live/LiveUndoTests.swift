import Foundation
import OpenTodoAPI
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoPersistence
import Testing
@testable import OpenTodoRepository

@Suite("LiveRepository: undo")
struct LiveUndoTests {
    @Test("Undo before sync cancels the unsent ops; nothing reaches the server", arguments: StoreKind.allCases)
    func undoBeforeSync(kind: StoreKind) async throws {
        let h = try await Harness(kind)
        let (id, commandID) = try await h.create("Typo")

        let undoID = try await h.repository.undo(commandID)

        #expect(undoID != commandID.inverse)
        #expect(try await h.outbox().isEmpty)
        #expect(try await h.task(id)?.isDeleted == true)
        #expect(try await h.store.inboxSnapshot().isEmpty)
        await h.repository.flush()
        #expect(h.server.syncCalls.isEmpty)

        // Redo sends the change as new ops.
        try await h.repository.undo(undoID)
        #expect(try await h.task(id)?.isDeleted == false)
        await h.repository.flush()
        #expect(h.server.task(id)?["title"] == .string("Typo"))
        #expect(h.server.task(id)?["deleted_at"] == .null)
    }

    @Test("Undo after sync enqueues the inverse with fresh op IDs", arguments: StoreKind.allCases)
    func undoAfterSync(kind: StoreKind) async throws {
        let original = TaskItem(id: "task-1", title: "Water plants", createdAt: Fixtures.referenceDate)
        let h = try await Harness(kind, tasks: [original])
        h.server.seed(original)
        let complete = Command.complete(original, at: h.clock.now)
        try await h.repository.perform(complete)
        await h.repository.flush()
        #expect(h.server.task("task-1")?["completed_at"] == .number(1_773_223_200_000))
        let sentOpIDs = Set(h.server.syncCalls.flatMap(\.ops).map(\.id))

        let undoID = try await h.repository.undo(complete.id)

        let inverseOps = try await h.store.pendingOps(.command(undoID), limit: nil)
        #expect(inverseOps.map(\.field) == ["completed_at", "completed_by"])
        #expect(inverseOps.first.flatMap { jsonValue($0.value) } == .null)
        #expect(inverseOps.allSatisfy { !sentOpIDs.contains($0.id.rawValue) })
        #expect(try await h.task("task-1")?.isCompleted == false)
        #expect(try await h.task("task-1")?.syncState == .notSynced)

        await h.repository.flush()
        #expect(h.server.task("task-1")?["completed_at"] == .null)
        #expect(try await h.task("task-1")?.syncState == .synced)
        await #expect(throws: CommandError.alreadyUndone(complete.id)) {
            try await h.repository.undo(complete.id)
        }
    }

    @Test("Undo of a change that may have been sent enqueues the inverse instead of cancelling")
    func undoAfterUnansweredSend() async throws {
        let h = try await Harness(retry: .never)
        h.server.update { $0.dropSyncResponses = 1 }
        let (id, commandID) = try await h.create("Maybe sent")
        await h.repository.flush()
        #expect(h.server.taskIDs == [id.rawValue])

        let undoID = try await h.repository.undo(commandID)

        #expect(try await h.store.pendingOps(.command(commandID), limit: nil).count == 12)
        #expect(try await h.store.pendingOps(.command(undoID), limit: nil).map(\.field) == ["deleted_at"])
        await h.repository.flush()
        #expect(h.server.task(id)?["deleted_at"] == .number(1_773_223_200_000))
        #expect(h.server.taskIDs == [id.rawValue])
    }

    @Test("Undo does not cancel ops that a later edit of the same field depends on")
    func undoWithLaterEdit() async throws {
        let original = TaskItem(id: "task-1", title: "A", createdAt: Fixtures.referenceDate)
        let h = try await Harness(tasks: [original])
        h.server.seed(original)
        var b = original
        b.title = "B"
        let first = try #require(Command.update(original, to: b))
        try await h.repository.perform(first)
        var c = b
        c.title = "C"
        try await h.repository.perform(try #require(Command.update(b, to: c)))

        let undoID = try await h.repository.undo(first.id)

        #expect(try await h.store.pendingOps(.command(first.id), limit: nil).count == 1)
        #expect(try await h.store.pendingOps(.command(undoID), limit: nil).count == 1)
        #expect(try await h.task("task-1")?.title == "A")
        await h.repository.flush()
        #expect(h.server.task("task-1")?["title"] == .string("A"))
    }

    @Test("Unknown commands cannot be undone")
    func unknownCommand() async throws {
        let h = try await Harness()
        await #expect(throws: CommandError.unknownCommand("nope")) {
            try await h.repository.undo("nope")
        }
    }
}
