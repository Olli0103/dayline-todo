import Foundation
import OpenTodoAPI
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoPersistence
import OpenTodoSync
import Synchronization
import Testing
@testable import OpenTodoRepository

/// Answers the activity route from a script.
private final class ActivityTransportStub: ActivityTransport, AccountIdentityTransport {
    struct Call: Equatable {
        var workspace: WorkspaceID
        var cursor: String?
    }

    private let state: Mutex<(calls: [Call], error: (any Error)?)>

    init(error: (any Error)? = nil) { state = Mutex((calls: [], error: error)) }

    var calls: [Call] { state.withLock { $0.calls } }

    func workspaceActivity(
        _ workspace: WorkspaceID, query: ActivityQuery, cursor: String?, limit: Int
    ) async throws -> ActivityPage {
        let error = state.withLock { state in
            state.calls.append(Call(workspace: workspace, cursor: cursor))
            return state.error
        }
        if let error { throw error }
        return ActivityPage(events: [])
    }

    func me() async throws -> MeResponse { throw AppError.offline }
}

@Suite("LiveRepository: activity")
struct LiveActivityTests {
    private static let day: Int64 = 1_773_223_200_000

    private static func directory(_ workspaces: [Workspace], in store: any LocalStore) async throws {
        try await store.write { tx in
            try tx.setSyncMetadata(JSONEncoder().encode(workspaces), for: "workspaces")
        }
    }

    private static let personal = Workspace(id: "ws-personal", name: "Personal", isDefault: true)
    private static let work = Workspace(id: "ws-work", name: "Work")

    private func repository(_ h: Harness, _ transport: ActivityTransportStub?) -> LiveRepository {
        LiveRepository(
            store: h.store, transport: h.client, clock: h.clock.clock, calendar: Fixtures.referenceCalendar,
            options: LiveRepository.Options(autoSync: false), dayChanges: .never, identity: transport)
    }

    // MARK: Server

