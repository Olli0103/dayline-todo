import Foundation
import OpenTodoAPI
import OpenTodoModel
import Testing

@testable import OpenTodoPersistence
@testable import OpenTodoSync

/// Invented data for the OpenTodo 1.20.0 checks (issue #25): the fictional accounts Ada (the
/// account of the device under test), Bela and the agent account "Chore manager", the
/// workspace "Studio" with the shared project "Launch" and its sub-project "Press kit", and
/// the note "Launch brief". Nothing here was recorded from a server.
private enum Studio {
    static let ada = "u-ada"
    static let bela = "u-bela"
    static let agent = "u-agent"

    /// The commented passage of a thread's first comment: one JSON string `{quote, before,
    /// after}` (upstream docs/sync.md v1.20.0, "Schema (v1)", `comment.anchor`).
    static let anchor = #"{"quote":"ship on the first Monday","before":"We plan to ","after":" of March."}"#

    /// One entry of `members`, with the e-mail address upstream sends and, for an agent
    /// account, `kind: "agent"` (upstream internal/sync/members.go v1.20.0, `Member`).
    static func member(_ id: String, _ name: String, role: String, isAgent: Bool = false) -> JSONValue {
        var fields: [String: JSONValue] = [
            "userId": .string(id), "name": .string(name), "email": .string("\(id)@example.com"),
            "role": .string(role), "via": .array([]),
        ]
        if isAgent { fields["kind"] = .string("agent") }
        return .object(fields)
    }

    /// A `memberships` entry of a project Bela owns and shares with Ada and the agent.
    static func membership(_ project: String) -> JSONValue {
        .object([
            "projectId": .string(project), "role": .string("editor"), "ownerId": .string(bela),
            "members": .array([
                member(bela, "Bela", role: "owner"), member(ada, "Ada", role: "editor"),
                member(agent, "Chore manager", role: "editor", isAgent: true),
            ]),
            "grants": .array([]),
        ])
    }

    static let personalWorkspace: JSONValue = .object([
        "id": .string("ws-personal"), "name": .string("Personal"), "default": .bool(true), "role": .string("owner"),
    ])

    static let studioWorkspace: JSONValue = .object([
        "id": .string("ws-studio"), "name": .string("Studio"), "role": .string("member"), "ownerId": .string(bela),
        "members": .array([
            member(bela, "Bela", role: "owner"), member(ada, "Ada", role: "member"),
            member(agent, "Chore manager", role: "member", isAgent: true),
        ]),
        "groups": .array([]),
    ])

    /// The shared project, its sub-project, one task in each, and a task of Ada's own.
    static func seedProjects(_ server: FakeSyncServer) {
        server.write("project", "p-launch", "name", .string("Launch"), ts: 1, actor: bela)
        server.write("project", "p-launch", "workspace_id", .string("ws-studio"), ts: 1, actor: bela)
        server.write("project", "p-press", "name", .string("Press kit"), ts: 1, actor: bela)
        server.write("project", "p-press", "parent_id", .string("p-launch"), ts: 1, actor: bela)
        server.write("task", "t-plan", "title", .string("Plan the launch"), ts: 2, actor: bela)
        server.write("task", "t-plan", "project_id", .string("p-launch"), ts: 2, actor: bela)
        server.write("task", "t-quotes", "title", .string("Collect quotes"), ts: 2, actor: bela)
        server.write("task", "t-quotes", "project_id", .string("p-press"), ts: 2, actor: bela)
        server.write("task", "t-own", "title", .string("Water the plants"), ts: 2, actor: ada)
    }

    /// A comment on a task, as another account's device writes it (upstream
    /// web/src/lib/comments.ts, `createComment`), with the `visibility` 1.17 added.
    static func writeTaskComment(
        _ server: FakeSyncServer, _ id: String, task: String, body: String, createdAt: Double, ts: Int64,
        author: String = bela
    ) {
        let fields: [(String, JSONValue)] = [
            ("task_id", .string(task)), ("author_id", .string(author)), ("body", .string(body)),
            ("parent_id", .null), ("mentions", .array([])), ("created_at", .number(createdAt)),
            ("edited_at", .null), ("deleted_at", .null), ("visibility", .string("")),
        ]
        for (field, value) in fields {
            server.write("comment", id, field, value, ts: ts, actor: author)
        }
    }

