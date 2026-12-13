import Foundation
import OpenTodoAPI
import OpenTodoModel
import Testing

@testable import OpenTodoPersistence
@testable import OpenTodoSync

/// Issue #159: comments are derived from their registers like reminders (T7), and every
/// exchange reports what others changed on tasks (``TeamSignal``, T5).
@Suite("SyncEngine: comments and team signals")
struct CommentSyncTests {
    /// Writes a whole comment as another account's device would (upstream
    /// web/src/lib/comments.ts v1.15.0, `createComment`).
    private func writeComment(
        _ server: FakeSyncServer, _ id: String, task: String = "t1", author: String = "account-b",
        body: String = "Looks good", parent: String? = nil, createdAt: Double = 1_773_000_000_000, ts: Int64,
        device: String = "web-device"
    ) {
        let fields: [(String, JSONValue)] = [
            ("task_id", .string(task)), ("author_id", .string(author)), ("body", .string(body)),
            ("parent_id", parent.map(JSONValue.string) ?? .null), ("mentions", .array([])),
            ("created_at", .number(createdAt)), ("edited_at", .null), ("deleted_at", .null),
        ]
        for (field, value) in fields {
            server.write("comment", id, field, value, ts: ts, device: device, actor: author)
        }
    }

    private func signals(of engine: SyncEngine, during run: () async -> Void) async -> [TeamSignal] {
        let stream = engine.teamSignals()
        await run()
        var collected: [TeamSignal] = []
        let reader = Task {
            var all: [TeamSignal] = []
            for await batch in stream { all += batch }
            return all
        }
        try? await Task.sleep(for: .milliseconds(100))
        reader.cancel()
        collected = await reader.value
        return collected
    }

    @Test("Pulled comments become rows in thread order; a delete tombstones one; a comment without its task waits")
    func pulledComments() async throws {
        let server = FakeSyncServer()
        server.write("task", "t1", "title", .string("Plan the trip"), ts: 1)
        writeComment(server, "c1", body: "First", createdAt: 1_773_000_000_000, ts: 2)
        writeComment(server, "c2", author: "account-c", body: "Reply", parent: "c1", createdAt: 1_773_000_060_000, ts: 3)
        server.write("comment", "half", "body", .string("No task yet"), ts: 4)
        let device = Device("opentodo-apple:device-a")
        let engine = device.engine(server)

        let report = await engine.sync()
        #expect(report.outcome == .completed)
        #expect(report.diagnostics.isEmpty)
        let comments = try await device.store.commentsSnapshot(of: "t1")
        #expect(comments.map(\.id) == ["c1", "c2"])
        #expect(comments[1].parentID == "c1" && comments[1].authorID == "account-c")
        let threads = CommentThreads.order(comments)
        #expect(threads.map(\.root.id) == ["c1"])
        #expect(threads[0].replies.map(\.body) == ["Reply"])
        #expect(try await device.store.write { tx in try tx.comment("half") } == nil)

        server.write("comment", "c1", "deleted_at", .number(1_773_000_120_000), ts: 5, actor: "account-b")
        server.write("comment", "half", "task_id", .string("t1"), ts: 5)
        server.write("comment", "half", "author_id", .string("account-b"), ts: 5)
        _ = await engine.sync()
        let after = try await device.store.commentsSnapshot(of: "t1")
        #expect(after.first { $0.id == "c1" }?.isDeleted == true)
        #expect(after.map(\.id).contains("half"))
        let thread = CommentThreads.order(after).first { $0.id == "c1" }
        #expect(thread?.root.isDeleted == true, "a deleted root with a live reply stays as a placeholder")
    }

