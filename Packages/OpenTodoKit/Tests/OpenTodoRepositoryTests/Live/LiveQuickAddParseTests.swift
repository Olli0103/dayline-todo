import Foundation
import OpenTodoAPI
import OpenTodoFixtures
import OpenTodoModel
import Testing
@testable import OpenTodoRepository

/// Issue #313: Quick Add's parse route through the account's repository, with the route's
/// budget of 60 requests a minute per account, against the fake server.
@Suite("LiveRepository: Quick Add's parse route")
struct LiveQuickAddParseTests {
    private let today = CalendarDay(year: 2026, month: 12, day: 10)
    private let now = WallTime(hour: 9, minute: 30)

    private static let answer = #"""
        {"title":"Call Anna","fields":{"due":{"date":"2026-12-11","time":"15:00"},"priority":1},\#
        "chips":[{"kind":"due","text":"Fri 11 Dec 15:00","start":10,"end":18},\#
        {"kind":"priority","text":"P1","start":23,"end":25}],"unmatched":[],"origin":null}
        """#

    @Test("The line, today and now go to the route; the answer comes back; nothing is synced")
    func parses() async throws {
        let h = try await Harness()
        h.server.update { $0.quickAddAnswer = Self.answer }
        let parsed = try await h.repository.parseQuickAdd("Call Anna tomorrow 3pm p1", today: today, now: now)
        let answer = try #require(parsed)
        #expect(answer.title == "Call Anna")
        #expect(answer.fields.priority == 1)
        let sent = h.server.state.withLock { $0.quickAddParses }
        #expect(sent == [["line": "Call Anna tomorrow 3pm p1", "today": "2026-12-10", "now": "09:30"]])
        #expect(h.server.requests == ["POST /api/v1/quick-add/parse"])
    }

    @Test("A blank line and one over 2,000 characters are not sent")
    func notSent() async throws {
        let h = try await Harness()
        #expect(try await h.repository.parseQuickAdd("   ", today: today, now: now) == nil)
        let long = String(repeating: "a", count: 2_001)
        #expect(try await h.repository.parseQuickAdd(long, today: today, now: now) == nil)
        #expect(await h.repository.quickAddParseFailures.isEmpty)
        #expect(h.server.requests.isEmpty)
    }

    @Test("At most 60 requests a minute: the 61st is refused on the device, and sent once the minute has passed")
    func budget() async throws {
        let h = try await Harness()
        for second in 0..<60 {
            _ = try await h.repository.parseQuickAdd("Line \(second)", today: today, now: now)
            h.clock.advance(by: 0.5)
        }
        #expect(h.server.requests.count == 60)
        await #expect(throws: AppError.rateLimited(retryAfter: 30)) {
            _ = try await h.repository.parseQuickAdd("One more", today: today, now: now)
        }
        #expect(h.server.requests.count == 60, "nothing is sent over the budget")
        h.clock.advance(by: 30)
        _ = try await h.repository.parseQuickAdd("One more", today: today, now: now)
        #expect(h.server.requests.count == 61)
    }

    @Test("After the server's 429 nothing is sent for a minute (it sends no Retry-After)")
    func serverRefusal() async throws {
        let h = try await Harness()
        h.server.update { $0.quickAddParseError = (429, "rate_limited") }
        await #expect(throws: AppError.rateLimited(retryAfter: nil)) {
            _ = try await h.repository.parseQuickAdd("Line", today: today, now: now)
        }
        #expect(h.server.requests.count == 1, "never retried")
        h.server.update { $0.quickAddParseError = nil }
        h.clock.advance(by: 59)
        await #expect(throws: AppError.rateLimited(retryAfter: 1)) {
            _ = try await h.repository.parseQuickAdd("Line", today: today, now: now)
        }
        #expect(h.server.requests.count == 1)
        h.clock.advance(by: 1)
        _ = try await h.repository.parseQuickAdd("Line", today: today, now: now)
        #expect(await h.repository.quickAddParseFailures == [.rateLimited: 2])
        #expect(h.server.requests.count == 2)
    }

    @Test("Offline and behind the Access gate the error is thrown and nothing is stored")
    func offline() async throws {
        let h = try await Harness()
        h.server.update { $0.network = .offline }
        await #expect(throws: AppError.offline) {
            _ = try await h.repository.parseQuickAdd("Line", today: today, now: now)
        }
        h.server.update { $0.network = .accessGate }
        await #expect(throws: AppError.accessGate) {
            _ = try await h.repository.parseQuickAdd("Line", today: today, now: now)
        }
        #expect(await h.repository.quickAddParseFailures == [.offline: 1, .accessGate: 1])
        #expect(try await h.outbox().isEmpty)
    }

    @Test("A cancelled parse does not count as a failure")
    func cancelled() async throws {
        let h = try await Harness()
        let attempt = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await h.repository.parseQuickAdd("Invented line", today: today, now: now)
        }
        await #expect(throws: CancellationError.self) { _ = try await attempt.value }
        #expect(await h.repository.quickAddParseFailures.isEmpty)
        #expect(h.server.requests.isEmpty)
    }

    @Test("Malformed answers and server refusals have distinct counters")
    func failureCounts() async throws {
        let h = try await Harness()
        h.server.update { $0.quickAddAnswer = "{}" }
        await #expect(throws: AppError.contract()) {
            _ = try await h.repository.parseQuickAdd("Invented line", today: today, now: now)
        }
        h.server.update { $0.quickAddParseError = (500, "internal") }
        await #expect(throws: AppError.server(statusCode: 500)) {
            _ = try await h.repository.parseQuickAdd("Invented line", today: today, now: now)
        }
        #expect(await h.repository.quickAddParseFailures == [.decode: 1, .server: 1])
    }
}