    /// A comment on a passage of the note "Launch brief", as upstream's web app writes it
    /// at v1.20.0 (web/src/lib/noteComments.ts, `commentOnNote`): `note_id` in place of
    /// `task_id`, so there is no `task_id` op at all; `anchor` only on a thread's first
    /// comment.
    static func writeNoteComment(
        _ server: FakeSyncServer, _ id: String, body: String, parent: String? = nil, anchor: String? = nil,
        createdAt: Double, ts: Int64, author: String = bela
    ) {
        var fields: [(String, JSONValue)] = [
            ("note_id", .string("n-brief")), ("author_id", .string(author)), ("body", .string(body)),
            ("parent_id", parent.map(JSONValue.string) ?? .null),
        ]
        if let anchor { fields.append(("anchor", .string(anchor))) }
        fields += [
            ("mentions", .array([])), ("created_at", .number(createdAt)), ("edited_at", .null), ("deleted_at", .null),
        ]
        for (field, value) in fields {
            server.write("comment", id, field, value, ts: ts, actor: author)
        }
    }

    /// Task fields this client does not model: `billable` and `billing_text` (1.16.0),
    /// `request_status` and `requester` (1.17).
    static let unmodelledTaskFields: [(String, JSONValue)] = [
        ("billable", .bool(true)), ("billing_text", .string("Workshop preparation")),
        ("request_status", .string("open")),
        ("requester", .object(["name": .string("Casey Example"), "email": .string("casey@example.com")])),
    ]
}

// Issue #25: what OpenTodo 1.20.0 adds to the op log and to the exchange since the pinned
// v1.15.0, against the sync engine (docs/server-contract.md, "OpenTodo 1.20.0
// compatibility check"). Every value is invented. The tests show that the additions leave
// tasks and their conversations alone; they do not raise the tested server version.
@Suite("SyncEngine: OpenTodo 1.20.0 additions (issue #25)")
struct Server120CompatibilityTests {
    /// The team signals of the exchanges `run` makes.
    private func signals(of engine: SyncEngine, during run: () async -> Void) async -> [TeamSignal] {
        let stream = engine.teamSignals()
        await run()
        let reader = Task {
            var all: [TeamSignal] = []
            for await batch in stream { all += batch }
            return all
        }
        try? await Task.sleep(for: .milliseconds(100))
        reader.cancel()
        return await reader.value
    }

    private func memberships(_ device: Device) async throws -> [ProjectMembership] {
        try await device.store.write { tx in try TeamDirectory.read(tx) }
    }

    private func workspaces(_ device: Device) async throws -> [Workspace] {
        try await device.store.write { tx in try WorkspaceDirectory.read(tx) }
    }