    @Test("The account's default workspace is read unless one is named; a page continues in its own")
    func workspaces() async throws {
        let h = try await Harness()
        try await Self.directory([Self.work, Self.personal], in: h.store)
        let transport = ActivityTransportStub()
        let repository = repository(h, transport)
        _ = try await repository.activity(ActivityQuery(), in: nil, after: nil)
        _ = try await repository.activity(ActivityQuery(), in: "ws-work", after: nil)
        _ = try await repository.activity(
            ActivityQuery(), in: "ws-work", after: ActivityCursor(workspaceID: "ws-personal", value: "9:op"))
        #expect(
            transport.calls == [
                .init(workspace: "ws-personal", cursor: nil), .init(workspace: "ws-work", cursor: nil),
                .init(workspace: "ws-personal", cursor: "9:op"),
            ])
    }

    @Test("Before a workspace is known nothing is asked")
    func noWorkspace() async throws {
        let h = try await Harness()
        let transport = ActivityTransportStub()
        await #expect(throws: ActivityReportError.unavailable) {
            _ = try await repository(h, transport).activity(ActivityQuery(), in: nil, after: nil)
        }
        #expect(transport.calls.isEmpty)
    }

    @Test("Failures keep their reason")
    func failures() async throws {
        let h = try await Harness()
        let cases: [(any Error, ActivityReportError)] = [
            (AppError.offline, .connection(.offline)),
            (OpenTodoRefusal(statusCode: 404, code: .notFound), .unavailable),
            (OpenTodoRefusal(statusCode: 403, code: .tokenRestricted), .connection(.insufficientScope)),
        ]
        for (thrown, expected) in cases {
            let repository = repository(h, ActivityTransportStub(error: thrown))
            await #expect(throws: expected) {
                _ = try await repository.activity(ActivityQuery(), in: "ws", after: nil)
            }
        }
    }

    // MARK: Device

    @Test(
        "Only a recorded person is named: this device, the pulled author, completed_by", arguments: StoreKind.allCases)
    func attribution(kind: StoreKind) async throws {
        let h = try await Harness(kind, userID: "u-me")
        let day = Double(Self.day)
        func pull(_ id: TaskID, _ fields: [(String, JSONValue)], device: String = "web:other") {
            for (field, value) in fields { h.server.write(id, field, value, ts: Self.day, device: device) }
        }
        let base: [(String, JSONValue)] = [
            ("title", .string("Pulled")), ("created_at", .number(day - 5_000)), ("deleted_at", .null),
        ]
        pull("named", base + [("completed_at", .number(day)), ("completed_by", .string("u-alex"))])
        pull("nobody", base + [("completed_at", .number(day)), ("completed_by", .null)])
        pull("link", base + [("completed_at", .number(day)), ("completed_by", .string("u-me"))], device: "public:l1")
        await h.repository.refresh()
        try await h.store.write { tx in try tx.setTaskAuthor("named", "u-sam") }
        let (mine, _) = try await h.create("Mine")

        let events = try await h.repository.deviceActivity(ActivityQuery(), in: nil)
        func actor(_ kind: ActivityKind, _ id: TaskID) -> ActivityActor? {
            events.first { $0.kind == kind && $0.taskID == id }?.actor
        }
        #expect(actor(.completed, "named") == .account("u-alex"))
        #expect(actor(.created, "named") == .account("u-sam"))
        #expect(actor(.completed, "nobody") == .unknown)
        #expect(actor(.created, "nobody") == .unknown)
        #expect(actor(.completed, "link") == .publicLink)
        #expect(actor(.created, mine) == .account("u-me"), "an unsent change of this device")
        #expect(events == events.sorted(by: ActivityEvent.newestFirst))
    }

    @Test("A completed_by older than the completion names nobody")
    func staleCompleter() async throws {
        let h = try await Harness(userID: "u-me")
        h.server.write("t1", "title", .string("Again"), ts: 1)
        h.server.write("t1", "created_at", .number(1), ts: 1)
        h.server.write("t1", "completed_by", .string("u-alex"), ts: 5)
        h.server.write("t1", "completed_at", .number(Double(Self.day)), ts: 9)
        await h.repository.refresh()
        let events = try await h.repository.deviceActivity(ActivityQuery(categories: [.completed]), in: nil)
        #expect(events.map(\.actor) == [.unknown])
    }

    @Test("Offline changes are the user's own at once; reopening takes the completion away, a refused one is gone")
    func unsent() async throws {
        let h = try await Harness(userID: "u-me")
        let (id, _) = try await h.create("Write the report")
        let task = try #require(try await h.task(id))
        try await h.repository.perform(Command.complete(task, at: h.clock.now))
        let completed = ActivityQuery(categories: [.completed])
        #expect(try await h.repository.deviceActivity(completed, in: nil).map(\.actor) == [.account("u-me")])
        #expect(h.server.requests.isEmpty, "nothing is asked of the server")

        let done = try #require(try await h.task(id))
        try await h.repository.perform(try #require(Command.uncomplete(done)))
        #expect(try await h.repository.deviceActivity(completed, in: nil).isEmpty)
    }

    @Test("An unknown account stays unknown: this device's change is not given to anyone")
    func unknownAccount() async throws {
        let h = try await Harness()
        try await h.create("Mine")
        #expect(try await h.repository.deviceActivity(ActivityQuery(), in: nil).map(\.actor) == [.unknown])
    }

    @Test("Occurrence records: a done one is a completion and no new task, a skipped one is neither")
    func occurrences() async throws {
        let h = try await Harness()
        for (id, skipped) in [("done", false), ("skipped", true)] {
            for (field, value) in [
                ("title", JSONValue.string("Water")), ("created_at", .number(5)), ("completed_at", .number(5)),
                ("series_id", .string("s1")), ("occurrence_date", .string("2026-03-11")), ("skipped", .bool(skipped)),
            ] { h.server.write(TaskID(id), field, value, ts: 5) }
        }
        await h.repository.refresh()
        let events = try await h.repository.deviceActivity(ActivityQuery(), in: nil)
        #expect(events.map { "\($0.entityID) \($0.kind.rawValue)" } == ["done completed"])
    }

    @Test("Another workspace's changes never show; a subtask and its project's name follow the parent")
    func isolation() async throws {
        let h = try await Harness()
        func seed(_ entity: String, _ id: String, _ fields: [String: JSONValue]) {
            for (field, value) in fields { h.server.write(entity, id, field, value, ts: 5) }
        }
        seed(
            "project", "site",
            ["name": .string("Website"), "workspace_id": .string("ws-work"), "created_at": .number(1)])
        seed("task", "ship", ["title": .string("Ship"), "project_id": .string("site"), "created_at": .number(2)])
        seed("task", "sub", ["title": .string("Sub"), "parent_id": .string("ship"), "created_at": .number(3)])
        seed("task", "home", ["title": .string("Home"), "created_at": .number(4)])
        await h.repository.refresh()
        try await Self.directory([Self.personal, Self.work], in: h.store)

        let atWork = try await h.repository.deviceActivity(ActivityQuery(), in: "ws-work")
        #expect(atWork.map(\.entityID) == ["sub", "ship", "site"])
        #expect(atWork.map(\.projectName) == ["Website", "Website", "Website"])
        #expect(try await h.repository.deviceActivity(ActivityQuery(), in: "ws-personal").map(\.entityID) == ["home"])
        #expect(
            try await h.repository.deviceActivity(ActivityQuery(), in: nil).map(\.entityID) == ["home"], "the default")
    }

    @Test("Comments name their author, a guest never the page's publisher; their text stays out")
    func comments() async throws {
        let h = try await Harness(userID: "u-me")
        h.server.write("t1", "title", .string("Paint"), ts: 1)
        h.server.write("t1", "created_at", .number(1), ts: 1)
        for (id, guest) in [("c1", JSONValue.null), ("c2", .string("Kim"))] {
            h.server.write("comment", id, "task_id", .string("t1"), ts: 2)
            h.server.write("comment", id, "author_id", .string("u-alex"), ts: 2)
            h.server.write("comment", id, "body", .string("secret"), ts: 2)
            h.server.write("comment", id, "created_at", .number(id == "c1" ? 10 : 20), ts: 2)
            h.server.write("comment", id, "guest_name", guest, ts: 2)
        }
        await h.repository.refresh()
        let events = try await h.repository.deviceActivity(ActivityQuery(categories: [.commented]), in: nil)
        #expect(events.map(\.actor) == [.guest("Kim"), .account("u-alex")])
        #expect(events.allSatisfy { $0.taskTitle == "Paint" && !"\($0)".contains("secret") })
    }
}

