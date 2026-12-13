import Foundation
import OpenTodoModel
import Testing
@testable import OpenTodoAPI

/// Issue #313: `POST /api/v1/quick-add/parse`, against answers produced by upstream
/// v1.15.0's route code (Fixtures/quick-add-parse-v1.15.0.json).
@Suite("Quick-add parse route")
struct QuickAddParseTests {
    /// One entry of the fixture: the line as sent and the answer's raw JSON.
    struct Recorded {
        var line: String
        var answer: Data
    }

    static func recorded() throws -> [Recorded] {
        guard
            let url = Bundle.module.url(
                forResource: "quick-add-parse-v1.15.0", withExtension: "json", subdirectory: "Fixtures")
        else { throw Fixture.FixtureError.missing("quick-add-parse-v1.15.0.json") }
        let entries = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [[String: Any]])
        return try entries.map { entry in
            Recorded(
                line: try #require(entry["line"] as? String),
                answer: try JSONSerialization.data(withJSONObject: try #require(entry["answer"])))
        }
    }

    static func answer(for line: String) throws -> Data {
        try #require(try recorded().first { $0.line == line }).answer
    }

    @Test("Every recorded answer decodes")
    func everyAnswerDecodes() throws {
        let entries = try Self.recorded()
        #expect(entries.count >= 15)
        for entry in entries {
            #expect(throws: Never.self, "\(entry.line)") {
                _ = try JSONDecoder().decode(QuickAddParseAnswer.self, from: entry.answer)
            }
        }
    }

    @Test("Date and time, priority and project: fields and chips as the route writes them")
    func fullLine() throws {
        let answer = try JSONDecoder().decode(
            QuickAddParseAnswer.self, from: try Self.answer(for: "Call Anna tomorrow 3pm p1 #Work"))
        #expect(answer.title == "Call Anna")
        #expect(answer.fields.due == .floating(CalendarDay(year: 2026, month: 12, day: 11), hour: 15))
        #expect(answer.fields.priority == 1)
        #expect(answer.fields.projectID == ProjectID("00000000-0000-4000-8000-00000000000a"))
        #expect(answer.fields.recurrence == nil)
        #expect(answer.chips.map(\.kind) == ["due", "priority", "project"])
        #expect(answer.chips.map(\.start) == [10, 23, 26])
        #expect(answer.chips.map(\.end) == [18, 25, 31])
        #expect(answer.unmatched.isEmpty)
    }

    @Test("A repeat phrase sets recurrence and the first date, with a recurrence chip")
    func recurrence() throws {
        let answer = try JSONDecoder().decode(
            QuickAddParseAnswer.self, from: try Self.answer(for: "Team lunch every mon, wed, fri"))
        #expect(answer.fields.recurrence == "every monday, wednesday, friday")
        #expect(answer.fields.due == .allDay(CalendarDay(year: 2026, month: 12, day: 11)))
        #expect(answer.chips.map(\.kind) == ["recurrence"])
    }

