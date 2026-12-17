import Foundation
import OpenTodoAPI
import OpenTodoModel
import Testing

@testable import OpenTodoPersistence
@testable import OpenTodoSync

/// A `429` with `Retry-After` (issue #31) holds automatic runs back for the time the server
/// named and no longer: the engine stops retrying once its retry policy gives up, measures
/// the wait on a monotonic clock, and keeps it across a restart without letting a changed
/// wall clock stretch it.
@Suite("SyncEngine: Retry-After ends with the retry policy and outlasts clock changes", .timeLimit(.minutes(2)))
struct RetryAfterLimitsTests {
    private func engine(
        _ device: Device, _ server: FakeSyncServer, _ sleeper: ManualSleeper,
        retry: RetryPolicy = RetryPolicy(maximumAttempts: 6)
    ) -> SyncEngine {
        device.engine(
            server,
            configuration: SyncEngineConfiguration(
                automaticSync: true, retry: retry, jitter: { 1 }, timeZone: { TimeZone(identifier: "UTC")! }),
            clock: device.clock.engineClock(sleep: { try await sleeper.sleep($0) }))
    }

    private func faultsLeft(_ server: FakeSyncServer) -> Int {
        server.state.withLock { $0.faults.count }
    }

    // MARK: - The end of the retry policy

