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
