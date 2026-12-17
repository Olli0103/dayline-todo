import Foundation
import Observation
import OpenTodoAPI
import OpenTodoFeatures
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoPersistence
import Synchronization
import Testing
@testable import OpenTodoRepository

/// "Today" moves on although no listed row changes: at the day start, after a trip into
/// another time zone and once a sync run brought the account's day start (audit e8a3454:
/// C-1, A-2, C-8 and the latent `dayStartMinutes` case). The lists' shared feeds send
/// nothing when their rows stay the same, so whatever names today follows
/// ``Repository/dayChanges()``.
@Suite("LiveRepository: day changes without a row change", .timeLimit(.minutes(2)))
struct LiveDayChangeTests {
    private static let march11 = CalendarDay(year: 2026, month: 3, day: 11)

    /// Polls `predicate` until it holds, for at most `timeout` (20 s, as
    /// OpenTodoFeaturesTests' `eventually`, for loaded CI Macs).
    @MainActor
    private func eventually(_ timeout: Duration = .seconds(20), _ predicate: () -> Bool) async -> Bool {
        let end = ContinuousClock.now.advanced(by: timeout)
        while !predicate() && ContinuousClock.now < end {
            try? await Task.sleep(for: .milliseconds(5))
        }
        return predicate()
    }

    // MARK: - C-1

    @Test("C-1: Upcoming's today moves on at the day start although no listed row changed")
    @MainActor
    func upcomingTodayAtDayStart() async throws {
        let changes = ManualDayChanges()
        let calendar = Fixtures.referenceCalendar
        let today = CalendarDay(Fixtures.referenceDate, in: calendar)
        // Three days out: Upcoming lists the same rows before and after the day change.
        let later = TaskItem(
            id: "later", title: "Synthetic later task", due: .allDay(today.adding(days: 3)),
            createdAt: Fixtures.referenceDate)
        let h = try await Harness(.sqlite, tasks: [later], dayChanges: changes.signal)
        let clock = h.clock
        let lists = TaskLists(repository: h.repository, now: { clock.now }, calendar: calendar)
        let model = lists.upcoming
        let run = Task { await model.run() }
        defer { run.cancel() }

        #expect(await eventually { model.hasLoaded })
        #expect(model.today == today)
        // Upcoming's rows and the model's own day-change observer.
        #expect(await eventually { changes.activeSubscriberCount >= 2 })

        clock.advance(by: 86_400)
        changes.fire()

        let moved = await eventually { model.today == today.adding(days: 1) }
        #expect(moved, "UpcomingModel.today after the day start: \(model.today), expected \(today.adding(days: 1))")
        #expect(
            model.stripDays.first?.day == today.adding(days: 2),
            "week strip starts on \(String(describing: model.stripDays.first?.day))")

