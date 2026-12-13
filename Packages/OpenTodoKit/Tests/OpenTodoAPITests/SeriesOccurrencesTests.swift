import Foundation
import OpenTodoModel
import Testing
@testable import OpenTodoAPI

/// Issue #223: `GET /api/v1/tasks/{id}/occurrences` (upstream docs/api.md v1.15.0, "A series'
/// dates ahead"), read for the repair of a series that stands on a recorded date.
@Suite("OpenTodoClient: a series' dates")
struct SeriesOccurrencesTests {
    @Test("Sends the range and reads each occurrence's date, state and series")
    func readsTheAnswer() async throws {
        // The shape of upstream's example, with a record, a projection past a split, and
        // two entries this client cannot read.
        let body = """
            {"series_id":"s 1","rule":"every week","capped":false,"occurrences":[
              {"date":"2026-10-12","time":"18:00","state":"done","record_id":"r1","series_id":"s 1"},
              {"date":"2026-10-19","time":"18:00","state":"projected","series_id":"s 1"},
              {"date":"2026-10-26","state":"projected","series_id":"piece"},
              {"date":"26-11-02","state":"projected","series_id":"s 1"},
              {"date":"2026-11-09","series_id":"s 1"},
              {"date":"2026-11-16","state":"projected"}
            ]}
            """
        let transport = StubTransport([Reply.json(200, body)])
        let client = makeClient(transport)

        let answer = try await client.seriesOccurrences(
            of: "s 1", from: CalendarDay(year: 2026, month: 10, day: 12),
            to: CalendarDay(year: 2027, month: 10, day: 12))

        #expect(
            answer.occurrences == [
                .init(date: CalendarDay(year: 2026, month: 10, day: 12), state: "done", seriesID: "s 1"),
                .init(date: CalendarDay(year: 2026, month: 10, day: 19), state: "projected", seriesID: "s 1"),
                .init(date: CalendarDay(year: 2026, month: 10, day: 26), state: "projected", seriesID: "piece"),
                .init(date: CalendarDay(year: 2026, month: 11, day: 16), state: "projected", seriesID: nil),
            ])
        let request = try #require(transport.requests.first)
        #expect(request.method == .get)
        #expect(request.url.path == "/api/v1/tasks/s 1/occurrences")
        #expect(request.url.query == "from=2026-10-12&to=2027-10-12")
    }

    @Test("A refusal is passed on")
    func refusal() async throws {
        let client = makeClient(StubTransport([Reply.openTodoError(400, "not_recurring")]))

        await #expect(throws: OpenTodoRefusal(statusCode: 400, code: "not_recurring", message: "m")) {
            _ = try await client.seriesOccurrences(
                of: "s", from: CalendarDay(year: 2026, month: 1, day: 1), to: CalendarDay(year: 2026, month: 1, day: 2))
        }
    }
}
