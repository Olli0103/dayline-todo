import Foundation
import GRDB
import OpenTodoModel
import Testing
@testable import OpenTodoPersistence

/// Issue #196: `workspace_id` on tasks, projects and labels in every store, and migration
/// v10 with its back-fill from the registers.
@Suite("LocalStore: workspaces")
struct WorkspaceStoreTests {
    let now = Date(timeIntervalSince1970: 1_765_000_000)

    @Test("The workspace of a task, a project and a label is stored and read back", arguments: StoreKind.allCases)
    func roundTrip(kind: StoreKind) async throws {
        let store = try kind.make()
        let task = TaskItem(id: "t", title: "Inbox task", workspaceID: "work", createdAt: now)
        let plain = TaskItem(id: "plain", title: "Default", createdAt: now)
        let project = Project(id: "p", name: "Website", position: 1, workspaceID: "work")
        let label = TaskLabel(id: "l", name: "errand", position: 1, workspaceID: "work")
        try await store.write { tx in
            try tx.upsertTask(task)
            try tx.upsertTask(plain)
            try tx.upsertProject(project)
            try tx.upsertLabel(label)
        }
        #expect(try await store.task("t")?.workspaceID == "work")
        #expect(try await store.task("plain")?.workspaceID == nil)
        #expect(try await store.projectsSnapshot() == [project])
        #expect(try await store.labelsSnapshot() == [label])
        #expect(try await store.inboxSnapshot().map(\.workspaceID) == [nil, "work"])

        var moved = project
        moved.workspaceID = nil
        let back = moved
        try await store.write { tx in try tx.upsertProject(back) }
        #expect(try await store.projectsSnapshot().first?.workspaceID == nil)
    }

    @Test("A version 9 database is migrated to v10; the workspaces come from the registers")
    func migrationV10() async throws {
        let url = try TemporaryDatabase.makeURL()
        let queue = try DatabaseQueue(path: url.path)
        try SQLiteSchema.migrator(deviceID: { "opentodo-apple:v9-device" }).migrate(queue, upTo: "v9")
        try await queue.write { db in
            for id in ["inbox-work", "inbox-default", "broken"] {
                try db.execute(
                    sql: "INSERT INTO tasks (id, title, priority, created_at, position) VALUES (?, 'Kept', 4, 0, 1)",
                    arguments: [id])
            }
            try db.execute(sql: "INSERT INTO projects (id, name, position) VALUES ('p', 'Website', 1)")
            try db.execute(sql: "INSERT INTO labels (id, name, position) VALUES ('l', 'errand', 1)")
            let registers: [(String, String, String)] = [
                ("task", "inbox-work", #""work""#),
                ("task", "inbox-default", "null"),
                ("task", "broken", "7"),
                ("task", "no-row", #""work""#),
                ("project", "p", #""work""#),
                ("label", "l", #""home""#),
            ]
            for (entity, id, value) in registers {
                try db.execute(
                    sql: """
                        INSERT INTO field_registers (entity, entity_id, field, value, ts, device)
                        VALUES (?, ?, 'workspace_id', ?, 1, 'd')
                        """,
                    arguments: [entity, id, Data(value.utf8)])
            }
        }
        try queue.close()

        let store = try SQLiteLocalStore(fileURL: url)

        #expect(try await store.appliedMigrations().contains("v10"))
        #expect(try await store.appliedMigrations().last == SQLiteLocalStore.knownMigrations.last)
        #expect(try await store.task("inbox-work")?.workspaceID == "work")
        #expect(try await store.task("inbox-default")?.workspaceID == nil)
        // A value that does not decode is left out; the row is kept.
        let broken = try #require(try await store.task("broken"))
        #expect(broken.workspaceID == nil && broken.title == "Kept")
        #expect(try await store.task("no-row") == nil)
        #expect(try await store.projectsSnapshot().first?.workspaceID == "work")
        #expect(try await store.labelsSnapshot().first?.workspaceID == "home")
    }
}
