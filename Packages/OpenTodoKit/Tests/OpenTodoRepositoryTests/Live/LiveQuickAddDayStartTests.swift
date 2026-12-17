import Foundation
import OpenTodoFeatures
import OpenTodoFixtures
import OpenTodoModel
import Testing
@testable import OpenTodoRepository

/// Finding D-1: both Quick Add parsers take "today" from the account's synced day start,
/// so the date chip does not jump when the server's answer arrives.
@Suite("Quick Add: the device and the server read today from the account's day start", .timeLimit(.minutes(2)))
struct LiveQuickAddDayStartTests {
    @Test("Before the day start, the parse route is sent the account's day, as the device reads it")
    func serverParseUsesAccountDay() async throws {
        let h = try await Harness()
        // An open list stream, as in the app: the repository reads the synced day start
        // while one is open.
        let today = h.repository.today()
        _ = await firstValue(from: today)
        h.server.write("user_prefs", "me", "day_start", .string("04:00"), ts: 5)
        await h.repository.refresh()
        for _ in 0..<1_000 where h.repository.dayStartMinutes != 240 { try await Task.sleep(for: .milliseconds(5)) }
        try #require(h.repository.dayStartMinutes == 240)

        let calendar = Fixtures.referenceCalendar
        // 01:30 on Thursday 12 March in Berlin: with a 04:00 day start it is still Wednesday.
        let night = try #require(
            calendar.date(from: DateComponents(year: 2026, month: 3, day: 12, hour: 1, minute: 30)))
        let march11 = CalendarDay(year: 2026, month: 3, day: 11)

        let local = LocalQuickAddParser(repository: h.repository, calendar: calendar, now: { night })
        let localResult = try #require(try await local.parse("Call Anna today"))
        #expect(
            localResult.tokens.contains { $0.value == .due(.allDay(march11)) },
            "the device's reading: today is 11 March")

        let server = ServerQuickAddParser(repository: h.repository, calendar: calendar, now: { night })
        _ = try await server.answer(for: "Call Anna today")
        let sent = h.server.state.withLock { $0.quickAddParses }
        #expect(sent.last?["today"] == "2026-03-11", "sent to the parse route: \(sent)")
        #expect(sent.last?["now"] == "01:30", "the device's clock: \(sent)")
    }
}