@Suite("FixtureRepository: activity")
struct FixtureActivityTests {
    @Test("No server; the facts it holds, in the workspace asked for, name only comment authors")
    func facts() async throws {
        let now = Fixtures.referenceDate
        let repository = FixtureRepository(
            projects: [Project(id: "site", name: "Website", position: 1, workspaceID: "ws-work")],
            tasks: [
                TaskItem(id: "open", title: "Open", projectID: "site", createdAt: now),
                TaskItem(
                    id: "done", title: "Done", completedAt: now.addingTimeInterval(60), createdAt: now),
            ],
            comments: [
                TaskComment(
                    id: "c1", taskID: "open", authorID: "u-alex", body: "Hi", createdAt: now.addingTimeInterval(30))
            ],
            calendar: Fixtures.referenceCalendar, now: { now },
            workspaces: [
                Workspace(id: "ws-personal", name: "Personal", isDefault: true), Workspace(id: "ws-work", name: "Work"),
            ])
        await #expect(throws: ActivityReportError.noServer) {
            _ = try await repository.activity(ActivityQuery(), in: nil, after: nil)
        }
        let work = try await repository.deviceActivity(ActivityQuery(), in: "ws-work")
        #expect(work.map(\.kind) == [.commented, .created])
        #expect(work.map(\.actor) == [.account("u-alex"), .unknown])
        let personal = try await repository.deviceActivity(ActivityQuery(), in: "ws-personal")
        #expect(personal.map(\.kind) == [.completed, .created])
        #expect(personal.allSatisfy { $0.taskID == "done" && $0.actor == .unknown })
    }
}
