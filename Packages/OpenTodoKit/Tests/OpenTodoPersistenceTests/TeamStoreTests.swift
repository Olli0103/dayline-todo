import Foundation
import GRDB
import OpenTodoModel
import Testing

@testable import OpenTodoPersistence

/// Issue #159: `assignee_id` on tasks in every store, Assigned to me, and migration v11
/// with its back-fill from the registers and the outbox.
@Suite("LocalStore: assignees")
struct TeamStoreTests {
    let now = Date(timeIntervalSince1970: 1_765_000_000)

    @Test("The assignee is stored and read back; Assigned to me lists the open ones", arguments: StoreKind.allCases)
    func assigned(kind: StoreKind) async throws {
        let store = try kind.make()
        let project = Project(id: "p", name: "Renovation", position: 1)
        let tasks = [
            TaskItem(id: "b", title: "Order paint", projectID: "p", assigneeID: "u-me", createdAt: now, position: 2),
            TaskItem(id: "a", title: "Inbox errand", assigneeID: "u-me", createdAt: now, position: 1),
            TaskItem(id: "theirs", title: "Measure", projectID: "p", assigneeID: "u-alex", createdAt: now),
            TaskItem(id: "open", title: "Nobody's", projectID: "p", createdAt: now),
            TaskItem(id: "done", title: "Done", completedAt: now, assigneeID: "u-me", createdAt: now),
            TaskItem(id: "gone", title: "Deleted", deletedAt: now, assigneeID: "u-me", createdAt: now),
        ]
        try await store.write { tx in
            try tx.upsertProject(project)
            for task in tasks { try tx.upsertTask(task) }
        }
        #expect(try await store.task("theirs")?.assigneeID == "u-alex")
        #expect(try await store.task("open")?.assigneeID == nil)
        #expect(try await store.assignedSnapshot(to: "u-me").map(\.id) == ["a", "b"])
        #expect(try await store.assignedSnapshot(to: "u-alex").map(\.id) == ["theirs"])
        #expect(try await store.assignedSnapshot(to: "u-nobody").isEmpty)

        let stream = store.observeAssigned(to: "u-me")
        #expect(await value(from: stream)?.map(\.id) == ["a", "b"])
        var open = try #require(try await store.task("open"))
        open.assigneeID = "u-me"
        let assigned = open
        try await store.write { tx in try tx.upsertTask(assigned) }
        let grown = await value(from: stream) { $0.count == 3 }
        #expect(grown?.contains { $0.id == "open" } == true)

        try await store.write { tx in try tx.setProjectDeletedAt("p", now) }
        let shrunk = await value(from: stream) { $0.count == 1 }
        #expect(shrunk?.map(\.id) == ["a"], "tasks of a deleted project are not listed")
    }

    @Test("A version 10 database is migrated to v11; the assignees come from the registers and the outbox")
    func migrationV11() async throws {
        let url = try TemporaryDatabase.makeURL()
        let queue = try DatabaseQueue(path: url.path)
        try SQLiteSchema.migrator(deviceID: { "opentodo-apple:v10-device" }).migrate(queue, upTo: "v10")
        try await queue.write { db in
            for id in ["assigned", "cleared", "broken", "pending"] {
                try db.execute(
                    sql: "INSERT INTO tasks (id, title, priority, created_at, position) VALUES (?, 'Kept', 4, 0, 1)",
                    arguments: [id])
            }
            let registers: [(String, String)] = [
                ("assigned", #""u-alex""#),
                ("cleared", "null"),
                ("broken", "7"),
                ("no-row", #""u-alex""#),
                ("pending", #""u-alex""#),
            ]
            for (id, value) in registers {
                try db.execute(
                    sql: """
                        INSERT INTO field_registers (entity, entity_id, field, value, ts, device)
                        VALUES ('task', ?, 'assignee_id', ?, 1, 'd')
                        """,
                    arguments: [id, Data(value.utf8)])
            }
            // An unconfirmed op of this device wins over the older register.
            try db.execute(
                sql: """
                    INSERT INTO pending_ops (id, command_id, entity, entity_id, field, value, ts, device, created_at)
                    VALUES ('op-1', 'c', 'task', 'pending', 'assignee_id', ?, 2, 'opentodo-apple:v10-device', 0)
                    """,
                arguments: [Data(#""u-me""#.utf8)])
        }
        try queue.close()

        let store = try SQLiteLocalStore(fileURL: url)

        #expect(try await store.appliedMigrations().contains("v11"))
        #expect(try await store.task("assigned")?.assigneeID == "u-alex")
        #expect(try await store.task("cleared")?.assigneeID == nil)
        #expect(try await store.task("pending")?.assigneeID == "u-me")
        // A value that does not decode is left out; the row is kept.
        let broken = try #require(try await store.task("broken"))
        #expect(broken.assigneeID == nil && broken.title == "Kept")
        #expect(try await store.task("no-row") == nil)
        #expect(try await store.assignedSnapshot(to: "u-alex").map(\.id) == ["assigned"])
    }
}
