import Foundation
import OpenTodoModel
import Testing
@testable import OpenTodoAPI

// Issue #25: what an OpenTodo 1.20.0 server answers, replayed from invented fixtures
// (`Fixtures/synthetic-v1.20.0-*`: fictional accounts Ada, Bela and the agent account
// "Chore manager"; no recording). They carry what upstream added after the pinned v1.15.0
// (docs/server-contract.md, "OpenTodo 1.20.0 compatibility check"): comments on a note's
// passage (`note_id`, `anchor`, `resolved_at`), `note.shelved_at`, the `resurface` record,
// `presence` events on the live stream, `kind` on members, and the task fields `billable`,
// `billing_text`, `request_status` and `requester`.
//
// These tests prove that the client reads such answers. They do not make 1.20.0 the tested
// version: `ServerVersion.testedBaseline` stays the installed server's version.
@Suite("OpenTodo 1.20.0 answers (issue #25)")
struct Server120CompatibilityTests {
    private static let ada = "00000000-0000-4000-8000-0000000000a1"
    private static let bela = "00000000-0000-4000-8000-0000000000a2"
    private static let agent = "00000000-0000-4000-8000-0000000000a3"
    private static let note = "00000000-0000-4000-8000-0000000000b1"
    private static let home = "00000000-0000-4000-8000-0000000000c1"
    private static let studio = "00000000-0000-4000-8000-0000000000c2"
    private static let launch = "00000000-0000-4000-8000-0000000000d1"
    private static let press = "00000000-0000-4000-8000-0000000000d2"
    private static let task = "00000000-0000-4000-8000-0000000000e1"
    private static let taskComment = "00000000-0000-4000-8000-0000000000f1"
    private static let noteThread = "00000000-0000-4000-8000-0000000000f2"
    private static let noteReply = "00000000-0000-4000-8000-0000000000f3"

    private func syncAnswer() async throws -> SyncResponse {
        let transport = StubTransport([Reply.fixture("synthetic-v1.20.0-sync-200")])
        let request = SyncRequest(
            device: "dayline:3c54", cursor: 4_100, ops: [], features: ["clock_skew", "invalid_ops", "backfill_ack"])
        let response = try await makeClient(transport).sync(request)
        let sent = try #require(transport.requests.first)
        #expect(sent.method == .post)
        #expect(sent.url.path == "/api/v1/sync")
        return response
    }

    @Test("A 1.20.0 server is newer than the tested baseline and well above the minimum")
    func version() async throws {
        let transport = StubTransport([Reply.fixture("synthetic-v1.20.0-health-200")])
        let compatibility = try await makeClient(transport).checkServerVersion()
        // Not `.supported`: nothing here raises the tested version (issue #25).
        #expect(compatibility == .newerThanTested(ServerVersion(1, 20, 0)))
        #expect(try ServerCompatibility.evaluate(reported: "v1.20.0") == .newerThanTested(ServerVersion(1, 20, 0)))
        #expect(try ServerCompatibility.evaluate(reported: "1.15.0") == .supported(ServerVersion(1, 15, 0)))
        // The minimum is its own decision: a later tested version would not move it.
        let later = ServerVersion(1, 20, 0)
        let oldest = try ServerCompatibility.evaluate(reported: "1.6.0", tested: later)
        #expect(oldest == .supported(ServerVersion(1, 6, 0)))
        #expect(ServerVersion.minimumSupported < ServerVersion.testedBaseline)
    }

    @Test("A 1.20.0 sync answer decodes whole, with entities, fields and keys this client does not know")
    func syncEnvelope() async throws {
        let response = try await syncAnswer()

        #expect(response.cursor == 4_146)
        #expect(!response.hasMore)
        #expect(response.serverTime == 1_797_000_006_000)
        #expect(response.generation == "0f1e2d3c4b5a69788796a5b4c3d2e1f0")
        #expect(response.trashRetentionDays == 30)
        #expect(response.rejected.isEmpty)
        #expect(response.purged.isEmpty)
        #expect(response.ops.count == 46)
        let perEntity = Dictionary(grouping: response.ops, by: \.entity).mapValues(\.count)
        #expect(
            perEntity == [
                "comment": 27, "task": 6, "note": 3, "resurface": 3, "user_prefs": 2, "project": 2, "label": 1,
                "goal": 1, "goal_link": 1,
            ])
        #expect(response.ops.allSatisfy { $0.device == "web-7f3a9c2e" && $0.seq != nil && $0.actor != nil })

