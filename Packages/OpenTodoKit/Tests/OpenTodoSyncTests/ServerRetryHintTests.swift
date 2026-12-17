import Foundation
import OpenTodoModel
import Testing

@testable import OpenTodoPersistence
@testable import OpenTodoSync

/// A `429` with `Retry-After` (issue #31): automatic triggers do not reach the server
/// before the time it named, the deferred work still runs then, and the ops keep their IDs.
@Suite("SyncEngine: server retry hints")
struct ServerRetryHintTests {
    private let configuration = SyncEngineConfiguration(
        automaticSync: true, jitter: { 1 }, timeZone: { TimeZone(identifier: "UTC")! })

    private func engine(_ device: Device, _ server: FakeSyncServer, _ sleeper: ManualSleeper) -> SyncEngine {
        device.engine(
            server, configuration: configuration,
            clock: device.clock.engineClock(sleep: { try await sleeper.sleep($0) }))
    }

    @Test(
        "Automatic triggers wait for Retry-After; one retry then sends the same op IDs",
        arguments: [TimeInterval(20), 120])
    func automaticTriggersWait(retryAfter: TimeInterval) async throws {
        let server = FakeSyncServer()
        server.update { $0.faults = [.failure(.rateLimited(retryAfter: retryAfter))] }
        let device = Device("opentodo-apple:device-a")
        let sleeper = ManualSleeper()
        let engine = engine(device, server, sleeper)
        let created = try await device.createTask("t", title: "Rate limited")

        let report = await engine.sync()
        #expect(report.outcome == .stopped(.rateLimited(retryAfter: retryAfter)))
        await sleeper.waitForSleepers(1)
        #expect(sleeper.durations == [retryAfter], "one retry, armed for the time the server named")
        let queued = try await device.store.pendingOps(.all, limit: nil).map(\.id.rawValue)

        // Within the window: the poll, a wake-up, the network path and a local change.
        device.clock.advance(by: retryAfter / 2)
        for trigger in [SyncTrigger.periodic, .foreground, .networkAvailable, .pushHint(cursor: nil), .localChange] {
            await engine.trigger(trigger)
        }
        await engine.waitUntilIdle()
        // The fake server logs the requests it answers; the refused one is not among them.
        #expect(server.requests.isEmpty, "nothing reaches the server before Retry-After")
        #expect(sleeper.waiting == 1, "no second timer, the armed retry is kept")
        #expect(try await device.store.pendingOps(.all, limit: nil).allSatisfy { $0.status == .pending })

        device.clock.advance(by: retryAfter / 2)
        sleeper.releaseAll()
        for _ in 0..<1_000 where server.requests.isEmpty { await Task.yield() }
        await engine.waitUntilIdle()

        #expect(server.requests.count == 1)
        #expect(server.requests.flatMap(\.ops).map(\.id) == queued, "the retry resends the same op IDs")
        #expect(server.applied == created)
        #expect(try await device.store.pendingOps(.all, limit: nil).isEmpty)
        #expect(engine.currentActivity == SyncActivity())
    }

    @Test("An earlier timer cannot bypass a longer wait from a manual refresh")
    func extendedWait() async {
        let server = FakeSyncServer()
        server.update {
            $0.faults = [.failure(.rateLimited(retryAfter: 20)), .failure(.rateLimited(retryAfter: 120))]
        }
        let device = Device("opentodo-apple:device-a")
        let sleeper = ManualSleeper()
        let engine = engine(device, server, sleeper)
        await engine.sync()
        await sleeper.waitForSleepers(1)
        await engine.sync()
        device.clock.advance(by: 20)
        sleeper.releaseAll()
        await sleeper.waitForSleepers(1)
        #expect(sleeper.durations == [20, 100])
        #expect(server.requests.isEmpty)
        await engine.cancelScheduledRuns()
    }

    @Test("Once Retry-After has passed, the next trigger runs at once")
    func triggerAfterHintRuns() async throws {
        let server = FakeSyncServer()
        server.update { $0.faults = [.failure(.rateLimited(retryAfter: 120))] }
        let device = Device("opentodo-apple:device-a")
        let sleeper = ManualSleeper()
        let engine = engine(device, server, sleeper)
        try await device.createTask("t", title: "Later")

        await engine.sync()
        device.clock.advance(by: 121)
        await engine.trigger(.periodic)
        await engine.waitUntilIdle()

        #expect(server.requests.count == 1)
        #expect(try await device.store.pendingOps(.all, limit: nil).isEmpty)
    }

    @Test("A run the app starts itself waits for Retry-After; the user's own sync is sent")
    func automaticSyncWaits() async throws {
        let server = FakeSyncServer()
        server.update { $0.faults = Array(repeating: .failure(.rateLimited(retryAfter: 120)), count: 2) }
        let device = Device("opentodo-apple:device-a")
        let sleeper = ManualSleeper()
        let engine = engine(device, server, sleeper)
        try await device.createTask("t", title: "From the background")

        await engine.sync()
        await sleeper.waitForSleepers(1)
        device.clock.advance(by: 60)

        // The background flush and refresh, Siri and a notification's action.
        let automatic = await engine.sync(manual: false)
        #expect(automatic.outcome == .skipped)
        #expect(server.state.withLock { $0.faults.count } == 1, "nothing was sent")
        #expect(sleeper.waiting == 1, "the armed retry is kept and sends the changes")
        #expect(try await device.store.pendingOps(.all, limit: nil).allSatisfy { $0.status == .pending })

        // Pull to refresh, ⌘R and Sync Now.
        let manual = await engine.sync(manual: true)
        #expect(manual.outcome == .stopped(.rateLimited(retryAfter: 120)), "the user's own request is sent")
        #expect(server.state.withLock { $0.faults.isEmpty })
        await engine.cancelScheduledRuns()
    }

    @Test("Retry and a manual sync are the user's request and are not held back")
    func userRetryIsNotHeldBack() async throws {
        let server = FakeSyncServer()
        server.update { $0.faults = Array(repeating: .failure(.rateLimited(retryAfter: 120)), count: 2) }
        let device = Device("opentodo-apple:device-a")
        let sleeper = ManualSleeper()
        let engine = engine(device, server, sleeper)
        try await device.createTask("t", title: "Now")

        await engine.sync()
        await sleeper.waitForSleepers(1)
        await engine.trigger(.manual)
        await engine.waitUntilIdle()
        #expect(server.requests.isEmpty)
        #expect(sleeper.durations == [120], "pull to refresh was sent and refused again, still one timer")

        await engine.resetFailures()
        await engine.trigger(.periodic)
        await engine.waitUntilIdle()
        #expect(server.requests.count == 1, "Retry clears the hint")
        #expect(try await device.store.pendingOps(.all, limit: nil).isEmpty)
    }
}
