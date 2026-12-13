import Foundation
import OpenTodoAPI
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoPersistence
import Synchronization
import Testing
@testable import OpenTodoRepository

@Suite("LiveRepository: status, Today and setup")
struct LiveStatusTests {
    @Test("Status combines the outbox counts, the last error and the last sync time")
    func status() async throws {
        let h = try await Harness()
        let stream = h.repository.status()
        let initial = await firstValue(from: stream)
        #expect(initial == RepositoryStatus())

        h.server.update { $0.network = .offline }
        try await h.create("One")
        try await h.create("Two")
        await h.repository.flush()
        let offline = await firstValue(from: stream) { $0.isOffline && $0.pendingChangeCount == 2 }
        #expect(offline?.lastError == .offline)
        #expect(offline?.lastSyncedAt == nil)

        h.server.update { $0.network = .up }
        await h.repository.flush()
        let synced = try #require(
            await firstValue(from: stream) { !$0.isOffline && $0.pendingChangeCount == 0 },
            "no synced status")
        #expect(synced.lastError == nil)
        #expect(synced.lastSyncedAt == Fixtures.referenceDate)
    }

    @Test("Today is re-evaluated when the day changes, without any write")
    func todayAfterMidnight() async throws {
        let days = ManualDayChanges()
        let h = try await Harness(dayChanges: days.signal)
        let tomorrow = CalendarDay(Fixtures.referenceDate, in: Fixtures.referenceCalendar).adding(days: 1)
        let (id, _) = try await h.create("Tomorrow", due: .allDay(tomorrow))
        let today = h.repository.today()
        let before = await firstValue(from: today)
        #expect(before?.today.contains { $0.id == id } == false)

        // Wait until the stream listens for day changes, then cross midnight.
        while days.subscriberCount == 0 { await Task.yield() }
        h.clock.advance(by: 24 * 60 * 60)
        days.fire()

        let after = await firstValue(from: today) { $0.today.contains { $0.id == id } }
        #expect(after != nil)
    }

    @Test("The midnight signal sleeps until just after the next start of day")
    func midnightSignal() async throws {
        let calendar = Fixtures.referenceCalendar
        let start = calendar.startOfDay(for: Fixtures.referenceDate)
        let now = start.addingTimeInterval(23 * 60 * 60)
        let slept = SleepLog()
        let clock = LiveRepositoryClock(now: { now }, sleep: slept.firstWaitOnly)
        let stream = DayChangeSignal.midnight(calendar: calendar, clock: clock).changes()
        var iterator = stream.makeAsyncIterator()
        _ = await iterator.next()
        let first = try #require(slept.values.first)
        #expect(abs(first - (60 * 60 + 1)) < 0.001)
    }

    @Test("The day-start signal wakes at 04:30 on the wall clock, also on the spring-forward night")
    func dayStartSignal() async throws {
        let calendar = Fixtures.referenceCalendar  // Berlin
        func wake(at now: Date) async throws -> TimeInterval {
            let slept = SleepLog()
            let clock = LiveRepositoryClock(now: { now }, sleep: slept.firstWaitOnly)
            let signal = DayChangeSignal.dayStarts(calendar: calendar, clock: clock) { DayStart(minutes: 270) }
            let stream = signal.changes()
            var iterator = stream.makeAsyncIterator()
            _ = await iterator.next()
            return try #require(slept.values.first)
        }
        let at = { (day: Int, hour: Int) in
            calendar.date(from: DateComponents(year: 2026, month: 3, day: day, hour: hour))!
        }
        // 02:00 on a normal night: 2 h 30 min to go.
        #expect(abs(try await wake(at: at(12, 2)) - (2.5 * 3_600 + 1)) < 0.001)
        // 23:00 on 28 March: 04:30 summer time on the 29th is 4 h 30 min of real time away
        // (the clock skips an hour), not 5 h 30 min.
        #expect(abs(try await wake(at: at(28, 23)) - (4.5 * 3_600 + 1)) < 0.001)
        // 10:00: the next day start is tomorrow's.
        #expect(abs(try await wake(at: at(12, 10)) - (18.5 * 3_600 + 1)) < 0.001)
    }

    @Test("The factory creates the database folder and opens a working store")
    func factory() async throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("opentodo-wp23-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("profile/store.sqlite")
        let h = try await Harness()

        let repository = try LiveRepository.open(
            databaseAt: file, client: h.client, clock: h.clock.clock, calendar: Fixtures.referenceCalendar,
            options: LiveRepository.Options(autoSync: false), dayChanges: .never)
        let task = TaskItem(id: "persisted", title: "On disk", createdAt: Fixtures.referenceDate)
        try await repository.perform(.create(id: "c1", task: task))

        #expect(FileManager.default.fileExists(atPath: file.path))
        let reopened = try LiveRepository.openStore(at: file)
        #expect(try await reopened.task("persisted")?.title == "On disk")
        #expect(try await reopened.pendingOps(.all, limit: nil).count == 12)
    }
}

/// Records sleep durations.
final class SleepLog: Sendable {
    private let log = Mutex<[TimeInterval]>([])
    var values: [TimeInterval] { log.withLock { $0 } }
    func append(_ value: TimeInterval) { log.withLock { $0.append(value) } }

    /// A clock's sleep that logs each wait, returns at once from the first and throws from
    /// the next, which ends the signal's loop. A sleep that always returned at once would let
    /// the signal spin without ever suspending and starve the test pool on a small runner.
    var firstWaitOnly: @Sendable (TimeInterval) async throws -> Void {
        { seconds in
            self.append(seconds)
            if self.values.count > 1 { throw CancellationError() }
        }
    }
}
