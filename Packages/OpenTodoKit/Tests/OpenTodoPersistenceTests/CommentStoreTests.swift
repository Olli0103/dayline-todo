import Foundation
import GRDB
import OpenTodoModel
import Testing

@testable import OpenTodoPersistence

/// Comments (issue #159, T7): stored rows in both stores, and migration v12, which fills
/// them from the registers earlier versions kept.
@Suite("Local store: comments")
struct CommentStoreTests {
    private static let created = Date(timeIntervalSince1970: 1_773_000_000)

    private static func comment(
        _ id: CommentID, task: TaskID = "t1", author: String = "account-b", body: String = "Looks good",
        parent: CommentID? = nil, minute: Double = 0, deleted: Bool = false
    ) -> TaskComment {
        TaskComment(
            id: id, taskID: task, authorID: author, parentID: parent, body: body,
            createdAt: created.addingTimeInterval(minute * 60),
            deletedAt: deleted ? created.addingTimeInterval(3_600) : nil)
    }

    @Test(
        "Comments are stored with their tombstones, listed per task by creation time, and purged",
        arguments: StoreKind.allCases)
    func storedAndListed(_ kind: StoreKind) async throws {
        let store = try kind.make()
        let first = Self.comment("c-first", minute: 1)
        let reply = Self.comment("c-reply", author: "account-a", body: "Thanks", parent: "c-first", minute: 2)
        let deleted = Self.comment("c-deleted", minute: 0, deleted: true)
        let other = Self.comment("c-other", task: "t2", minute: 0)
        let stream = store.observeComments(of: "t1")
        var iterator = stream.makeAsyncIterator()
        #expect(await iterator.next() == [])

        try await store.write { tx in
            for comment in [reply, first, deleted, other] { try tx.upsertComment(comment) }
        }
        #expect(try await store.commentsSnapshot(of: "t1").map(\.id) == ["c-deleted", "c-first", "c-reply"])
        #expect(try await store.commentsSnapshot(of: "t1")[2] == reply)
        #expect(try await store.commentsSnapshot(of: "t2") == [other])
        #expect(await iterator.next()?.count == 3)

        let afterPurge = try await store.write { tx in
            try tx.purge(.comment("c-first"))
            return (try tx.comment("c-first"), try tx.comment("c-reply"))
        }
        #expect(afterPurge.0 == nil)
        #expect(afterPurge.1 == reply)
        #expect(try await store.commentsSnapshot(of: "t1").map(\.id) == ["c-deleted", "c-reply"])
    }

    @Test("A task's author is recorded, replaced and forgotten with the task", arguments: StoreKind.allCases)
    func taskAuthors(_ kind: StoreKind) async throws {
        let store = try kind.make()
        let authors = try await store.write { tx in
            let before = try tx.taskAuthor("t1")
            try tx.setTaskAuthor("t1", "account-a")
            try tx.setTaskAuthor("t1", "account-b")
            let replaced = try tx.taskAuthor("t1")
            try tx.purge(.task("t1"))
            return [before, replaced, try tx.taskAuthor("t1")]
        }
        #expect(authors == [nil, "account-b", nil])
    }

    @Test("A version 10 database is migrated to v12; comments come from the registers and the outbox")
    func migrationV12() async throws {
        let url = try TemporaryDatabase.makeURL()
        let queue = try DatabaseQueue(path: url.path)
        try SQLiteSchema.migrator(deviceID: { "opentodo-apple:v10-device" }).migrate(queue, upTo: "v10")
        try await queue.write { db in
            let registers: [(String, String, String)] = [
                ("pulled", "task_id", #""t1""#),
                ("pulled", "author_id", #""account-b""#),
                ("pulled", "body", #""Pulled before v12""#),
                ("pulled", "parent_id", "null"),
                ("pulled", "mentions", "[]"),
                ("pulled", "created_at", "1773000000000"),
                ("pulled", "edited_at", "1773000100000"),
                ("pulled", "deleted_at", "null"),
                ("guest", "task_id", #""t1""#),
                ("guest", "author_id", #""account-a""#),
                ("guest", "body", #""From the task page""#),
                ("guest", "guest_name", #""Visitor""#),
                ("guest", "created_at", "1773000200000"),
                ("gone", "task_id", #""t1""#),
                ("gone", "author_id", #""account-b""#),
                ("gone", "body", #""Removed""#),
                ("gone", "created_at", "1772000000000"),
                ("gone", "deleted_at", "1773000300000"),
                // No task: no row until it arrives.
                ("orphan", "body", #""Half a comment""#),
                ("orphan", "author_id", #""account-b""#),
            ]
            for (id, field, value) in registers {
                try db.execute(
                    sql: """
                        INSERT INTO field_registers (entity, entity_id, field, value, ts, device)
                        VALUES ('comment', ?, ?, ?, 1, 'd')
                        """,
                    arguments: [id, field, Data(value.utf8)])
            }
        }
        try queue.close()

        let store = try SQLiteLocalStore(fileURL: url)
        #expect(try await store.appliedMigrations() == SQLiteLocalStore.knownMigrations)
        let comments = try await store.commentsSnapshot(of: "t1")
        #expect(comments.map(\.id) == ["gone", "pulled", "guest"])
        #expect(
            comments[1]
                == TaskComment(
                    id: "pulled", taskID: "t1", authorID: "account-b", body: "Pulled before v12",
                    createdAt: Date(timeIntervalSince1970: 1_773_000_000),
                    editedAt: Date(timeIntervalSince1970: 1_773_000_100)))
        #expect(comments[0].isDeleted)
        #expect(comments[2].guestName == "Visitor")
        let orphan = try await store.write { tx in try tx.comment("orphan") }
        #expect(orphan == nil)
    }
}
