import Foundation
import OpenTodoAPI
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoPersistence
import Synchronization
import Testing
@testable import OpenTodoRepository

/// A device that travels: the calendar changes by hand, with the signal the system sends.
final class TravellingCalendar: Sendable {
    private let calendar: Mutex<Calendar>
    private let signal = ManualDayChanges()

    init(_ calendar: Calendar = Fixtures.referenceCalendar) { self.calendar = Mutex(calendar) }

    var provider: CalendarProvider {
        CalendarProvider(changes: signal.signal.changes) { self.calendar.withLock { $0 } }
    }

    var subscriberCount: Int { signal.activeSubscriberCount }

    func travel(to zone: String) {
        calendar.withLock { $0.timeZone = TimeZone(identifier: zone)! }
        signal.fire()
    }
}

/// The time zone changes while the repository is open (P1-5 of the audit): every list that
/// depends on today starts over in the new zone, without a write or a relaunch.
@Suite("LiveRepository: time-zone changes", .timeLimit(.minutes(2)))
struct LiveTimeZoneTests {
    /// 13:00 on 11 March in Berlin, 01:00 on 12 March in Auckland.
    static let now = Fixtures.referenceDate.addingTimeInterval(2 * 60 * 60)
    static let march11 = CalendarDay(year: 2026, month: 3, day: 11)
    let device = TravellingCalendar()

    func repository(
        _ h: Harness, dayChanges: DayChangeSignal? = .never, clock: LiveRepositoryClock? = nil
    ) -> LiveRepository {
        LiveRepository(
            store: h.store, client: h.client,
            clock: clock ?? LiveRepositoryClock(now: { Self.now }, sleep: { _ in }), calendars: device.provider,
            options: LiveRepository.Options(autoSync: false, jitter: { 0.5 }), dayChanges: dayChanges)
    }

    func harness(_ kind: StoreKind) async throws -> Harness {
        func task(_ id: TaskID, _ days: Int) -> TaskItem {
            TaskItem(id: id, title: id.rawValue, due: .allDay(Self.march11.adding(days: days)), createdAt: Self.now)
        }
        // Completed at 12:30 in Berlin, 00:30 on the 12th in Auckland; and at 10:00 in Berlin.
        var late = task("late", 0)
        late.completedAt = Self.now.addingTimeInterval(-30 * 60)
        var early = task("early", 0)
        early.completedAt = Self.now.addingTimeInterval(-3 * 60 * 60)
        return try await Harness(kind, tasks: [task("11", 0), task("12", 1), task("13", 2), late, early])
    }

    @Test("Today, its rows, Upcoming, the counts and completed today move on", arguments: StoreKind.allCases)
    func lists(_ kind: StoreKind) async throws {
        let h = try await harness(kind)
        let repository = repository(h)
        let (today, rows) = (repository.today(), repository.todayRows())
        let (upcoming, upcomingRows) = (repository.upcoming(), repository.upcomingRows())
        let (counts, completed) = (repository.openTaskCounts(), repository.completedToday())

        #expect(await firstValue(from: today)?.today.map(\.id) == ["11"])
        #expect(await firstValue(from: rows)?.today.map(\.id) == ["11"])
        #expect(await firstValue(from: upcoming)?.map(\.day.day) == [12, 13])
        #expect(await firstValue(from: upcomingRows)?.map(\.day.day) == [12, 13])
        #expect(await firstValue(from: counts)?.today == 1)
        #expect(await firstValue(from: completed)?.map(\.id) == ["late", "early"])

        while device.subscriberCount < 6 { try await Task.sleep(for: .milliseconds(2)) }
        device.travel(to: "Pacific/Auckland")

        let moved = await firstValue(from: today) { $0.today.map(\.id) == ["12"] }
        #expect(moved?.overdue.map(\.id) == ["11"])
        #expect(await firstValue(from: rows) { $0.today.map(\.id) == ["12"] } != nil)
        #expect(await firstValue(from: upcoming) { $0.map(\.day.day) == [13] } != nil)
        #expect(await firstValue(from: upcomingRows) { $0.map(\.day.day) == [13] } != nil)
        #expect(await firstValue(from: counts) { $0.today == 2 } != nil)
        #expect(await firstValue(from: completed) { $0.map(\.id) == ["late"] } != nil)

        // And back again.
        device.travel(to: "Europe/Berlin")
        #expect(await firstValue(from: today) { $0.today.map(\.id) == ["11"] } != nil)
    }

