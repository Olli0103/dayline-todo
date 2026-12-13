import Foundation
import OpenTodoAPI
import OpenTodoModel
import Testing

@testable import OpenTodoPersistence
@testable import OpenTodoSync

// Issue #196: `workspace_id` on tasks, projects and labels travels as a plain
// last-writer-wins field, and every exchange's `workspaces` directory replaces the stored
// one (upstream docs/sync.md v1.15.0, "Sharing scopes").
@Suite("SyncEngine: workspaces")
struct WorkspaceSyncTests {
    private func directory(_ device: Device) async throws -> [Workspace] {
        try await device.store.write { tx in try WorkspaceDirectory.read(tx) }
    }

    @Test("Pulled workspace_id is read into tasks, projects and labels, and cleared when cleared")
    func pulled() async throws {
        let server = FakeSyncServer()
        server.write("task", "t", "title", .string("Draft the agenda"), ts: 1)
        server.write("task", "t", "workspace_id", .string("ws-work"), ts: 1)
        server.write("project", "p", "name", .string("Website"), ts: 1)
        server.write("project", "p", "workspace_id", .string("ws-work"), ts: 1)
        server.write("label", "l", "name", .string("client"), ts: 1)
        server.write("label", "l", "workspace_id", .string("ws-work"), ts: 1)
        let device = Device("opentodo-apple:device-a")
        let engine = device.engine(server)
        let report = await engine.sync()

        #expect(report.diagnostics.isEmpty)
        #expect(try await device.store.task("t")?.workspaceID == "ws-work")
        #expect(try await device.project("p")?.workspaceID == "ws-work")
        #expect(try await device.store.labelsSnapshot().first?.workspaceID == "ws-work")

        server.write("task", "t", "workspace_id", .null, ts: 2)
        server.write("project", "p", "workspace_id", .null, ts: 2)
        await engine.sync()
        #expect(try await device.store.task("t")?.workspaceID == nil)
        #expect(try await device.project("p")?.workspaceID == nil)
        #expect(server.requests.allSatisfy { $0.ops.isEmpty }, "Reading never writes")
    }

    @Test("A new Inbox task in a workspace sends its workspace_id; one in the default sends none")
    func pushed() async throws {
        let server = FakeSyncServer()
        let device = Device("opentodo-apple:device-a")
        let now = Date(timeIntervalSince1970: 1_773_223_200)
        var task = TaskItem(id: "w", title: "Draft", workspaceID: "ws-work", createdAt: now)
        #expect(TaskField.workspaceID.isWritten(creating: task))
        #expect(String(decoding: TaskField.workspaceID.value(of: task), as: UTF8.self) == #""ws-work""#)
        task.workspaceID = nil
        #expect(!TaskField.workspaceID.isWritten(creating: task))
        #expect(String(decoding: TaskField.workspaceID.value(of: task), as: UTF8.self) == "null")

        try await device.createTask("t", title: "Run")
        try await device.edit("t", .workspaceID, JSONCoding.encode("ws-work"))
        await device.engine(server).sync()
        #expect(server.values("task", "t")["workspace_id"] == .string("ws-work"))
        #expect(try await device.store.task("t")?.workspaceID == "ws-work")
    }

    @Test("Every answer's directory replaces the stored one; an answer without the key keeps it")
    func directoryReplaced() async throws {
        let server = FakeSyncServer()
        server.update {
            $0.workspaces = [
                .object([
                    "id": .string("ws-personal"), "name": .string("Personal"), "default": .bool(true),
                    "role": .string("owner"), "icon": .string("home"), "color": .string("#3b82f6"),
                    "ownerId": .string("u1"), "members": .array([]), "groups": .array([]),
                ]),
                .object(["id": .string("ws-work"), "name": .string("Work"), "role": .string("member")]),
                .object(["name": .string("No id")]),
                .object(["id": .string("ws-work"), "name": .string("Duplicate")]),
            ]
        }
        let device = Device("opentodo-apple:device-a")
        let engine = device.engine(server)
        await engine.sync()
        #expect(
            try await directory(device) == [
                Workspace(
                    id: "ws-personal", name: "Personal", color: "#3b82f6", icon: "home", isDefault: true,
                    role: "owner"),
                Workspace(id: "ws-work", name: "Work", role: "member"),
            ])

        server.update { $0.workspaces = nil }
        await engine.sync()
        #expect(try await directory(device).count == 2, "no key: the cached copy stays")

        server.update { $0.workspaces = [.object(["id": .string("ws-personal"), "name": .string("Home"), "default": .bool(true)])] }
        await engine.sync()
        #expect(try await directory(device) == [Workspace(id: "ws-personal", name: "Home", isDefault: true)])
    }

    @Test("A directory entry with fields of unexpected types keeps what it can")
    func lenientEntries() throws {
        let json = #"{"cursor":1,"serverTime":1,"workspaces":[{"id":"w","name":7,"default":"yes","role":null}]}"#
        let response = try JSONDecoder().decode(SyncResponse.self, from: Data(json.utf8))
        #expect(response.workspaces == [SyncResponse.WorkspaceEntry(id: "w", name: nil)])
        let absent = try JSONDecoder().decode(SyncResponse.self, from: Data(#"{"cursor":1,"serverTime":1}"#.utf8))
        #expect(absent.workspaces == nil)
    }
}
