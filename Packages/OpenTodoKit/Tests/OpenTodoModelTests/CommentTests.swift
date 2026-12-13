import Foundation
import Testing
@testable import OpenTodoModel

private let t0 = Date(timeIntervalSince1970: 1_773_223_200)

private func comment(
    _ id: CommentID, task: TaskID = "t1", author: String = "account-b", parent: CommentID? = nil, minute: Double,
    deleted: Bool = false
) -> TaskComment {
    TaskComment(
        id: id, taskID: task, authorID: author, parentID: parent, body: id.rawValue,
        createdAt: t0.addingTimeInterval(minute * 60), deletedAt: deleted ? t0.addingTimeInterval(3_600) : nil)
}

/// Issue #159, T7: the thread order, the text rules and the comment commands.
@Suite("Comments")
struct CommentTests {
    @Test("Threads: top-level comments by creation time, every reply of a thread by creation time")
    func threadOrder() {
        let comments = [
            comment("b", minute: 2),
            comment("a", minute: 1),
            comment("a-reply-2", parent: "a", minute: 5),
            comment("a-reply-1", parent: "a", minute: 3),
            comment("reply-to-reply", parent: "a-reply-1", minute: 4),
            comment("b-reply", parent: "b", minute: 6),
        ]
        let threads = CommentThreads.order(comments)
        #expect(threads.map(\.root.id) == ["a", "b"])
        #expect(threads[0].replies.map(\.id) == ["a-reply-1", "reply-to-reply", "a-reply-2"])
        #expect(threads[1].replies.map(\.id) == ["b-reply"])
        #expect(threads[0].comments.map(\.id) == ["a", "a-reply-1", "reply-to-reply", "a-reply-2"])
    }

    @Test("A reply whose parent is unknown, on another task or part of a cycle starts its own thread")
    func ownThreads() {
        let comments = [
            comment("orphan", parent: "missing", minute: 1),
            comment("foreign-parent", task: "t2", minute: 0),
            comment("cross", parent: "foreign-parent", minute: 2),
            comment("loop-a", parent: "loop-b", minute: 3),
            comment("loop-b", parent: "loop-a", minute: 4),
        ]
        let threads = CommentThreads.order(comments.filter { $0.taskID == "t1" } + [comments[1]])
        #expect(threads.map(\.root.id) == ["foreign-parent", "orphan", "cross", "loop-a", "loop-b"])
        #expect(threads.allSatisfy { $0.replies.isEmpty })
    }

    @Test("Same creation time: by ID; no creation time sorts first")
    func ties() {
        var undated = comment("z", minute: 0)
        undated.createdAt = nil
        let threads = CommentThreads.order([comment("b", minute: 1), comment("a", minute: 1), undated])
        #expect(threads.map(\.root.id) == ["z", "a", "b"])
    }