    @Test("Comments on a note's passage stay out of every task conversation and signal nothing")
    func noteCommentsStayOutOfTaskConversations() async throws {
        let server = FakeSyncServer()
        Studio.seedProjects(server)
        server.write("note", "n-brief", "title", .string("Launch brief"), ts: 3, actor: Studio.bela)
        server.write("note", "n-brief", "project_id", .string("p-launch"), ts: 3, actor: Studio.bela)
        Studio.writeTaskComment(
            server, "c-task", task: "t-plan", body: "Draft is ready", createdAt: 1_797_000_000_000, ts: 4)
        Studio.writeNoteComment(
            server, "nc-root", body: "Is this date fixed?", anchor: Studio.anchor, createdAt: 1_797_000_060_000, ts: 5)
        Studio.writeNoteComment(
            server, "nc-reply", body: "Yes, confirmed", parent: "nc-root", createdAt: 1_797_000_120_000, ts: 6,
            author: Studio.ada)
        server.write("comment", "nc-root", "resolved_at", .number(1_797_000_180_000), ts: 7, actor: Studio.ada)
        // Should a server ever send the schema default of `task_id` beside `note_id`.
        Studio.writeNoteComment(server, "nc-default", body: "With a default", createdAt: 1_797_000_240_000, ts: 8)
        server.write("comment", "nc-default", "task_id", .string(""), ts: 8, actor: Studio.bela)
        let device = Device("opentodo-apple:device-a")
        let engine = device.engine(server)

        let report = await engine.sync()

        #expect(report.outcome == .completed)
        #expect(report.diagnostics.isEmpty)
        #expect(try await device.store.commentsSnapshot(of: "t-plan").map(\.id) == ["c-task"])
        #expect(try await device.store.commentsSnapshot(of: "t-quotes").isEmpty)
        #expect(try await device.store.commentsSnapshot(of: "t-own").isEmpty)
        // Neither under the note's ID nor under an empty task ID.
        #expect(try await device.store.commentsSnapshot(of: "n-brief").isEmpty)
        #expect(try await device.store.commentsSnapshot(of: "").isEmpty)
        let rows = try await device.store.write { tx in
            [try tx.comment("nc-root"), try tx.comment("nc-reply"), try tx.comment("nc-default")]
        }
        #expect(rows.allSatisfy { $0 == nil }, "a comment on a note is never a task comment row")
        // Kept as registers, like every field this client does not model.
        let registers = try await device.registerValues()
        #expect(registers["comment/nc-root/note_id"] == JSONCoding.encode("n-brief"))
        #expect(registers["comment/nc-root/anchor"] == JSONCoding.encode(Studio.anchor))
        #expect(registers["comment/nc-root/resolved_at"] != nil)
        #expect(registers["comment/nc-reply/parent_id"] == JSONCoding.encode("nc-root"))
        #expect(registers["comment/nc-root/task_id"] == nil)
        #expect(registers == serverRegisterValues(server))

        // After the first copy: more of the thread arrives beside a new task comment.
        Studio.writeNoteComment(
            server, "nc-later", body: "One more thought", parent: "nc-root", createdAt: 1_797_000_300_000, ts: 20)
        server.write("comment", "nc-root", "resolved_at", .null, ts: 21, actor: Studio.bela)
        server.write("comment", "nc-reply", "deleted_at", .number(1_797_000_360_000), ts: 22, actor: Studio.ada)
        Studio.writeTaskComment(
            server, "c-task-2", task: "t-plan", body: "Shall we ship?", createdAt: 1_797_000_420_000, ts: 23)
        let received = await signals(of: engine) { await engine.sync() }

        #expect(received.map(\.change) == [.commented("c-task-2")])
        #expect(received.map(\.taskID) == ["t-plan"])
        #expect(try await device.store.commentsSnapshot(of: "t-plan").map(\.id) == ["c-task", "c-task-2"])
        #expect(try await device.store.commentsSnapshot(of: "n-brief").isEmpty)
        #expect(try await device.store.write { tx in try tx.comment("nc-later") } == nil)
        #expect(await engine.diagnostics().isEmpty)
        #expect(server.requests.allSatisfy { $0.ops.isEmpty }, "Reading never writes")
    }

