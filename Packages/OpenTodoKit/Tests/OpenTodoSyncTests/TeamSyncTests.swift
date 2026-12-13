import Foundation
import OpenTodoAPI
import OpenTodoModel
import Testing

@testable import OpenTodoPersistence
@testable import OpenTodoSync

// Issue #159: every exchange's `memberships` (role, owner, members) replaces the stored
// list, member e-mail addresses are never kept, and `assignee_id` travels as a plain
// last-writer-wins task field (upstream docs/sync.md v1.15.0, "Exchange" and "Sharing
// scopes").
@Suite("SyncEngine: teams")
struct TeamSyncTests {
    private func memberships(_ device: Device) async throws -> [ProjectMembership] {
        try await device.store.write { tx in try TeamDirectory.read(tx) }
    }

    /// A `memberships` entry as upstream sends it, e-mail addresses included.
    private static let renovation: JSONValue = .object([
        "projectId": .string("p-renovation"), "role": .string("editor"), "ownerId": .string("u-alex"),
        "members": .array([
            .object([
                "userId": .string("u-alex"), "name": .string("Alex"), "email": .string("alex@example.com"),
                "role": .string("owner"), "avatarVersion": .number(2), "via": .array([]),
            ]),
            .object([
                "userId": .string("u-me"), "name": .string("Robin"), "email": .string("robin@example.com"),
                "role": .string("editor"), "via": .array([]),
            ]),
            .object(["name": .string("No id"), "email": .string("noid@example.com"), "role": .string("viewer")]),
        ]),
        "grants": .array([]),
    ])

    @Test("Memberships are stored with roles and members, without any e-mail address")
    func stored() async throws {
        let server = FakeSyncServer()
        server.update {
            $0.membershipObjects = [
                Self.renovation,
                .object(["projectId": .string("p-calendar"), "role": .string("viewer")]),
                .object(["role": .string("editor")]),
                .object(["projectId": .string("p-renovation"), "role": .string("viewer")]),
            ]
        }
        let device = Device("opentodo-apple:device-a")
        await device.engine(server).sync()

        #expect(
            try await memberships(device) == [
                ProjectMembership(
                    projectID: "p-renovation", role: .editor, ownerID: "u-alex",
                    members: [
                        ProjectMember(id: "u-alex", name: "Alex", role: .owner, avatarVersion: 2),
                        ProjectMember(id: "u-me", name: "Robin", role: .editor),
                    ]),
                ProjectMembership(projectID: "p-calendar", role: .viewer),
            ])
        let stored = try await device.store.write { tx in try tx.syncMetadata(TeamDirectory.key) }
        let text = String(decoding: try #require(stored), as: UTF8.self)
        #expect(!text.contains("@"), "no e-mail address is ever stored")
        #expect(!text.contains("example.com"))
    }

    @Test("Every answer's memberships replace the stored ones; an answer without the key keeps them")
    func replaced() async throws {
        let server = FakeSyncServer()
        server.update { $0.membershipObjects = [Self.renovation] }
        let device = Device("opentodo-apple:device-a")
        let engine = device.engine(server)
        await engine.sync()
        #expect(try await memberships(device).map(\.projectID) == ["p-renovation"])

        server.update {
            $0.membershipObjects = nil
            $0.memberships = nil
        }
        await engine.sync()
        #expect(try await memberships(device).map(\.projectID) == ["p-renovation"], "no key: the cached copy stays")

        server.update { $0.membershipObjects = [.object(["projectId": .string("p-renovation"), "role": .string("viewer")])] }
        await engine.sync()
        #expect(try await memberships(device) == [ProjectMembership(projectID: "p-renovation", role: .viewer)])

        server.update { $0.membershipObjects = [] }
        await engine.sync()
        #expect(try await memberships(device).isEmpty)
    }

    @Test("A membership entry with fields of unexpected types keeps what it can")
    func lenientEntries() throws {
        let json = #"""
            {"cursor":1,"serverTime":1,"memberships":[{"projectId":"p","role":7,"ownerId":null,
            "members":[{"userId":"u","name":3,"email":"x@example.com","role":"viewer"}]}]}
            """#
        let response = try JSONDecoder().decode(SyncResponse.self, from: Data(json.utf8))
        #expect(
            response.memberships == [
                SyncResponse.Membership(
                    projectId: "p", role: nil, ownerId: nil, members: [.init(userId: "u", name: nil, role: "viewer")])
            ])
        let absent = try JSONDecoder().decode(SyncResponse.self, from: Data(#"{"cursor":1,"serverTime":1}"#.utf8))
        #expect(absent.memberships == nil)
    }

    @Test("Pulled assignee_id is read into tasks and cleared by the server's clearing op")
    func pulledAssignee() async throws {
        let server = FakeSyncServer()
        server.write("task", "t", "title", .string("Paint the hall"), ts: 1)
        server.write("task", "t", "project_id", .string("p-renovation"), ts: 1)
        server.write("task", "t", "assignee_id", .string("u-alex"), ts: 1)
        let device = Device("opentodo-apple:device-a")
        let engine = device.engine(server)
        let report = await engine.sync()
        #expect(report.diagnostics.isEmpty)
        #expect(try await device.store.task("t")?.assigneeID == "u-alex")

        // "When a member leaves … the server writes `assignee_id: null` ops (device
        // `server:<boot id>`)".
        server.write("task", "t", "assignee_id", .null, ts: 2, device: "server:boot-1")
        await engine.sync()
        #expect(try await device.store.task("t")?.assigneeID == nil)
        #expect(server.requests.allSatisfy { $0.ops.isEmpty }, "Reading never writes")
    }

    @Test("An assignment is sent as assignee_id; a new task sends it only when assigned")
    func pushedAssignee() async throws {
        let server = FakeSyncServer()
        let device = Device("opentodo-apple:device-a")
        let now = Date(timeIntervalSince1970: 1_773_223_200)
        var task = TaskItem(id: "n", title: "Order paint", assigneeID: "u-me", createdAt: now)
        #expect(TaskField.assigneeID.isWritten(creating: task))
        #expect(String(decoding: TaskField.assigneeID.value(of: task), as: UTF8.self) == #""u-me""#)
        task.assigneeID = nil
        #expect(!TaskField.assigneeID.isWritten(creating: task))
        #expect(String(decoding: TaskField.assigneeID.value(of: task), as: UTF8.self) == "null")

        try await device.createTask("t", title: "Paint")
        try await device.edit("t", .assigneeID, JSONCoding.encode("u-alex"))
        await device.engine(server).sync()
        #expect(server.values("task", "t")["assignee_id"] == .string("u-alex"))
        #expect(try await device.store.task("t")?.assigneeID == "u-alex")
    }

    @Test("not_a_member is final: the task shows the refusal and the server's assignee")
    func notAMember() async throws {
        let server = FakeSyncServer()
        server.write("task", "t", "title", .string("Paint the hall"), ts: 1)
        server.write("task", "t", "assignee_id", .string("u-alex"), ts: 1)
        let device = Device("opentodo-apple:device-a")
        await device.engine(server).sync()
        server.update { state in state.refuse = { $0.field == "assignee_id" ? "not_a_member" : nil } }
        try await device.edit("t", .assigneeID, JSONCoding.encode("u-stranger"))

        let report = await device.engine(server).sync()

        #expect(report.refused.map(\.reason) == ["not_a_member"])
        let task = try #require(try await device.store.task("t"))
        #expect(task.assigneeID == "u-alex")
        #expect(task.syncState == .rejected(reason: "not_a_member"))
    }
}
