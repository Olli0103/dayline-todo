import Foundation
import OpenTodoModel
import Testing
@testable import OpenTodoAPI

@Suite("Client: lenient lists")
struct LenientListTests {
    private static let good = #"{"id":"t1","title":"Water the plants","created_at":1765000000000,"position":1}"#

    @Test("A malformed task is skipped and reported; the others are returned")
    func malformedTask() async throws {
        let body = #"""
            {"tasks":[\#(Self.good),
            {"id":"t2","title":"Bad date","due":{"date":"2026-02-30"}},
            {"id":"t3","title":"Bad type","completed_at":"yesterday"},
            {"title":"No id"},
            7,
            {"id":"t4","title":"Fine too"}]}
            """#
        let transport = StubTransport([Reply.json(200, body), Reply.json(200, body)])
        let client = makeClient(transport)

        let list = try await client.taskList()
        #expect(list.items.map(\.id) == ["t1", "t4"])
        #expect(
            list.skipped == [
                SkippedListItem(index: 1, id: "t2", field: "due.date"),
                SkippedListItem(index: 2, id: "t3", field: "completed_at"),
                SkippedListItem(index: 3, id: nil, field: "id"),
                SkippedListItem(index: 4, id: nil, field: ""),
            ])
        // The plain call is lenient too.
        #expect(try await client.tasks().map(\.id) == ["t1", "t4"])
    }

    @Test("A malformed project is skipped and reported")
    func malformedProject() async throws {
        let body = #"{"projects":[{"id":"p1","name":"Home"},{"id":"p2","name":42},{"id":"p3"}]}"#
        let transport = StubTransport([Reply.json(200, body)])
        let list = try await makeClient(transport).projectList()
        #expect(list.items.map(\.id) == ["p1", "p3"])
        #expect(list.skipped == [SkippedListItem(index: 1, id: "p2", field: "name")])
    }

    @Test("A body that is not a list is still a contract failure")
    func notAList() async throws {
        for body in [#"{"tasks":{}}"#, #"{"items":[]}"#, "[]"] {
            let transport = StubTransport([Reply.json(200, body)])
            let error = await caught { _ = try await makeClient(transport).taskList() }
            #expect(error as? AppError == .contract())
        }
    }

    @Test("A skipped item's description carries no values")
    func description() {
        let item = SkippedListItem(index: 3, id: "t9", field: "due.date")
        #expect(item.description == "SkippedListItem(index: 3, id: t9, field: due.date)")
    }
}