        // Control: any write that changes Upcoming's rows lets today catch up.
        try await h.create("Synthetic trigger", due: .allDay(today.adding(days: 5)))
        let healed = await eventually { model.today == today.adding(days: 1) }
        #expect(healed, "control: after a write that changes the rows, today is \(model.today)")
    }

    // MARK: - C-8

    @Test("C-8: the Completed headings move on at the day start while the list is open")
    @MainActor
    func completedHeadingsAtDayStart() async throws {
        let changes = ManualDayChanges()
        let calendar = Fixtures.referenceCalendar
        let today = CalendarDay(Fixtures.referenceDate, in: calendar)
        var done = TaskItem(
            id: "done", title: "Synthetic done task", due: .allDay(today), createdAt: Fixtures.referenceDate)
        done.completedAt = Fixtures.referenceDate.addingTimeInterval(-60 * 60)
        let h = try await Harness(.sqlite, tasks: [done], dayChanges: changes.signal)
        let clock = h.clock
        let lists = TaskLists(repository: h.repository, now: { clock.now }, calendar: calendar)
        let model = lists.completedModel()
        let run = Task { await model.run() }
        defer { run.cancel() }

        // The completed tasks are not restarted at a day change: the only subscriber is the
        // model's day-change observer.
        #expect(await eventually { model.hasLoaded && changes.activeSubscriberCount >= 1 })
        #expect(model.days.map(\.day) == [today])
        #expect(CompletedSchedule.title(for: today, today: model.today) == .today)

        let told = ChangeFlag()
        withObservationTracking {
            _ = model.today
        } onChange: {
            told.set()
        }
        clock.advance(by: 86_400)
        changes.fire()

        #expect(await eventually { told.isSet }, "the Completed headings were not told that the day moved on")
        #expect(model.today == today.adding(days: 1))
        #expect(model.days.first.map { CompletedSchedule.title(for: $0.day, today: model.today) } == .yesterday)
    }

    // MARK: - A-2

    @Test("A-2: the widgets' and Watch's week ahead follows a time-zone change")
    func todayAheadFollowsTimeZone() async throws {
        let device = TravellingCalendar()
        // 13:00 on 11 March in Berlin, 01:00 on 12 March in Auckland.
        let now = Fixtures.referenceDate.addingTimeInterval(2 * 60 * 60)
        let tasks = [
            TaskItem(id: "11", title: "Synthetic 11", due: .allDay(Self.march11), createdAt: now),
            TaskItem(id: "12", title: "Synthetic 12", due: .allDay(Self.march11.adding(days: 1)), createdAt: now),
        ]
        let h = try await Harness(.inMemory, tasks: tasks)
        let repository = LiveRepository(
            store: h.store, client: h.client, clock: LiveRepositoryClock(now: { now }, sleep: { _ in }),
            calendars: device.provider, options: LiveRepository.Options(autoSync: false, jitter: { 0.5 }),
            dayChanges: .never)
        let ahead = repository.todayAhead(days: 0)
        let first = await firstValue(from: ahead)
        #expect(first?.through == Self.march11)
        #expect(first?.tasks.map(\.id) == ["11"])

        while device.subscriberCount < 1 { try await Task.sleep(for: .milliseconds(2)) }
        device.travel(to: "Pacific/Auckland")

        let moved = await firstValue(from: ahead) { $0.through == Self.march11.adding(days: 1) }
        #expect(moved != nil, "todayAhead still counts Berlin's day after the trip (through \(String(describing: first?.through)))")
        #expect(moved?.tasks.map(\.id).sorted() == ["11", "12"])
        // Compare: today() does follow the trip.
        let todayMoved = await firstValue(from: repository.today()) { $0.today.map(\.id) == ["12"] }
        #expect(todayMoved != nil, "today() follows the zone")
    }

    // MARK: - The synced day start without an open list

    @Test("The synced day start is known after a sync run even while no list is open")
    func dayStartWithoutOpenList() async throws {
        let h = try await Harness()
        h.server.write("user_prefs", "me", "day_start", .string("04:00"), ts: 5)
        await h.repository.refresh()
        for _ in 0..<1_000 where h.repository.dayStartMinutes != 240 { try await Task.sleep(for: .milliseconds(5)) }
        #expect(
            h.repository.dayStartMinutes == 240,
            "dayStartMinutes after the run: \(h.repository.dayStartMinutes) (Siri, Quick Entry, intents read it)")
    }

    @Test("A relaunch knows the synced day start before any list opens or sync runs")
    func dayStartOnRelaunch() async throws {
        let h = try await Harness(.sqlite)
        h.server.write("user_prefs", "me", "day_start", .string("04:00"), ts: 5)
        await h.repository.refresh()

        // The next launch on the same database: no list, no sync run.
        let relaunched = LiveRepository(
            store: h.store, client: h.client, clock: h.clock.clock, calendar: Fixtures.referenceCalendar,
            options: LiveRepository.Options(autoSync: false, jitter: { 0.5 }), dayChanges: .never)
        for _ in 0..<1_000 where relaunched.dayStartMinutes != 240 { try await Task.sleep(for: .milliseconds(5)) }
        #expect(relaunched.dayStartMinutes == 240, "dayStartMinutes after the relaunch: \(relaunched.dayStartMinutes)")
    }

    // MARK: - The signal

    @Test("dayChanges() yields at the day start, after a trip and after a sync run that brought a day start")
    func dayChangesSignal() async throws {
        let changes = ManualDayChanges()
        let device = TravellingCalendar()
        let h = try await Harness(.sqlite)
        let repository = LiveRepository(
            store: h.store, client: h.client, clock: h.clock.clock, calendars: device.provider,
            options: LiveRepository.Options(autoSync: false, jitter: { 0.5 }), dayChanges: changes.signal)
        let received = SignalCount()
        let observer = Task {
            for await _ in repository.dayChanges() { received.add() }
        }
        defer { observer.cancel() }
        while changes.activeSubscriberCount < 1 || device.subscriberCount < 1 {
            try await Task.sleep(for: .milliseconds(2))
        }

        changes.fire()
        #expect(await received.reaches(1), "at the day start")

        device.travel(to: "Pacific/Auckland")
        #expect(await received.reaches(2), "after a trip")

        h.server.write("user_prefs", "me", "day_start", .string("04:00"), ts: 5)
        await repository.refresh()
        #expect(await received.reaches(3), "after a sync run that brought a day start")
    }
}

/// Set once an observed property changes.
private final class ChangeFlag: Sendable {
    private let changed = Mutex(false)

    var isSet: Bool { changed.withLock { $0 } }

    func set() { changed.withLock { $0 = true } }
}

/// Counts the signals a stream delivered.
private final class SignalCount: Sendable {
    private let count = Mutex(0)

    func add() { count.withLock { $0 += 1 } }

    /// Waits until at least `expected` signals arrived, for at most 20 s.
    func reaches(_ expected: Int) async -> Bool {
        let end = ContinuousClock.now.advanced(by: .seconds(20))
        while count.withLock({ $0 }) < expected && ContinuousClock.now < end {
            try? await Task.sleep(for: .milliseconds(5))
        }
        return count.withLock { $0 } >= expected
    }
}