    @Test("Entities and fields this client has never heard of are pulled, kept and never break the run")
    func unfamiliarEntitiesAndFields() async throws {
        let server = FakeSyncServer()
        server.update { $0.pageSize = 7 }
        Studio.seedProjects(server)
        // Additions between v1.15.0 and v1.20.0 (the recorded v1 surface, `ops`).
        server.write("note", "n-brief", "title", .string("Launch brief"), ts: 3)
        server.write("note", "n-brief", "shelved_at", .number(1_797_000_000_000), ts: 3)
        server.write("resurface", "n-brief", "next_day", .string("2026-12-21"), ts: 3)
        server.write("resurface", "n-brief", "step", .number(1), ts: 3)
        server.write("resurface", "n-brief", "seen_day", .string("2026-12-14"), ts: 3)
        server.write("goal", "g-open", "title", .string("Open the studio"), ts: 3)
        server.write("goal_link", "gl-1", "goal_id", .string("g-open"), ts: 3)
        server.write("goal_metric_entry", "gm-1", "value", .number(4), ts: 3)
        server.write("form", "f-requests", "project_id", .string("p-launch"), ts: 3)
        server.write("form", "f-requests", "fields", .array([.object(["key": .string("title")])]), ts: 3)
        server.write("user_prefs", "me", "notes_per_day", .number(3), ts: 3)
        server.write("user_prefs", "me", "today_hidden_props", .array([.string("labels")]), ts: 3)
        server.write("project", "p-launch", "desk", .bool(false), ts: 3)
        server.write("project", "p-launch", "billable", .bool(true), ts: 3)
        server.write("label", "l-press", "name", .string("press"), ts: 3)
        server.write("label", "l-press", "hidden_props", .array([.string("due")]), ts: 3)
        for (field, value) in Studio.unmodelledTaskFields {
            server.write("task", "t-plan", field, value, ts: 3)
        }
        // And what no release has yet.
        server.write("entity_of_a_later_release", "x-1", "shape", .object(["nested": .array([.null])]), ts: 3)
        server.write("task", "t-plan", "field_of_a_later_release", .array([.number(1), .bool(true)]), ts: 3)
        let device = Device("opentodo-apple:device-a")
        let engine = device.engine(server)

        let report = await engine.sync()

        #expect(report.outcome == .completed)
        #expect(report.diagnostics.isEmpty)
        #expect(report.exchanges > 1, "the additions arrive over several pages")
        #expect(try await device.store.syncCheckpoint().cursor == server.latestSeq)
        // What this client models is read as before.
        #expect(try await device.store.task("t-plan")?.title == "Plan the launch")
        #expect(try await device.store.task("t-plan")?.projectID == "p-launch")
        #expect(try await device.project("p-launch")?.name == "Launch")
        #expect(try await device.project("p-press")?.parentID == "p-launch")
        #expect(try await device.store.labelsSnapshot().map(\.name) == ["press"])
        #expect(try await device.tasks().map(\.id) == ["t-own", "t-plan", "t-quotes"])
        // The rest is kept exactly as sent.
        let registers = try await device.registerValues()
        #expect(registers["resurface/n-brief/next_day"] == JSONCoding.encode("2026-12-21"))
        #expect(registers["note/n-brief/shelved_at"] != nil)
        #expect(registers["task/t-plan/request_status"] == JSONCoding.encode("open"))
        #expect(registers["entity_of_a_later_release/x-1/shape"] != nil)
        #expect(registers == serverRegisterValues(server))
        #expect(server.requests.allSatisfy { $0.ops.isEmpty }, "Reading never writes")
    }

    @Test("Fields this client does not model survive unrelated edits and a server restore")
    func unmodelledFieldsSurviveUnrelatedEdits() async throws {
        let server = FakeSyncServer()
        let empty = server.backup()
        Studio.seedProjects(server)
        for (field, value) in Studio.unmodelledTaskFields {
            server.write("task", "t-plan", field, value, ts: 3)
        }
        server.write("note", "n-brief", "shelved_at", .number(1_797_000_000_000), ts: 3)
        server.write("resurface", "n-brief", "step", .number(2), ts: 3)
        Studio.writeNoteComment(
            server, "nc-root", body: "Is this date fixed?", anchor: Studio.anchor, createdAt: 1_797_000_060_000, ts: 4)
        let device = Device("opentodo-apple:device-a")
        let engine = device.engine(server)
        await engine.sync()
        let before = serverRegisterValues(server)

        // Unrelated edits on this device: a new title, a priority, a completion.
        try await device.edit("t-plan", .title, JSONCoding.encode("Plan the spring launch"))
        try await device.edit("t-plan", .priority, JSONCoding.encode(2))
        try await device.edit("t-plan", .completedAt, JSONCoding.encode(Int64(1_797_000_500_000)))
        let report = await engine.sync()

        #expect(report.outcome == .completed)
        let pushed = server.requests.flatMap(\.ops)
        #expect(Set(pushed.map(\.field)) == ["title", "priority", "completed_at"])
        #expect(pushed.allSatisfy { $0.entity == "task" && $0.entityId == "t-plan" })
        #expect(server.values("task", "t-plan")["title"] == .string("Plan the spring launch"))
        // Every other register on the server is exactly what it was.
        var after = serverRegisterValues(server)
        for field in ["title", "priority", "completed_at"] {
            after["task/t-plan/\(field)"] = before["task/t-plan/\(field)"]
        }
        #expect(after == before)
        for (field, value) in Studio.unmodelledTaskFields {
            #expect(server.values("task", "t-plan")[field] == value)
        }
        #expect(try await device.registerValues() == serverRegisterValues(server))

        // A server restored from an empty backup gets them back with everything else.
        server.restore(empty, generation: "generation-2")
        await device.engine(server).sync()
        for (field, value) in Studio.unmodelledTaskFields {
            #expect(server.values("task", "t-plan")[field] == value)
        }
        #expect(server.values("note", "n-brief")["shelved_at"] == .number(1_797_000_000_000))
        #expect(server.values("resurface", "n-brief")["step"] == .number(2))
        #expect(server.values("comment", "nc-root")["note_id"] == .string("n-brief"))
        #expect(server.values("comment", "nc-root")["anchor"] == .string(Studio.anchor))
        #expect(server.values("comment", "nc-root")["task_id"] == nil)
        #expect(server.values("task", "t-plan")["title"] == .string("Plan the spring launch"))
    }

