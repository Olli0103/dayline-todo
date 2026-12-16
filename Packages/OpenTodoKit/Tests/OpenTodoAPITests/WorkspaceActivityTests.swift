import Foundation
import OpenTodoModel
import Testing
@testable import OpenTodoAPI

@Suite("GET /api/v1/workspaces/{id}/activity")
struct WorkspaceActivityTests {
    /// The shape of upstream docs/api.md v1.15.0, with the raw JSON values the server puts
    /// into `changes`.
    private static let answer = """
        {"events":[
          {"id":"op-6","kind":"assigned","actor":"u-alex","actorName":"Alex","entity":"task","entityId":"t1","taskId":"t1",\
        "taskTitle":"Buy paint","projectId":"p1","projectName":"Home","ts":1760090506000,"opIds":["op-6"],\
        "changes":[{"field":"assignee_id","from":null,"to":"u-me"}]},
          {"id":"op-5","kind":"completed","actor":"u-me","actorName":"Public link","device":"public:l1","entity":"task",\
        "entityId":"t2","taskId":"t2","taskTitle":"Milk","ts":1760090505000,"opIds":["op-5"],\
        "changes":[{"field":"completed_at","from":null,"to":1760090505000}]},
          {"id":"op-4","kind":"time_tracked","actor":"u-me","actorName":"Robin","entity":"time_entry","entityId":"e1",\
        "taskId":"t1","ts":1760090504000,"opIds":[],"changes":[],"minutes":42},
          {"id":"broken","kind":"edited"},
          {"id":"op-3","kind":"created","actor":"u-me","entity":"task","entityId":"occ-1","taskId":"occ-1","ts":1760090503000,\
        "opIds":[],"changes":[{"field":"completed_at","from":null,"to":1760090503000},{"field":"created_at","from":null,\
        "to":1760090503000},{"field":"due","from":null,"to":{"date":"2026-10-10"}},{"field":"series_id","from":null,"to":"s1"}]},
          {"id":"op-2","kind":"created","actor":"u-me","entity":"task","entityId":"occ-2","taskId":"occ-2","ts":1760090502000,\
        "opIds":[],"changes":[{"field":"completed_at","from":null,"to":1760090502000},{"field":"series_id","from":null,"to":"s1"},\
        {"field":"skipped","from":null,"to":true}]}
        ],"more":true,"cursor":"1760090502000:op-2"}
        """

    @Test("Attribution, links and values are the server's; one odd event does not hide the others")
    func decodes() async throws {
        let client = makeClient(StubTransport([Reply.json(200, Self.answer)]))
        let page = try await client.workspaceActivity("ws-1", query: ActivityQuery())
        #expect(page.events.map(\.id) == ["op-6", "op-5", "op-4", "op-3", "op-2"])
        #expect(page.next == ActivityCursor(workspaceID: "ws-1", value: "1760090502000:op-2"))

        let assigned = page.events[0]
        #expect(assigned.actor == .account("u-alex") && assigned.actorName == "Alex")
        #expect(assigned.assigneeID == "u-me")
        #expect(assigned.taskID == "t1" && assigned.taskTitle == "Buy paint")
        #expect(assigned.projectID == "p1" && assigned.projectName == "Home")
        #expect(assigned.date == Date(timeIntervalSince1970: 1_760_090_506))

        #expect(page.events[1].actor == .publicLink, "not the link's creator")
        #expect(page.events[1].projectID == nil, "the Inbox")
        #expect(page.events[2].minutes == 42)
    }

    @Test("A finished occurrence the server calls created is a completion, a skipped one is not")
    func occurrences() async throws {
        let client = makeClient(StubTransport([Reply.json(200, Self.answer)]))
        let page = try await client.workspaceActivity("ws-1", query: ActivityQuery(categories: [.completed]))
        #expect(page.events.map(\.id) == ["op-5", "op-3"])
    }

    @Test("The filters go to the server: inclusive milliseconds, one project, one person, a superset of the kinds")
    func request() async throws {
        let transport = StubTransport([Reply.json(200, #"{"events":[],"more":false}"#)])
        let query = ActivityQuery(
            from: Date(timeIntervalSince1970: 1_000), until: Date(timeIntervalSince1970: 2_000),
            project: .project("p1"), actor: "u-alex", categories: [.time, .completed])
        let page = try await makeClient(transport).workspaceActivity("ws/1", query: query, cursor: "5:op", limit: 900)
        #expect(page == ActivityPage(events: []))
        let request = try #require(transport.requests.first)
        #expect(request.method == .get && request.body == nil)
        #expect(Origin(request.url) == testServer.origin)
        #expect(request.url.absoluteString.contains("/api/v1/workspaces/ws%2F1/activity?"))
        let items = try #require(URLComponents(url: request.url, resolvingAgainstBaseURL: false)?.queryItems)
        #expect(
            Dictionary(items.map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { $1 }) == [
                "limit": "200", "cursor": "5:op", "from": "1000000", "to": "1999999", "project": "p1",
                "actor": "u-alex", "kind": "completed,created,time",
            ])
    }

    @Test("The Inbox has no server filter: the page keeps its events and its cursor goes on")
    func inbox() async throws {
        let transport = StubTransport([Reply.json(200, Self.answer)])
        let page = try await makeClient(transport).workspaceActivity("ws-1", query: ActivityQuery(project: .inbox))
        #expect(page.events.map(\.id) == ["op-5", "op-4", "op-3", "op-2"])
        #expect(page.next != nil)
        #expect(transport.requests.first?.url.query?.contains("project") == false)
    }

    @Test("A refusal stays one; an answer of another shape is a contract failure")
    func failures() async {
        let missing = makeClient(StubTransport([Reply.openTodoError(404, "not_found")]))
        let refusal = await caught { _ = try await missing.workspaceActivity("ws-1", query: ActivityQuery()) }
        #expect((refusal as? OpenTodoRefusal)?.code == .notFound)
        let odd = makeClient(StubTransport([Reply.json(200, #"{"rows":[]}"#)]))
        let contract = await caught { _ = try await odd.workspaceActivity("ws-1", query: ActivityQuery()) }
        #expect(contract as? AppError == .contract())
    }
}
