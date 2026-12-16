import Foundation
import OpenTodoAPI
import OpenTodoFixtures
import OpenTodoModel
import Testing
@testable import OpenTodoRepository

/// Today, Upcoming and the counts follow the account's synced day start
/// (`user_prefs.day_start`, WP-24): "with 04:00, at 01:30 Thursday it is still Wednesday"
/// (server-contract.md, "Day start").
@Suite("LiveRepository: day start")
struct LiveDayStartTests {
    let calendar = Fixtures.referenceCalendar

    /// A repository whose clock reads 02:00 on the day after the reference date, with one
    /// task due on the reference date and one due the day after.
    func harness(_ kind: StoreKind) async throws -> (Harness, yesterday: TaskID, today: TaskID) {
        let h = try await Harness(kind)
        let reference = CalendarDay(Fixtures.referenceDate, in: calendar)
        let (yesterday, _) = try await h.create("Due on the reference day", due: .allDay(reference))
        let (today, _) = try await h.create("Due the day after", due: .allDay(reference.adding(days: 1)))
        let twoAM = try #require(
            calendar.date(byAdding: .hour, value: 26, to: calendar.startOfDay(for: Fixtures.referenceDate)))
        h.clock.advance(by: twoAM.timeIntervalSince(Fixtures.referenceDate))
        return (h, yesterday, today)
    }

    @Test("Without a synced day start the day begins at midnight", arguments: StoreKind.allCases)
    func midnight(kind: StoreKind) async throws {
        let (h, yesterday, today) = try await harness(kind)
        await h.repository.refresh()
        #expect(h.repository.dayStartMinutes == 0)
        let buckets = await firstValue(from: h.repository.today())
        #expect(buckets?.overdue.map(\.id) == [yesterday])
        #expect(buckets?.today.map(\.id) == [today])
    }

    @Test("Before the synced day start it is still the previous day", arguments: StoreKind.allCases)
    func beforeDayStart(kind: StoreKind) async throws {
        let (h, yesterday, today) = try await harness(kind)
        let todayStream = h.repository.today()
        let upcoming = h.repository.upcoming()
        let counts = h.repository.openTaskCounts()
        #expect(await firstValue(from: todayStream) { $0.overdue.map(\.id) == [yesterday] } != nil)

        h.server.write("user_prefs", "me", "day_start", .string("04:30"), ts: 5)
        await h.repository.refresh()

        // The streams that were already open move over without any task change.
        let buckets = await firstValue(from: todayStream) { $0.overdue.isEmpty }
        #expect(buckets?.today.map(\.id) == [yesterday])
        #expect(h.repository.dayStartMinutes == 270)
        // The When picker and Quick Add read it through the protocol (issue #139).
        let repository: any Repository = h.repository
        #expect(repository.dayStartMinutes == 270)
        let days = await firstValue(from: upcoming) { !$0.isEmpty }
        #expect(days?.first?.tasks.map(\.id) == [today])
        let counted = await firstValue(from: counts) { $0.overdue == 0 }
        #expect(counted?.today == 1)
        // A stream opened later starts with the day start applied.
        #expect(await firstValue(from: h.repository.today())?.today.map(\.id) == [yesterday])
    }

    @Test("A sync run after the day start has passed moves Today to the new day")
    func afterDayStart() async throws {
        let (h, yesterday, today) = try await harness(.sqlite)
        h.server.write("user_prefs", "me", "day_start", .string("04:30"), ts: 5)
        await h.repository.refresh()
        let stream = h.repository.today()
        #expect(await firstValue(from: stream) { $0.today.map(\.id) == [yesterday] } != nil)

        // 05:00: no timer fired (the day-change signal is `.never` here), but the next run does.
        h.clock.advance(by: 3 * 60 * 60)
        await h.repository.refresh()
        let buckets = await firstValue(from: stream) { $0.today.map(\.id) == [today] }
        #expect(buckets?.overdue.map(\.id) == [yesterday])
    }

    @Test("The week ahead for the Watch and the widgets counts from the account's day", arguments: StoreKind.allCases)
    func weekAhead(kind: StoreKind) async throws {
        let (h, yesterday, today) = try await harness(kind)
        let reference = CalendarDay(Fixtures.referenceDate, in: calendar)
        let (last, _) = try await h.create("Due in six days", due: .allDay(reference.adding(days: 6)))
        let (beyond, _) = try await h.create("Due in seven days", due: .allDay(reference.adding(days: 7)))
        let stream = h.repository.todayAhead(days: 6)
        // At 02:00 without a day start it is the day after the reference day already.
        let midnight = try #require(await firstValue(from: stream) { $0.tasks.count == 4 })
        #expect(midnight.through == reference.adding(days: 7))
        #expect(Set(midnight.tasks.map(\.id)) == [yesterday, today, last, beyond])

        h.server.write("user_prefs", "me", "day_start", .string("04:30"), ts: 5)
        await h.repository.refresh()
        let ahead = try #require(await firstValue(from: stream) {
            // A list read just before the new day start arrived may still come first.
            $0.through == reference.adding(days: 6) && $0.tasks.count == 3
        })
        #expect(Set(ahead.tasks.map(\.id)) == [yesterday, today, last])
        let buckets = ahead.buckets(
            now: DayStart(minutes: 270).accountTime(h.clock.now, in: calendar), calendar: calendar)
        #expect(buckets.today.map(\.id) == [yesterday])
    }

    /// Completes a task at 22:00 on the reference day and moves the clock to 02:00 the
    /// next morning (issue #139).
    func completedLastEvening(_ kind: StoreKind) async throws -> (Harness, TaskID) {
        let h = try await Harness(kind)
        let (id, _) = try await h.create("Done last evening")
        let midnight = calendar.startOfDay(for: Fixtures.referenceDate)
        let evening = try #require(calendar.date(byAdding: .hour, value: 22, to: midnight))
        h.clock.advance(by: evening.timeIntervalSince(h.clock.now))
        try await h.repository.perform(.complete(try #require(try await h.task(id)), at: h.clock.now))
        h.clock.advance(by: 4 * 60 * 60)
        return (h, id)
    }

    @Test("Completed today: last evening's completions stay until the day start", arguments: StoreKind.allCases)
    func completedTodayBeforeDayStart(kind: StoreKind) async throws {
        let (h, done) = try await completedLastEvening(kind)
        let stream = h.repository.completedToday()
        // Midnight until a day start is synced: 02:00 is a new day.
        #expect(await firstValue(from: stream) == [])

        h.server.write("user_prefs", "me", "day_start", .string("04:30"), ts: 5)
        await h.repository.refresh()
        // The open stream moves over without any task change.
        let completed = await firstValue(from: stream) { !$0.isEmpty }
        #expect(completed?.map(\.id) == [done])
        // A stream opened later starts with the day start applied.
        #expect(await firstValue(from: h.repository.completedToday())?.map(\.id) == [done])
    }

    @Test("Completed today: a sync run after the day start has passed starts the new day")
    func completedTodayAfterDayStart() async throws {
        let (h, done) = try await completedLastEvening(.sqlite)
        h.server.write("user_prefs", "me", "day_start", .string("04:30"), ts: 5)
        await h.repository.refresh()
        let stream = h.repository.completedToday()
        #expect(await firstValue(from: stream) { !$0.isEmpty }?.map(\.id) == [done])

        // 05:00: no timer fired (the day-change signal is `.never` here), but the next run does.
        h.clock.advance(by: 3 * 60 * 60)
        await h.repository.refresh()
        #expect(await firstValue(from: stream) { $0.isEmpty } == [])
    }

    @Test("A malformed day start reads as midnight")
    func malformed() async throws {
        let (h, yesterday, _) = try await harness(.inMemory)
        h.server.write("user_prefs", "me", "day_start", .string("7:00"), ts: 5)
        await h.repository.refresh()
        #expect(h.repository.dayStartMinutes == 0)
        #expect(await firstValue(from: h.repository.today())?.overdue.map(\.id) == [yesterday])
    }
}