    @Test("Once the retry policy gave up, a short Retry-After arms no further automatic retries")
    func shortRetryAfterEndsWithPolicy() async throws {
        let faults = 30
        let server = FakeSyncServer()
        server.update { $0.faults = Array(repeating: .failure(.rateLimited(retryAfter: 5)), count: faults) }
        let device = Device("opentodo-apple:device-a")
        let sleeper = ManualSleeper()
        let policy = RetryPolicy(maximumAttempts: 3)
        let engine = engine(device, server, sleeper, retry: policy)
        try await device.createTask("t", title: "Rate limited")

        await engine.sync()
        for _ in 0..<8 {
            await sleeper.waitForSleepers(1)
            guard sleeper.waiting > 0 else { break }
            device.clock.advance(by: 5)
            sleeper.releaseAll()
            for _ in 0..<1_000 { await Task.yield() }
            await engine.waitUntilIdle()
        }
        let attempts = faults - faultsLeft(server)
        let stillArmed = sleeper.waiting
        await engine.cancelScheduledRuns()
        #expect(
            attempts <= policy.maximumAttempts,
            "requests sent: \(attempts) (policy allows \(policy.maximumAttempts)); timers: \(sleeper.durations); armed now: \(stillArmed)"
        )
        #expect(stillArmed == 0, "no timer is left once the policy gave up")
    }

    @Test("Once the retry policy gave up, a trigger in the wait still runs once when it ends, and arms nothing after")
    func triggerAfterPolicyGaveUp() async throws {
        let server = FakeSyncServer()
        server.update { $0.faults = Array(repeating: .failure(.rateLimited(retryAfter: 5)), count: 3) }
        let device = Device("opentodo-apple:device-a")
        let sleeper = ManualSleeper()
        let engine = engine(device, server, sleeper, retry: RetryPolicy(maximumAttempts: 1))
        try await device.createTask("t", title: "Later")

        await engine.sync()
        #expect(sleeper.waiting == 0, "a policy of one attempt arms no retry")
        // The poll within the wait is not lost: it is sent once the 5 s have passed.
        await engine.trigger(.periodic)
        await sleeper.waitForSleepers(1)
        #expect(sleeper.durations == [5])
        device.clock.advance(by: 5)
        sleeper.releaseAll()
        for _ in 0..<1_000 where faultsLeft(server) == 2 { await Task.yield() }
        await engine.waitUntilIdle()
        await sleeper.waitForSleepers(1)

        #expect(faultsLeft(server) == 1, "the deferred poll was sent and refused again")
        #expect(sleeper.waiting == 0, "the refused poll arms no retry of its own")
        await engine.cancelScheduledRuns()
    }

    // MARK: - A changed wall clock

    @Test("A clock set back by a day after a 429 does not hold automatic sync for a day")
    func clockSetBackAfterRetryAfter() async throws {
        let server = FakeSyncServer()
        server.update { $0.faults = [.failure(.rateLimited(retryAfter: 20))] }
        let device = Device("opentodo-apple:device-a")
        let sleeper = ManualSleeper()
        let engine = engine(device, server, sleeper)
        try await device.createTask("t", title: "Held")

        await engine.sync()
        await sleeper.waitForSleepers(1)
        #expect(sleeper.durations == [20])

        // The user (or a time server) sets the clock back by a day; then the 20 s pass.
        device.clock.adjustWallClock(by: -86_400)
        device.clock.advance(by: 20)
        sleeper.releaseAll()
        for _ in 0..<1_000 where server.requests.isEmpty { await Task.yield() }
        await engine.waitUntilIdle()
        #expect(server.requests.count == 1, "the armed retry sends once the 20 s have passed")
        // The 30 s poll comes too, and is not held back either.
        await engine.trigger(.periodic)
        await engine.waitUntilIdle()
        let durations = sleeper.durations
        await engine.cancelScheduledRuns()

        #expect(server.requests.count == 2, "requests answered: \(server.requests.count); timers armed: \(durations)")
        #expect(durations == [20])
        #expect(try await device.store.pendingOps(.all, limit: nil).isEmpty)
    }

    @Test("A clock set forward by a day after a 429 does not end the wait early")
    func clockSetForwardAfterRetryAfter() async throws {
        let server = FakeSyncServer()
        server.update { $0.faults = [.failure(.rateLimited(retryAfter: 120))] }
        let device = Device("opentodo-apple:device-a")
        let sleeper = ManualSleeper()
        let engine = engine(device, server, sleeper)
        try await device.createTask("t", title: "Held")

        await engine.sync()
        await sleeper.waitForSleepers(1)
        device.clock.adjustWallClock(by: 86_400)
        // `.localChange` is left out: a debounce it started would wait on the sleeper for ever.
        for trigger in [SyncTrigger.periodic, .foreground, .networkAvailable, .pushHint(cursor: nil)] {
            await engine.trigger(trigger)
        }
        await engine.waitUntilIdle()

        #expect(server.requests.isEmpty, "nothing reaches the server before the 120 s have passed")
        #expect(sleeper.waiting == 1, "the armed retry is kept")
        await engine.cancelScheduledRuns()
    }

    // MARK: - A restart

    @Test("After a restart the server's wait still holds automatic runs back, for what is left of it")
    func restartWithinWait() async throws {
        let server = FakeSyncServer()
        server.update { $0.faults = [.failure(.rateLimited(retryAfter: 120))] }
        let device = Device("opentodo-apple:device-a")
        let before = engine(device, server, ManualSleeper())
        try await device.createTask("t", title: "Across a restart")
        await before.sync()
        // The app is quit 30 s later and started again.
        await before.cancelScheduledRuns()
        device.clock.advance(by: 30)

        let sleeper = ManualSleeper()
        let engine = engine(device, server, sleeper)
        await engine.trigger(.launch)
        await engine.waitUntilIdle()
        await sleeper.waitForSleepers(1)
        #expect(server.requests.isEmpty, "the launch does not reach the server before Retry-After")
        #expect(sleeper.durations == [90], "one retry, armed for what is left of the 120 s")

        device.clock.advance(by: 90)
        sleeper.releaseAll()
        for _ in 0..<1_000 where server.requests.isEmpty { await Task.yield() }
        await engine.waitUntilIdle()
        #expect(server.requests.count == 1)
        #expect(try await device.store.pendingOps(.all, limit: nil).isEmpty)
    }

    @Test("A clock set back before a restart makes the stored wait no longer than the server asked")
    func restartAfterClockSetBack() async throws {
        let server = FakeSyncServer()
        server.update { $0.faults = [.failure(.rateLimited(retryAfter: 120))] }
        let device = Device("opentodo-apple:device-a")
        let before = engine(device, server, ManualSleeper())
        try await device.createTask("t", title: "Across a restart")
        await before.sync()
        await before.cancelScheduledRuns()
        device.clock.adjustWallClock(by: -86_400)

        let sleeper = ManualSleeper()
        let engine = engine(device, server, sleeper)
        await engine.trigger(.launch)
        await engine.waitUntilIdle()
        await sleeper.waitForSleepers(1)
        #expect(server.requests.isEmpty)
        #expect(sleeper.durations == [120], "capped to the server's Retry-After, not a day and 120 s")
        await engine.cancelScheduledRuns()

        // A second restart does not start the wait over.
        device.clock.advance(by: 60)
        let again = ManualSleeper()
        let restarted = self.engine(device, server, again)
        await restarted.trigger(.launch)
        await restarted.waitUntilIdle()
        await again.waitForSleepers(1)
        #expect(server.requests.isEmpty)
        #expect(again.durations == [60])
        await restarted.cancelScheduledRuns()
    }

    @Test("A finished run removes the stored wait; a launch after it is sent at once")
    func finishedRunClearsStoredWait() async throws {
        let server = FakeSyncServer()
        server.update { $0.faults = [.failure(.rateLimited(retryAfter: 20))] }
        let device = Device("opentodo-apple:device-a")
        let sleeper = ManualSleeper()
        let before = engine(device, server, sleeper)
        try await device.createTask("t", title: "Sent")
        await before.sync()
        await sleeper.waitForSleepers(1)
        device.clock.advance(by: 20)
        sleeper.releaseAll()
        for _ in 0..<1_000 where server.requests.isEmpty { await Task.yield() }
        await before.waitUntilIdle()
        #expect(server.requests.count == 1)
        await before.cancelScheduledRuns()
        // Even with the clock set back, nothing is left to wait for.
        device.clock.adjustWallClock(by: -3_600)

        let engine = engine(device, server, ManualSleeper())
        await engine.trigger(.launch)
        await engine.waitUntilIdle()
        #expect(server.requests.count == 2)
    }

    @Test("Retry removes the stored wait; a launch after it is sent at once")
    func retryClearsStoredWait() async throws {
        let server = FakeSyncServer()
        server.update { $0.faults = [.failure(.rateLimited(retryAfter: 120))] }
        let device = Device("opentodo-apple:device-a")
        let before = engine(device, server, ManualSleeper())
        try await device.createTask("t", title: "Retried")
        await before.sync()
        await before.resetFailures()
        await before.cancelScheduledRuns()

        let engine = engine(device, server, ManualSleeper())
        await engine.trigger(.launch)
        await engine.waitUntilIdle()
        #expect(server.requests.count == 1)
        #expect(try await device.store.pendingOps(.all, limit: nil).isEmpty)
    }
}
