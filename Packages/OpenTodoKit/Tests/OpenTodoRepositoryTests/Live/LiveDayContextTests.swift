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

    @Test("Upcoming's today and day start follow a synced day start while the list is open")
    @MainActor
    func upcoming() async throws {
        let changes = ManualDayChanges()
        let h = try await Harness(.sqlite, dayChanges: changes.signal)
        let lists = TaskLists(repository: h.repository, now: { Self.night }, calendar: Self.calendar)
        let model = lists.upcoming
        let run = Task { await model.run() }
        defer { run.cancel() }
        #expect(await eventually { model.hasLoaded })
        #expect(model.today == Self.thursday)
        #expect(model.dayStartMinutes == 0)
        // Upcoming's rows and the model's day context.
        #expect(await eventually { changes.activeSubscriberCount >= 2 })

        try await syncDayStart(h)

        #expect(await eventually { model.today == Self.wednesday }, "Upcoming's today: \(model.today)")
        #expect(model.dayStartMinutes == 240)
        #expect(model.stripDays.first?.day == Self.thursday)
    }

    @Test("The Completed headings follow a synced day start while the list is open")
    @MainActor
    func completed() async throws {
        let changes = ManualDayChanges()
        // Completed at 01:00 on Thursday: Today with midnight, Today as well with 04:00 (it
        // is still Wednesday then), but under Wednesday's heading.
        var done = TaskItem(id: "done", title: "Synthetic done task", createdAt: Fixtures.referenceDate)
        done.completedAt = Self.night.addingTimeInterval(-60 * 60)
        let h = try await Harness(.sqlite, tasks: [done], dayChanges: changes.signal)
        let lists = TaskLists(repository: h.repository, now: { Self.night }, calendar: Self.calendar)
        let model = lists.completedModel()
        let run = Task { await model.run() }
        defer { run.cancel() }
        #expect(await eventually { model.hasLoaded && changes.activeSubscriberCount >= 1 })
        #expect(model.today == Self.thursday)
        #expect(model.days.map(\.day) == [Self.thursday])

        try await syncDayStart(h)

        #expect(await eventually { model.today == Self.wednesday }, "Completed's today: \(model.today)")
        #expect(model.days.map(\.day) == [Self.wednesday])
        #expect(model.days.first.map { CompletedSchedule.title(for: $0.day, today: model.today) } == .today)
    }

    @Test("Reporting's periods follow a synced day start")
    @MainActor
    func reporting() async throws {
        let h = try await Harness(.sqlite)
        let lists = TaskLists(repository: h.repository, now: { Self.night }, calendar: Self.calendar)
        let model = lists.reportingModel(calendar: Self.calendar)
        #expect(model.today == Self.thursday)

        try await syncDayStart(h)

        #expect(model.today == Self.wednesday)
        model.period = .today
        // The period is Wednesday by the account's day: from 04:00 on Wednesday to 04:00 on
        // Thursday, both by the same day start.
        #expect(model.query.from == Self.calendar.date(byAdding: .hour, value: -22, to: Self.night))
        #expect(model.query.until == Self.calendar.date(byAdding: .hour, value: 2, to: Self.night))
    }

    @Test("Both Quick Add parsers, made before the day start synced, read today from it afterwards")
    func quickAddParsers() async throws {
        let h = try await Harness()
        let night = Self.night
        let local = LocalQuickAddParser(repository: h.repository, calendar: Self.calendar, now: { night })
        let server = ServerQuickAddParser(repository: h.repository, calendar: Self.calendar, now: { night })
        let before = try #require(try await local.parse("Call Anna today"))
        #expect(before.tokens.contains { $0.value == .due(.allDay(Self.thursday)) })

        // An open list, as in the app: the repository reads the synced day start then.
        _ = await firstValue(from: h.repository.today())
        try await syncDayStart(h)

        let after = try #require(try await local.parse("Call Anna today"))
        #expect(after.tokens.contains { $0.value == .due(.allDay(Self.wednesday)) }, "the device: \(after.tokens)")
        _ = try await server.answer(for: "Call Anna today")
        let sent = h.server.state.withLock { $0.quickAddParses }
        #expect(sent.last?["today"] == "2026-03-11", "sent to the parse route: \(sent)")
    }
}