    @Test("Memberships with an agent account and a sub-project are stored; no e-mail address is kept")
    func agentMembersAndSubProjects() async throws {
        let server = FakeSyncServer()
        Studio.seedProjects(server)
        server.update {
            $0.membershipObjects = [Studio.membership("p-launch"), Studio.membership("p-press")]
            $0.workspaces = [Studio.personalWorkspace, Studio.studioWorkspace]
        }
        let device = Device("opentodo-apple:device-a")
        await device.engine(server).sync()

        // `kind: "agent"` is not read: the agent account is a member like any other.
        let members = [
            ProjectMember(id: "u-bela", name: "Bela", role: .owner),
            ProjectMember(id: "u-ada", name: "Ada", role: .editor),
            ProjectMember(id: "u-agent", name: "Chore manager", role: .editor),
        ]
        #expect(
            try await memberships(device) == [
                ProjectMembership(projectID: "p-launch", role: .editor, ownerID: "u-bela", members: members),
                ProjectMembership(projectID: "p-press", role: .editor, ownerID: "u-bela", members: members),
            ])
        #expect(
            try await workspaces(device) == [
                Workspace(id: "ws-personal", name: "Personal", isDefault: true, role: "owner"),
                Workspace(id: "ws-studio", name: "Studio", role: "member"),
            ])
        for key in [TeamDirectory.key, WorkspaceDirectory.key] {
            let stored = try await device.store.write { tx in try tx.syncMetadata(key) }
            let text = String(decoding: try #require(stored), as: UTF8.self)
            #expect(!text.contains("@"), "no e-mail address is ever stored")
            #expect(!text.contains("example.com"))
        }
    }

    @Test("Removed from the workspace on 1.20.0: the project and its sub-project are no longer listed and leave")
    func workspaceRemovalEndsSubProjectAccess() async throws {
        let server = FakeSyncServer()
        Studio.seedProjects(server)
        Studio.writeTaskComment(
            server, "c-plan", task: "t-plan", body: "Draft is ready", createdAt: 1_797_000_000_000, ts: 4)
        Studio.writeTaskComment(
            server, "c-quotes", task: "t-quotes", body: "Two so far", createdAt: 1_797_000_060_000, ts: 4)
        Studio.writeTaskComment(
            server, "c-own", task: "t-own", body: "Every Friday", createdAt: 1_797_000_120_000, ts: 4,
            author: Studio.ada)
        server.update {
            $0.membershipObjects = [Studio.membership("p-launch"), Studio.membership("p-press")]
            $0.workspaces = [Studio.personalWorkspace, Studio.studioWorkspace]
        }
        let device = Device("opentodo-apple:device-a")
        let engine = device.engine(server)
        await engine.sync()
        #expect(try await device.tasks().map(\.id) == ["t-own", "t-plan", "t-quotes"])
        #expect(try await device.store.commentsSnapshot(of: "t-quotes").map(\.id) == ["c-quotes"])

        // Bela removes Ada from the workspace. Since 1.20.0 that also ends the direct share
        // of the sub-project (upstream CHANGELOG 1.20.0, "Security").
        server.update {
            $0.membershipObjects = []
            $0.workspaces = [Studio.personalWorkspace]
        }
        let report = await engine.sync()

        #expect(report.outcome == .completed)
        #expect(try await device.project("p-launch") == nil)
        #expect(try await device.project("p-press") == nil)
        #expect(try await device.tasks().map(\.id) == ["t-own"])
        #expect(try await device.store.commentsSnapshot(of: "t-plan").isEmpty)
        #expect(try await device.store.commentsSnapshot(of: "t-quotes").isEmpty)
        #expect(try await device.store.commentsSnapshot(of: "t-own").map(\.id) == ["c-own"])
        let registers = try await device.registerValues()
        for gone in ["project/p-launch/", "project/p-press/", "task/t-plan/", "task/t-quotes/", "comment/c-plan/"] {
            #expect(!registers.keys.contains { $0.hasPrefix(gone) }, "\(gone) left with the access")
        }
        #expect(!registers.keys.contains { $0.hasPrefix("comment/c-quotes/") })
        #expect(registers["task/t-own/title"] == JSONCoding.encode("Water the plants"))
        #expect(try await memberships(device).isEmpty)
        #expect(
            try await workspaces(device) == [
                Workspace(id: "ws-personal", name: "Personal", isDefault: true, role: "owner")
            ])
        #expect(server.requests.allSatisfy { $0.ops.isEmpty }, "Losing access writes nothing")
    }

    @Test("A sub-project follows its own membership across a version change and an explicit revocation")
    func subProjectFollowsMembership() async throws {
        let server = FakeSyncServer()
        Studio.seedProjects(server)
        Studio.writeTaskComment(
            server, "c-quotes", task: "t-quotes", body: "Two so far", createdAt: 1_797_000_060_000, ts: 4)
        server.update {
            $0.membershipObjects = [Studio.membership("p-launch"), Studio.membership("p-press")]
            $0.workspaces = [Studio.personalWorkspace, Studio.studioWorkspace]
        }
        let device = Device("opentodo-apple:device-a")
        let engine = device.engine(server, versionCheck: ScriptedVersionCheck(.version("1.15.0")))
        await engine.sync()

        // "A sub-project that is in the workspace through its parent kept a direct share
        // with the removed person" (upstream CHANGELOG 1.20.0): up to 1.19.0 the answer
        // still lists it. The client follows what the server lists, nothing more.
        server.update {
            $0.membershipObjects = [Studio.membership("p-press")]
            $0.workspaces = [Studio.personalWorkspace]
        }
        await engine.sync()

        #expect(try await device.project("p-launch") == nil)
        #expect(try await device.project("p-press")?.name == "Press kit")
        #expect(try await device.tasks().map(\.id) == ["t-own", "t-quotes"])
        #expect(try await device.store.commentsSnapshot(of: "t-quotes").map(\.id) == ["c-quotes"])
        #expect(try await memberships(device).map(\.projectID) == ["p-press"])
        #expect(try await workspaces(device).map(\.id) == ["ws-personal"])

        // A new engine reads the changed version. Only the membership list grants access.
        let check = ScriptedVersionCheck(.version("1.20.0"))
        let restarted = device.engine(server, versionCheck: check)
        let retained = await restarted.sync()
        #expect(retained.outcome == .completed)
        #expect(check.calls == 1)
        #expect(try await memberships(device).map(\.projectID) == ["p-press"])
        #expect(try await device.project("p-press")?.name == "Press kit")
        #expect(try await device.tasks().map(\.id) == ["t-own", "t-quotes"])
        #expect(try await device.store.commentsSnapshot(of: "t-quotes").map(\.id) == ["c-quotes"])

        server.update { $0.membershipObjects = [] }
        let revoked = await restarted.sync()
        #expect(revoked.outcome == .completed)
        #expect(server.requests.allSatisfy { $0.ops.isEmpty })

        #expect(try await device.project("p-press") == nil)
        #expect(try await device.tasks().map(\.id) == ["t-own"])
        #expect(try await device.store.commentsSnapshot(of: "t-quotes").isEmpty)
        #expect(try await memberships(device).isEmpty)
    }
}