    @Test("Fields of unexpected types are absent; the others stay")
    func lenientFields() throws {
        let body = #"""
            {"title":"x","fields":{"due":{"date":"tomorrow"},"priority":"high","project_id":7,\#
            "recurrence":"every day","labels":[{"name":"call"}]},\#
            "chips":[{"kind":"due","text":"t","start":0,"end":1},{"kind":"odd"}],"unmatched":[],"origin":null}
            """#
        let answer = try JSONDecoder().decode(QuickAddParseAnswer.self, from: Data(body.utf8))
        #expect(answer.fields == .init(recurrence: "every day"))
        #expect(answer.chips == [.init(kind: "due", text: "t", start: 0, end: 1)])
        let priorityFive = #"{"title":"x","fields":{"priority":5},"chips":[]}"#
        let five = try JSONDecoder().decode(QuickAddParseAnswer.self, from: Data(priorityFive.utf8))
        #expect(five.fields.priority == nil)
    }

    @Test("The request: POST with line, today and now only, the app's credentials, nothing else")
    func request() async throws {
        let reply = String(decoding: try Self.answer(for: "Buy milk"), as: UTF8.self)
        let transport = StubTransport([Reply.json(200, reply)])
        let answer = try await makeClient(transport).parseQuickAdd(
            "Buy milk", today: CalendarDay(year: 2026, month: 12, day: 10), now: WallTime(hour: 9, minute: 5))
        #expect(answer.title == "Buy milk")
        let request = try #require(transport.requests.first)
        #expect(request.method == .post)
        #expect(request.url.path == "/api/v1/quick-add/parse")
        #expect(request.headers["authorization"] == "Bearer \(testToken.exposedValue)")
        #expect(request.headers["cf-access-token"] == testAccessJWT.exposedValue)
        #expect(request.headers["content-type"] == "application/json")
        let body = try JSONDecoder().decode([String: String].self, from: try #require(request.body))
        #expect(body == ["line": "Buy milk", "today": "2026-12-10", "now": "09:05"])
    }

    @Test("The account can use the device language when parsing German")
    func germanRequest() async throws {
        let reply = String(decoding: try Self.answer(for: "jeden Montag"), as: UTF8.self)
        let transport = StubTransport([Reply.json(200, reply)])
        let client = OpenTodoClient(server: testServer, transport: transport, auth: NoAuth(), preferredLanguage: "de-DE")
        let answer = try await client.parseQuickAdd(
            "jeden Montag", today: CalendarDay(year: 2026, month: 12, day: 10), now: WallTime(hour: 9, minute: 30))
        let request = try #require(transport.requests.first)
        #expect(request.headers["accept-language"] == "de-DE")
        let body = try JSONDecoder().decode([String: String].self, from: try #require(request.body))
        #expect(body == ["line": "jeden Montag", "today": "2026-12-10", "now": "09:30"])
        #expect(answer.fields.recurrence == "every monday")
        #expect(answer.chips.map(\.kind) == ["recurrence"])
    }

    @Test("429 is thrown at once, never retried")
    func rateLimitedNotRetried() async throws {
        let transport = StubTransport(always: Reply.openTodoError(429, "rate_limited"))
        let sleeps = SleepRecorder()
        let error = await caught {
            _ = try await makeClient(transport, sleeps: sleeps).parseQuickAdd(
                "Buy milk", today: CalendarDay(year: 2026, month: 12, day: 10), now: WallTime(hour: 9))
        }
        #expect(error as? AppError == .rateLimited(retryAfter: nil))
        #expect(transport.requests.count == 1)
        #expect(sleeps.recorded.isEmpty)
    }

    @Test("A redirect to Cloudflare Access is classified, not followed")
    func accessRedirect() async throws {
        let transport = StubTransport(always: Reply.fixture("access-gate"))
        let error = await caught {
            _ = try await makeClient(transport).parseQuickAdd(
                "Buy milk", today: CalendarDay(year: 2026, month: 12, day: 10), now: WallTime(hour: 9))
        }
        #expect(error as? AppError == .accessGate)
        #expect(transport.requests.count == 1)
    }

    @Test("400 invalid_input is a refusal; a body that is not the answer is a contract failure")
    func refusals() async throws {
        let refused = await caught {
            _ = try await makeClient(StubTransport(always: Reply.openTodoError(400, "invalid_input"))).parseQuickAdd(
                "x", today: CalendarDay(year: 2026, month: 12, day: 10), now: WallTime(hour: 9))
        }
        #expect((refused as? OpenTodoRefusal)?.code == "invalid_input")
        let broken = await caught {
            _ = try await makeClient(StubTransport(always: Reply.json(200, #"{"title":"x"}"#))).parseQuickAdd(
                "x", today: CalendarDay(year: 2026, month: 12, day: 10), now: WallTime(hour: 9))
        }
        #expect(broken as? AppError == .contract())
    }
}
