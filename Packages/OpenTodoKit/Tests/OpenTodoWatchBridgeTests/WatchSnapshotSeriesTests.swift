import Foundation
import OpenTodoModel
import Testing
@testable import OpenTodoWatchBridge

// Audit G-6: a snapshot of another series used to be taken whatever its age, so a late
// delivery from a series the iPhone had left rolled the Watch back to an older Today.

@Suite("Snapshot: another series replaces the Watch's only when it is newer")
@MainActor
struct WatchSnapshotSeriesTests {
    private func snapshot(at seconds: TimeInterval, _ series: String, _ number: Int) -> TodaySnapshot {
        var snapshot = TodaySnapshot(generatedAt: Times.at(seconds), buckets: Tasks.buckets, accountKey: "account-1")
        snapshot.order = TodaySnapshot.Order(series: series, number: number)
        return snapshot
    }

    @Test("A delayed snapshot of the retired series does not roll back the new series' newer one")
    func retiredSeriesDoesNotRollBack() {
        let clock = TestClock()
        let store = WatchTodayStore.inMemory(calendar: Times.calendar, now: clock.closure)
        let oldFive = snapshot(at: 0, "A", 5)
        // The iPhone's count was lost or could not be saved: a new series, built later.
        let newOne = snapshot(at: 120, "B", 1)
        // Built by the old series before `newOne`, delivered after it (queued user info,
        // or the application context replayed at activation).
        let oldSix = snapshot(at: 60, "A", 6)

        #expect(store.receive(.snapshot(oldFive)))
        #expect(store.receive(.snapshot(newOne)))
        let rolledBack = store.receive(.snapshot(oldSix))
        #expect(!rolledBack, "the Watch took a snapshot built 60 s before the one it showed")
        #expect(store.snapshot == newOne, "shown: series \(String(describing: store.snapshot.order))")
    }

    @Test("A new series built later is taken at once, with a lower number")
    func newerSeriesIsTaken() {
        let store = WatchTodayStore.inMemory(calendar: Times.calendar, now: { Times.now })
        #expect(store.receive(.snapshot(snapshot(at: 0, "A", 900))))
        let restarted = snapshot(at: 30, "B", 1)
        #expect(store.receive(.snapshot(restarted)))
        #expect(store.snapshot == restarted)
        // Within the new series, the number decides again, not the clock.
        let corrected = snapshot(at: 10, "B", 2)
        #expect(store.receive(.snapshot(corrected)))
        #expect(store.snapshot == corrected)
    }

    @Test("A series the iPhone takes up again (its count could be read again) is taken when newer")
    func resumedSeriesIsTaken() {
        let store = WatchTodayStore.inMemory(calendar: Times.calendar, now: { Times.at(300) })
        #expect(store.receive(.snapshot(snapshot(at: 0, "A", 100))))
        #expect(store.receive(.snapshot(snapshot(at: 60, "B", 1))))
        let resumed = snapshot(at: 120, "A", 200)
        #expect(store.receive(.snapshot(resumed)))
        #expect(store.snapshot == resumed)
    }

    @Test("The iPhone's clock was ahead and is corrected while it starts a new series: the Watch moves on")
    func clockWasAhead() {
        // The Watch's clock says 10:00; the snapshot it shows claims to be built a day later.
        let store = WatchTodayStore.inMemory(calendar: Times.calendar, now: { Times.now })
        let ahead = snapshot(at: 86_400, "A", 5)
        #expect(store.receive(.snapshot(ahead)))
        let corrected = snapshot(at: 0, "B", 1)
        #expect(store.receive(.snapshot(corrected)))
        #expect(store.snapshot == corrected)
        // Within the tolerance it is not taken for a wrong clock.
        let close = snapshot(at: TodaySnapshot.clockTolerance, "C", 1)
        #expect(!snapshot(at: 0, "D", 1).supersedes(close, now: Times.now))
    }

    @Test("Without an order (an older iPhone app) the clock decides, as before")
    func withoutOrder() {
        let held = TodaySnapshot(generatedAt: Times.at(86_400), buckets: Tasks.buckets, accountKey: "account-1")
        let earlier = TodaySnapshot(generatedAt: Times.now, buckets: Tasks.buckets, accountKey: "account-1")
        #expect(!earlier.supersedes(held, now: Times.now))
        #expect(held.supersedes(earlier, now: Times.now))
        #expect(!held.supersedes(held, now: Times.now))
    }
}