        // Values keep their JSON shape, whatever the field.
        let requester = response.ops.first { $0.field == "requester" }
        #expect(
            requester?.value == .object(["name": .string("Casey Example"), "email": .string("casey@example.com")]))
        #expect(response.ops.first { $0.field == "billable" && $0.entity == "task" }?.value == .bool(true))
        #expect(response.ops.first { $0.field == "request_status" }?.value == .string("open"))
        #expect(response.ops.first { $0.field == "today_hidden_props" }?.value == .array([.string("labels")]))
    }

    @Test("Comments on a note carry note_id and never task_id; the note's shelf and resurface records are plain ops")
    func noteAdditions() async throws {
        let ops = try await syncAnswer().ops
        let comments = ops.filter { $0.entity == "comment" }

        let onNotes = Set(comments.filter { $0.field == "note_id" }.map(\.entityId))
        let onTasks = Set(comments.filter { $0.field == "task_id" }.map(\.entityId))
        #expect(onNotes == [Self.noteThread, Self.noteReply])
        #expect(onTasks == [Self.taskComment])
        #expect(comments.filter { $0.field == "note_id" }.allSatisfy { $0.value == .string(Self.note) })
        #expect(comments.first { $0.field == "task_id" }?.value == .string(Self.task))

        // The passage is one JSON string (content), on the thread's first comment only.
        let anchors = comments.filter { $0.field == "anchor" }
        #expect(anchors.map(\.entityId) == [Self.noteThread])
        #expect(
            anchors.first?.value
                == .string(#"{"quote":"ship on the first Monday","before":"We plan to ","after":" of March."}"#))
        let resolved = comments.first { $0.field == "resolved_at" }
        #expect(resolved?.entityId == Self.noteThread)
        #expect(resolved?.value == .number(1_797_000_004_000))
        let reply = comments.first { $0.entityId == Self.noteReply && $0.field == "parent_id" }
        #expect(reply?.value == .string(Self.noteThread))

        #expect(ops.first { $0.entity == "note" && $0.field == "shelved_at" }?.value == .number(1_797_000_005_000))
        let resurface = ops.filter { $0.entity == "resurface" }
        #expect(resurface.map(\.field) == ["next_day", "step", "seen_day"])
        #expect(resurface.allSatisfy { $0.entityId == Self.note })
        #expect(resurface.map(\.value) == [.string("2026-12-21"), .number(1), .string("2026-12-14")])
    }

    @Test("Memberships and workspaces of a 1.20.0 answer decode; an agent account is a member like any other")
    func accessDirectories() async throws {
        let response = try await syncAnswer()

        let memberships = try #require(response.memberships)
        // The shared project and its sub-project are two entries: each is shared on its own.
        #expect(memberships.compactMap(\.projectId) == [Self.launch, Self.press])
        #expect(memberships.compactMap(\.role) == ["editor", "editor"])
        #expect(memberships.compactMap(\.ownerId) == [Self.bela, Self.bela])
        // `kind: "agent"` (1.18.0) is not decoded, and neither is any e-mail address.
        let members: [SyncResponse.Membership.Member] = [
            SyncResponse.Membership.Member(userId: Self.bela, name: "Bela", role: "owner", avatarVersion: 3),
            SyncResponse.Membership.Member(userId: Self.ada, name: "Ada", role: "editor"),
            SyncResponse.Membership.Member(userId: Self.agent, name: "Chore manager", role: "editor"),
        ]
        #expect(memberships[0].members == members)
        #expect(memberships[1].members == members)

        let workspaces: [SyncResponse.WorkspaceEntry] = [
            SyncResponse.WorkspaceEntry(
                id: Self.home, name: "Personal", icon: "home", color: "#3b82f6", isDefault: true, role: "owner"),
            SyncResponse.WorkspaceEntry(
                id: Self.studio, name: "Studio", icon: "building", color: "#16a34a", isDefault: false, role: "member"),
        ]
        #expect(response.workspaces == workspaces)
    }

    @Test("A 1.20.0 task list decodes; billing, request and origin fields are ignored")
    func taskList() async throws {
        let transport = StubTransport([Reply.fixture("synthetic-v1.20.0-tasks-200")])
        let list = try await makeClient(transport).taskList()

        #expect(list.skipped.isEmpty)
        #expect(list.items.map(\.title) == ["Plan the launch", "Water the plants"])
        #expect(list.items.map(\.priority) == [2, 4])
        #expect(list.items.first?.projectID == ProjectID(Self.launch))
        #expect(list.items.first?.due != nil)
        #expect(list.items.last?.due == nil)
        #expect(list.items.last?.projectID == nil)
    }

    @Test("Presence events of a 1.20.0 live stream are skipped; ops events and pings arrive as before")
    func presenceEvents() async throws {
        let transport = StreamStubTransport([
            StreamReply.answer(Reply.fixture("synthetic-v1.20.0-sync-events-200"))
        ])
        let events = try await collect(makeStreamingClient(transport).syncEvents(device: "dayline:3c54"))
        // presence, ops with a cursor, ping, presence, ops without one (a membership change).
        #expect(events == [.ops(cursor: 4_127), .ping, .ops(cursor: nil)])

        // An ops payload that grows, and a presence payload that is not JSON at all.
        let later = StreamStubTransport([
            StreamReply.events([
                "event: ops\ndata: {\"cursor\":9,\"reason\":\"membership\"}\n\nevent: presence\ndata: not json\n\n"
            ])
        ])
        let laterEvents = try await collect(makeStreamingClient(later).syncEvents(device: "dayline:3c54"))
        #expect(laterEvents == [.ops(cursor: 9)])
    }
}