    @Test("A due change after the trip writes the reminder's time in the new zone")
    func reminderTimes() async throws {
        let task = TaskItem(id: "t", title: "Call", due: .allDay(Self.march11), createdAt: Self.now)
        let h = try await Harness(tasks: [task])
        let reminder = EntityRef.reminder("r")
        for (field, value) in [
            ("task_id", JSONValue.string("t")), ("kind", .string("relative")), ("offset_minutes", .number(0)),
        ] {
            h.server.write("reminder", "r", field, value, ts: 1)
        }
        let repository = repository(h)
        await repository.refresh()
        let day = Self.march11.adding(days: 2)

        func fireAt(after zone: String, time: WallTime?) async throws -> JSONValue? {
            device.travel(to: zone)
            let stored = try #require(try await h.store.task("t"))
            var edited = stored
            edited.due = Due(date: day, time: time)
            let command = try #require(Command.update(stored, to: edited))
            try await repository.perform(command)
            return try await h.store.pendingOps(.command(command.id), limit: nil)
                .first { $0.entity == reminder && $0.field == "fire_at" }.flatMap { jsonValue($0.value) }
        }
        func milliseconds(_ zone: String, _ time: WallTime) -> JSONValue {
            var calendar = Fixtures.referenceCalendar
            calendar.timeZone = TimeZone(identifier: zone)!
            return .number(day.instant(at: time, in: calendar)!.timeIntervalSince1970 * 1_000)
        }
        // All-day counts as 09:00 where the device is.
        #expect(try await fireAt(after: "Europe/Berlin", time: nil) == milliseconds("Europe/Berlin", WallTime(hour: 9)))
        #expect(
            try await fireAt(after: "Pacific/Auckland", time: WallTime(hour: 14))
                == milliseconds("Pacific/Auckland", WallTime(hour: 14)))
    }

    @Test("A trip alone writes nothing: no due date, no reminder time")
    func nothingWritten() async throws {
        let h = try await harness(.inMemory)
        let repository = repository(h)
        let today = repository.today()
        _ = await firstValue(from: today)
        while device.subscriberCount < 1 { try await Task.sleep(for: .milliseconds(2)) }
        device.travel(to: "Pacific/Auckland")
        _ = await firstValue(from: today) { $0.today.map(\.id) == ["12"] }
        #expect(try await h.outbox().isEmpty)
        #expect(try await h.store.task("11")?.due == .allDay(Self.march11))
    }

    @Test("The wait for the next day starts over in the new zone")
    func dayStartWait() async throws {
        let waits = SleepLog()
        let clock = LiveRepositoryClock(
            now: { Self.now },
            sleep: { seconds in
                waits.append(seconds)
                try await Task.sleep(for: .seconds(3_600))
            })
        let signal = DayChangeSignal.dayStarts(calendars: device.provider, clock: clock) { DayStart(minutes: 270) }
        let listener = Task { for await _ in signal.changes() {} }
        defer { listener.cancel() }
        while waits.values.isEmpty || device.subscriberCount == 0 { try await Task.sleep(for: .milliseconds(2)) }
        // 13:00 in Berlin: 15 h 30 min (and a second) until 04:30.
        #expect(waits.values == [55_801])
        device.travel(to: "Pacific/Auckland")
        while waits.values.count < 2 { try await Task.sleep(for: .milliseconds(2)) }
        // 01:00 in Auckland: 3 h 30 min until 04:30.
        #expect(waits.values == [55_801, 12_601])
    }

    @Test("A sync run after the trip reports the new offset")
    func syncOffset() async throws {
        let h = try await Harness()
        let repository = repository(h)
        await repository.refresh()
        device.travel(to: "Pacific/Auckland")
        await repository.refresh()
        let offsets = try h.server.syncCalls.map {
            try JSONDecoder().decode([String: JSONValue].self, from: Data($0.rawBody.utf8))["tzOffset"]
        }
        #expect(offsets.first == .number(60))
        #expect(offsets.last == .number(13 * 60))
    }
}
