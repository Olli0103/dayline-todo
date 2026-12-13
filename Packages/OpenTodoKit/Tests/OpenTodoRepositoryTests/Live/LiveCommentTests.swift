import Foundation
import OpenTodoAPI
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoPersistence
import Testing

@testable import OpenTodoRepository

/// Issue #159, T7: comments are written through the outbox with the fields and the
/// authorship upstream defines (docs/sync.md v1.15.0, "Comments"), and read back from the
/// store, against an in-memory OpenTodo server.
@Suite("LiveRepository: comments")
struct LiveCommentTests {
    private static let account = "account-a"

    /// A harness with one synced task, `t1`, written by another device.
    private func harness(_ kind: StoreKind) async throws -> Harness {
        let server = FakeServer()
        server.seed(TaskItem(id: "t1", title: "Plan the trip", createdAt: Fixtures.referenceDate))
        let harness = try await Harness(kind, server: server)
        await harness.repository.refresh()
        return harness
    }

    private func task(_ harness: Harness) async throws -> TaskItem {
        try #require(try await harness.task("t1"))
    }

    @Test("A new comment is shown at once and sent with task, author, body and the rest of a new comment", arguments: StoreKind.allCases)
    func add(_ kind: StoreKind) async throws {
        let h = try await harness(kind)
        let command = try #require(
            Command.addComment(
                to: try await task(h), text: "Booked the rooms", authorID: Self.account, at: h.clock.now,
                commentID: "c1"))
        try await h.repository.perform(command)

        let shown = await firstValue(from: h.repository.comments(of: "t1")) { !$0.isEmpty }
        #expect(shown?.map(\.body) == ["Booked the rooms"])
        #expect(shown?.first?.authorID == Self.account)

        let fields = try await h.outbox().map(\.field)
        #expect(
            fields == ["task_id", "author_id", "body", "parent_id", "mentions", "created_at", "edited_at", "deleted_at"])
        #expect(try await h.outbox().allSatisfy { $0.entity == .comment("c1") })

        await h.repository.flush()
        let stored = try #require(h.server.entity("comment", "c1"))
        #expect(stored["task_id"] == .string("t1"))
        #expect(stored["author_id"] == .string(Self.account))
        #expect(stored["body"] == .string("Booked the rooms"))
        #expect(stored["parent_id"] == .null)
        #expect(stored["mentions"] == .array([]))
        #expect(stored["created_at"] == .number(milliseconds(h.clock.now)))
        #expect(stored["edited_at"] == .null && stored["deleted_at"] == .null)
        #expect(try await h.outbox().isEmpty)
        // The task itself is not written.
        #expect(!h.server.sentOps.contains { $0.entity == "task" })
    }

    @Test("Deleting a sent comment writes deleted_at; undo writes deleted_at null only", arguments: StoreKind.allCases)
    func deleteAndUndo(_ kind: StoreKind) async throws {
        let h = try await harness(kind)
        let add = try #require(
            Command.addComment(to: try await task(h), text: "Typo", authorID: Self.account, at: h.clock.now, commentID: "c1"))
        try await h.repository.perform(add)
        await h.repository.flush()
        let comment = try #require(try await h.store.commentsSnapshot(of: "t1").first)

        h.clock.advance(by: 30)
        let deleteID = try await h.repository.perform(.deleteComment(comment))
        #expect(try await h.store.commentsSnapshot(of: "t1").first?.isDeleted == true)
        await h.repository.flush()
        #expect(h.server.entity("comment", "c1")?["deleted_at"] == .number(milliseconds(h.clock.now)))

        try await h.repository.undo(deleteID)
        #expect(try await h.store.commentsSnapshot(of: "t1").first?.isDeleted == false)
        #expect(try await h.outbox().map(\.field) == ["deleted_at"])
        await h.repository.flush()
        #expect(h.server.entity("comment", "c1")?["deleted_at"] == .null)
        #expect(h.server.entity("comment", "c1")?["body"] == .string("Typo"))
    }

    @Test("Undoing a comment that was not sent yet drops its ops", arguments: StoreKind.allCases)
    func undoUnsent(_ kind: StoreKind) async throws {
        let h = try await harness(kind)
        let add = try #require(
            Command.addComment(to: try await task(h), text: "Oops", authorID: Self.account, at: h.clock.now))
        let id = try await h.repository.perform(add)
        try await h.repository.undo(id)
        #expect(try await h.outbox().isEmpty)
        #expect(CommentThreads.order(try await h.store.commentsSnapshot(of: "t1")).isEmpty)
        await h.repository.flush()
        #expect(h.server.entity("comment", add.commentID!.rawValue) == nil)
    }

    @Test("Others' comments arrive with sync; one the server refuses disappears", arguments: StoreKind.allCases)
    func pulledAndRefused(_ kind: StoreKind) async throws {
        let h = try await harness(kind)
        for (field, value) in [
            ("task_id", JSONValue.string("t1")), ("author_id", .string("account-b")), ("body", .string("Ready?")),
            ("created_at", .number(1_773_000_000_000)),
        ] {
            h.server.write("comment", "theirs", field, value, ts: 5)
        }
        await h.repository.refresh()
        #expect(try await h.store.commentsSnapshot(of: "t1").map(\.id) == ["theirs"])

        // "author_id must equal the submitting account": here the server refuses every
        // comment, as for an account that may not read the task.
        h.server.update { $0.refuse = { op in op.entity == "comment" ? "forbidden" : nil } }
        let add = try #require(
            Command.addComment(to: try await task(h), text: "Mine", authorID: Self.account, at: h.clock.now, commentID: "c1"))
        let commandID = try await h.repository.perform(add)
        #expect(try await h.store.commentsSnapshot(of: "t1").count == 2)
        await h.repository.flush()
        #expect(try await h.store.commentsSnapshot(of: "t1").map(\.id) == ["theirs"])
        #expect(try await h.repository.commandSyncStateSnapshot(commandID) == .rejected(reason: "forbidden"))
    }

    @Test("A comment on a deleted, missing or encrypted task is refused before anything is written", arguments: StoreKind.allCases)
    func refusedLocally(_ kind: StoreKind) async throws {
        let h = try await harness(kind)
        let ghost = TaskItem(id: "ghost", title: "Not here", createdAt: h.clock.now)
        let onGhost = try #require(Command.addComment(to: ghost, text: "Hi", authorID: Self.account, at: h.clock.now))
        await #expect(throws: CommandError.taskNotFound("ghost")) { try await h.repository.perform(onGhost) }

        h.server.write("t1", "title", .string("enc:v1:dGl0bGU"), ts: 9)
        await h.repository.refresh()
        let encrypted = try await task(h)
        let onEncrypted = Command.addComment(
            id: .generate(), comment: TaskComment(taskID: encrypted.id, authorID: Self.account, body: "Hi"))
        await #expect(throws: CommandError.unsupported("t1", .encryptedValue)) {
            try await h.repository.perform(onEncrypted)
        }
        #expect(try await h.outbox().isEmpty)
    }
}

/// Unix milliseconds, as the wire carries times.
private func milliseconds(_ date: Date) -> Double {
    (date.timeIntervalSince1970 * 1_000).rounded()
}