    @Test("Deleted comments keep their place; a thread whose every comment is deleted is hidden")
    func deleted() {
        let threads = CommentThreads.order([
            comment("gone", minute: 1, deleted: true),
            comment("kept-root", minute: 2, deleted: true),
            comment("live-reply", parent: "kept-root", minute: 3),
            comment("gone-reply", parent: "gone", minute: 4, deleted: true),
        ])
        #expect(threads.map(\.root.id) == ["kept-root"])
        #expect(threads[0].root.isDeleted)
        #expect(
            CommentThreads.liveCount([comment("x", minute: 1), comment("y", minute: 2, deleted: true)]) == 1)
    }

    @Test("A body is trimmed; blank text and text over 64 KB give no comment")
    func text() {
        #expect(CommentText.body(from: "  Sounds good \n") == "Sounds good")
        #expect(CommentText.body(from: " \n\t ") == nil)
        #expect(CommentText.body(from: String(repeating: "a", count: 65_534)) != nil)
        #expect(CommentText.body(from: String(repeating: "a", count: 65_535)) == nil)
        // Escapes count as the server counts them: a quote is two bytes in JSON.
        #expect(CommentText.isTooLong(String(repeating: "\"", count: 32_768)))
        #expect(!CommentText.isTooLong(String(repeating: "ä", count: 32_000)))
    }

    @Test("addComment writes a top-level comment by the signed-in account; its inverse deletes it")
    func addCommand() throws {
        let task = TaskItem(id: "t1", title: "Plan", createdAt: t0)
        let command = try #require(
            Command.addComment(to: task, text: " Booked ", authorID: "account-a", at: t0, commentID: "c1", id: "cmd"))
        #expect(
            command
                == .addComment(
                    id: "cmd",
                    comment: TaskComment(id: "c1", taskID: "t1", authorID: "account-a", body: "Booked", createdAt: t0)))
        #expect(command.taskID == "t1" && command.commentID == "c1" && command.kind.isComment)
        #expect(command.inverse.kind == .deleteComment)
        #expect(Command.addComment(to: task, text: "  ", authorID: "account-a", at: t0) == nil)
        #expect(Command.addComment(to: task, text: "Hi", authorID: "", at: t0) == nil)
    }

    @Test("Applying: no second comment with one ID, no delete of a missing or deleted one; undo restores")
    func apply() throws {
        let added = TaskComment(id: "c1", taskID: "t1", authorID: "account-a", body: "Booked", createdAt: t0)
        let add = Command.addComment(id: "a", comment: added)
        let stored = try #require(try add.applyToComment(nil, at: t0))
        #expect(throws: CommandError.commentAlreadyExists("c1")) { try add.applyToComment(stored, at: t0) }
        let delete = Command.deleteComment(stored, id: "d")
        let deleted = try #require(try delete.applyToComment(stored, at: t0.addingTimeInterval(5)))
        #expect(deleted.deletedAt == t0.addingTimeInterval(5))
        #expect(throws: CommandError.commentNotFound("c1")) { try delete.applyToComment(deleted, at: t0) }
        #expect(throws: CommandError.commentNotFound("c1")) { try delete.applyToComment(nil, at: t0) }
        #expect(try delete.inverse.applyToComment(deleted, at: t0) == stored)
        // A command for another kind leaves comments alone.
        #expect(try Command.delete(id: "x", task: TaskItem(id: "t1", title: "Plan", createdAt: t0)).applyToComment(stored, at: t0) == nil)
    }

    @Test("Only the author deletes their own comment here; a guest's reply and a deleted comment are not offered")
    func deleting() {
        let own = TaskComment(id: "c1", taskID: "t1", authorID: "account-a", body: "x")
        #expect(own.canBeDeleted(by: "account-a"))
        #expect(!own.canBeDeleted(by: "account-b"))
        #expect(!own.canBeDeleted(by: nil))
        var guest = own
        guest.guestName = "Visitor"
        #expect(!guest.canBeDeleted(by: "account-a"))
        var gone = own
        gone.deletedAt = t0
        #expect(!gone.canBeDeleted(by: "account-a"))
    }

    @Test("Comments need a live task whose title is not encrypted")
    func commentable() throws {
        let task = TaskItem(id: "t1", title: "Plan", createdAt: t0)
        #expect(task.canBeCommented)
        var encrypted = task
        encrypted.title = "enc:v1:dGl0bGU"
        #expect(!encrypted.canBeCommented)
        let command = Command.addComment(
            id: "a", comment: TaskComment(id: "c1", taskID: "t1", authorID: "account-a", body: "Hi"))
        #expect(throws: CommandError.unsupported("t1", .encryptedValue)) { try command.apply(to: encrypted, at: t0) }
        var deleted = task
        deleted.deletedAt = t0
        #expect(!deleted.canBeCommented)
        #expect(throws: CommandError.taskNotFound("t1")) { try command.apply(to: deleted, at: t0) }
    }
}
