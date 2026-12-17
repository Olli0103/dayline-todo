import Foundation
@testable import OpenTodoFeatures
import OpenTodoFixtures
import OpenTodoModel
import Testing
@testable import OpenTodoRepository

/// Every reader of the account's day takes it from one ``DayContext`` source on the
/// repository (`Repository.dayContexts`, audit e8a3454 structure recommendation 5.1), so a
/// day start that a sync run brings reaches each of them without a new list, model or
/// parser: Upcoming, the Completed headings, Reporting and both Quick Add parsers.
///
/// The models run on their own clock at 02:00 on Thursday 12 March in Berlin. With
/// midnight that is Thursday; once the account's 04:00 day start has synced it is still
/// Wednesday.
@Suite("LiveRepository: readers follow the account's day context", .timeLimit(.minutes(2)))
struct LiveDayContextTests {
    private static let calendar = Fixtures.referenceCalendar
    private static let night = calendar.date(from: DateComponents(year: 2026, month: 3, day: 12, hour: 2))!
    private static let wednesday = CalendarDay(year: 2026, month: 3, day: 11)
    private static let thursday = CalendarDay(year: 2026, month: 3, day: 12)

    /// Polls `predicate` until it holds, for at most 20 s (loaded CI Macs).
    @MainActor
    private func eventually(_ predicate: () -> Bool) async -> Bool {
        let end = ContinuousClock.now.advanced(by: .seconds(20))
        while !predicate() && ContinuousClock.now < end {
            try? await Task.sleep(for: .milliseconds(5))
        }
        return predicate()
    }

    /// Syncs a 04:00 day start into `h`'s repository, again until the repository applies it
    /// (a run before the readers subscribed is not signalled to them, but the next one is
    /// not needed then either: they read the value when they start).
    private func syncDayStart(_ h: Harness) async throws {
        h.server.write("user_prefs", "me", "day_start", .string("04:00"), ts: 5)
        await h.repository.refresh()
        for _ in 0..<1_000 where h.repository.dayStartMinutes != 240 { try await Task.sleep(for: .milliseconds(5)) }
        try #require(h.repository.dayStartMinutes == 240)
    }

    @Test("The repository's day contexts send a new context once a sync run brought a day start")
    func source() async throws {
        let changes = ManualDayChanges()
        let h = try await Harness(.sqlite, dayChanges: changes.signal)
        let night = Self.night
        let source = h.repository.dayContexts(calendars: .fixed(Self.calendar), now: { night })
        var updates = source.updates().makeAsyncIterator()
        let first = await updates.next()
        #expect(first?.today == Self.thursday)
        #expect(first?.dayStartMinutes == 0)
        while changes.activeSubscriberCount < 1 { try await Task.sleep(for: .milliseconds(2)) }

        try await syncDayStart(h)

        let moved = await updates.next()
        #expect(moved?.today == Self.wednesday, "the source after the sync run: \(String(describing: moved))")
        #expect(moved?.dayStartMinutes == 240)
        #expect(moved?.nextDayStart == Self.calendar.date(byAdding: .hour, value: 2, to: Self.night))
    }
}