    @Test("A shared project that leaves memberships takes its tasks' comments along")
    func membershipPurgesComments() async throws {
        let server = FakeSyncServer()
        server.update { $0.memberships = ["shared"] }
        server.write("project", "shared", "name", .string("Shared"), ts: 1)
        server.write("task", "shared-task", "title", .string("Shared task"), ts: 2)
        server.write("task", "shared-task", "project_id", .string("shared"), ts: 2)
        writeComment(server, "c1", task: "shared-task", ts: 3)
        writeComment(server, "mine", task: "own-task", ts: 3)
        let device = Device("opentodo-apple:device-a")
        let engine = device.engine(server)
        await engine.sync()
        #expect(try await device.store.commentsSnapshot(of: "shared-task").count == 1)

        server.update { $0.memberships = [] }
        await engine.sync()

        #expect(try await device.store.commentsSnapshot(of: "shared-task").isEmpty)
        #expect(try await device.registerValues()["comment/c1/body"] == nil)
        #expect(try await device.store.commentsSnapshot(of: "own-task").count == 1)
    }

    @Test("Others' assignments, completions, reopenings and comments are signalled with what the device knows")
    func signals() async throws {
        let server = FakeSyncServer()
        server.write("task", "t1", "title", .string("Plan the trip"), ts: 1, actor: "account-a")
        server.write("task", "t1", "created_at", .number(1_773_000_000_000), ts: 1, actor: "account-a")
        server.write("task", "t2", "title", .string("Book rooms"), ts: 1, actor: "account-b")
        server.write("task", "t2", "created_at", .number(1_773_000_000_000), ts: 1, actor: "account-b")
        let device = Device("opentodo-apple:device-a")
        let engine = device.engine(server)
        // The first copy replays history: nothing is signalled, but the authors are known.
        #expect(await signals(of: engine) { await engine.sync() }.isEmpty)
        let authors = try await device.store.write { tx in [try tx.taskAuthor("t1"), try tx.taskAuthor("t2")] }
        #expect(authors == ["account-a", "account-b"])

        server.write("task", "t2", "assignee_id", .string("account-a"), ts: 10, actor: "account-b")
        server.write("task", "t1", "completed_at", .number(1_773_000_500_000), ts: 11, actor: "account-b")
        writeComment(server, "c1", task: "t1", body: "Done?", ts: 12)
        server.write("task", "t2", "completed_at", .null, ts: 13, actor: "account-c")
        // Lost to a newer value in the same answer: only the winner is signalled.
        server.write("task", "t1", "assignee_id", .string("account-a"), ts: 14, actor: "account-b")
        server.write("task", "t1", "assignee_id", .string("account-c"), ts: 15, actor: "account-c")
        let received = await signals(of: engine) { await engine.sync() }

        #expect(
            received.map(\.change) == [
                .assigned(to: "account-a"), .completed, .commented("c1"), .reopened, .assigned(to: "account-c"),
            ])
        #expect(received.map(\.taskID) == ["t2", "t1", "t1", "t2", "t1"])
        #expect(received.map(\.actor) == ["account-b", "account-b", "account-b", "account-c", "account-c"])
        #expect(received[0].assigneeID == "account-a" && received[0].creatorID == "account-b")
        #expect(received[1].creatorID == "account-a" && received[1].taskTitle == "Plan the trip")
        #expect(received[0].at == Date(timeIntervalSince1970: 0.010))
    }

    @Test("Ops of this device, catch-up pages and deleted tasks give no signal")
    func noSignals() async throws {
        let server = FakeSyncServer()
        server.write("task", "t1", "title", .string("Plan the trip"), ts: 1)
        server.write("task", "gone", "title", .string("Old"), ts: 1)
        server.write("task", "gone", "deleted_at", .number(5), ts: 1)
        let device = Device("opentodo-apple:device-a")
        let engine = device.engine(server)
        await engine.sync()

        // Written by this very installation (for example re-sent after a restore).
        server.write(
            "task", "t1", "assignee_id", .string("account-a"), ts: 10, device: "opentodo-apple:device-a",
            actor: "account-a")
        // A task this device holds deleted.
        server.write("task", "gone", "assignee_id", .string("account-a"), ts: 13, actor: "account-b")
        #expect(await signals(of: engine) { await engine.sync() }.isEmpty)

        // A new member's catch-up pages replay history.
        server.update { $0.backfillSeq = 1 }
        server.write("task", "t1", "assignee_id", .string("account-a"), ts: 20, actor: "account-b")
        #expect(await signals(of: engine) { await engine.sync() }.isEmpty)
    }
}
