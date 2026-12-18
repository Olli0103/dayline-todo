import Foundation
import OpenTodoAPI
import OpenTodoModel
import Synchronization
import Testing

@testable import OpenTodoPersistence
@testable import OpenTodoSync

/// The server's `GET /api/v1/health` as the engine sees it: the version is judged by the same
/// ``ServerCompatibility/evaluate(reported:minimum:tested:)`` as the client's. With a
/// ``ManualSleeper`` every check waits until the test releases it (and throws
/// `CancellationError` when its run is given up, as a request on the wire does).
final class ScriptedVersionCheck: ServerVersionCheck {
    enum Answer: Sendable {
        /// `GET /api/v1/health` reported this `version`; `nil` leaves it out.
        case version(String?)
        case failure(AppError)
        case refusal(OpenTodoRefusal)
        /// The `AuthProvider` could not produce credentials.
        case unreadableCredentials
    }

    struct CredentialsUnreadable: Error {}

    private struct State {
        var answer: Answer
        var hold: ManualSleeper?
        var calls = 0
        var running = 0
        var mostAtOnce = 0
    }

    private let state: Mutex<State>

    init(_ answer: Answer, holdingWith hold: ManualSleeper? = nil) {
        state = Mutex(State(answer: answer, hold: hold))
    }

    /// Checks made so far.
    var calls: Int { state.withLock { $0.calls } }
    /// The most checks that ran at the same time.
    var mostAtOnce: Int { state.withLock { $0.mostAtOnce } }

    /// What the server says to the checks from now on; one that is being held keeps the
    /// answer it was given when it asked.
    func answer(_ answer: Answer) {
        state.withLock { $0.answer = answer }
    }

    func checkServerVersion() async throws -> ServerCompatibility {
        let (answer, hold) = state.withLock { state in
            state.calls += 1
            state.running += 1
            state.mostAtOnce = max(state.mostAtOnce, state.running)
            return (state.answer, state.hold)
        }
        defer { state.withLock { $0.running -= 1 } }
        if let hold { try await hold.sleep(0) }
        switch answer {
        case let .version(reported): return try ServerCompatibility.evaluate(reported: reported)
        case let .failure(error): throw error
        case let .refusal(refusal): throw refusal
        case .unreadableCredentials: throw CredentialsUnreadable()
        }
    }
}

@Suite("SyncEngine: the server's version is read again after a reconnect or a changed server (issue #31)")
struct ServerVersionRecheckTests {
    /// What a server below the supported minimum stops a run with.
    private let old = AppError.contract(serverVersion: "1.5.0", minimumVersion: "1.6.0")

    private func outbox(_ device: Device) async throws -> [PendingOp] {
        try await device.store.pendingOps(.all, limit: nil)
    }

    private var automaticConfiguration: SyncEngineConfiguration {
        SyncEngineConfiguration(automaticSync: true, jitter: { 1 }, timeZone: { TimeZone(identifier: "UTC")! })
    }

    // MARK: - When the version is read

    @Test("A new engine reads the version once before its first exchange, not for every page or run")
    func oncePerEngine() async throws {
        let server = FakeSyncServer()
        for index in 0..<4 { server.write("task", "remote-\(index)", "title", .string("Remote \(index)"), ts: 3) }
        server.update { $0.pageSize = 1 }
        let device = Device("opentodo-apple:device-a")
        try await device.createTask("t", title: "Local")
        let check = ScriptedVersionCheck(.version("1.15.0"))
        let engine = device.engine(server, versionCheck: check)

        let report = await engine.sync()

        #expect(report.outcome == .completed)
        #expect(report.exchanges > 1, "Several pages")
        #expect(check.calls == 1)
        for trigger in [SyncTrigger.launch, .foreground, .periodic, .pushHint(cursor: nil), .manual] {
            await engine.trigger(trigger)
        }
        await engine.waitUntilIdle()
        #expect(await engine.sync(manual: false).outcome == .completed)
        #expect(check.calls == 1, "It holds until a reconnect")
    }

    @Test("After the network is back a server below the minimum gets nothing; ops, their IDs and the cursor stay")
    func reconnectToOldServer() async throws {
        let server = FakeSyncServer()
        server.write("task", "remote", "title", .string("Remote"), ts: 3)
        let device = Device("opentodo-apple:device-a")
        let check = ScriptedVersionCheck(.version("1.15.0"))
        let engine = device.engine(server, versionCheck: check)
        #expect(await engine.sync().outcome == .completed)
        let cursor = try await device.store.syncCheckpoint().cursor
        let exchanges = server.requests.count

        // A change made offline; meanwhile an old version took the server's place.
        try await device.createTask("t", title: "Offline")
        let queued = try await outbox(device)
        check.answer(.version("v1.5.0"))
        await engine.trigger(.networkAvailable)
        await engine.waitUntilIdle()

        #expect(check.calls == 2)
        #expect(server.requests.count == exchanges, "Nothing was sent or pulled")
        #expect(try await outbox(device) == queued, "The same ops, with their IDs, wait as they were")
        #expect(try await device.store.syncCheckpoint().cursor == cursor)
        #expect(engine.currentActivity.lastError == old)
        #expect(!engine.currentActivity.isOffline)
        #expect(!engine.currentActivity.isSyncing)
    }

    @Test("A reconnect while the server's Retry-After lasts still reads the version before the next run")
    func reconnectDuringRetryAfter() async throws {
        let server = FakeSyncServer()
        let device = Device("opentodo-apple:device-a")
        let check = ScriptedVersionCheck(.version("1.15.0"))
        let engine = device.engine(server, versionCheck: check)
        #expect(await engine.sync().outcome == .completed)
        server.update { $0.faults = [.failure(.rateLimited(retryAfter: 120))] }
        try await device.createTask("t", title: "Limited")
        #expect(await engine.sync().outcome == .stopped(.rateLimited(retryAfter: 120)))
        #expect(check.calls == 1, "A 429 is an answer of the server, not a reconnect")

        await engine.trigger(.networkAvailable)
        await engine.waitUntilIdle()
        #expect(check.calls == 1, "Nothing is sent before the server's time")

        check.answer(.version("1.5.0"))
        device.clock.advance(by: 121)
        #expect(await engine.sync(manual: false).outcome == .stopped(old))
        #expect(check.calls == 2)
        #expect(server.ids("task").isEmpty)
    }

    @Test(
        "A run that could not reach the server makes the next one read the version first",
        arguments: [
            AppError.offline, .certificate, .tunnelUnavailable(cfRay: "ray"), .timeout(cfRay: nil),
            .server(statusCode: 502),
        ])
    func lostContact(error: AppError) async throws {
        let server = FakeSyncServer()
        let device = Device("opentodo-apple:device-a")
        let check = ScriptedVersionCheck(.version("1.15.0"))
        let engine = device.engine(server, versionCheck: check)
        #expect(await engine.sync().outcome == .completed)
        server.update { $0.faults = [.failure(error)] }
        try await device.createTask("t", title: "Waiting")
        #expect(await engine.sync().outcome == .stopped(error))
        #expect(check.calls == 1)

        // The server comes back as an old version.
        check.answer(.version("1.5.0"))
        let queued = try await outbox(device)
        let exchanges = server.requests.count
        #expect(await engine.sync(manual: false).outcome == .stopped(old))

        #expect(check.calls == 2)
        #expect(server.requests.count == exchanges)
        #expect(try await outbox(device) == queued)
        #expect(server.ids("task").isEmpty)
    }

    @Test("After a restore the version is read before the registers are sent again")
    func restore() async throws {
        let server = FakeSyncServer()
        let empty = server.backup()
        let device = Device("opentodo-apple:device-a")
        try await device.createTask("t", title: "Before restore")
        let check = ScriptedVersionCheck(.version("1.15.0"))
        let engine = device.engine(server, versionCheck: check)
        #expect(await engine.sync().outcome == .completed)

        // An old installation was restored from a backup under the same address.
        server.restore(empty, generation: "generation-2")
        check.answer(.version("1.5.0"))
        let exchanges = server.requests.count
        #expect(await engine.sync().outcome == .stopped(old))

        #expect(check.calls == 2)
        #expect(server.requests.count == exchanges + 1, "Only the exchange that found the new generation")
        #expect(server.requests.last?.ops.isEmpty == true)
        #expect(try await device.store.syncCheckpoint().generation == "generation-2")
        #expect(!(try await outbox(device)).isEmpty, "The registers wait to be sent again")

        check.answer(.version("1.15.0"))
        #expect(await engine.sync().outcome == .completed)
        #expect(server.values("task", "t")["title"] == .string("Before restore"))
        #expect(try await outbox(device).isEmpty)
    }

    // MARK: - A server below the minimum

    @Test(
        "A known old server: automatic runs neither send nor ask again; Retry asks, and after the update the ops arrive once"
    )
    func noLoopThenRecovery() async throws {
        let server = FakeSyncServer()
        let device = Device("opentodo-apple:device-a")
        let sleeper = ManualSleeper()
        let check = ScriptedVersionCheck(.version("1.5.0"))
        let engine = device.engine(
            server, versionCheck: check, configuration: automaticConfiguration,
            clock: device.clock.engineClock(sleep: { try await sleeper.sleep($0) }))
        let created = try await device.createTask("t", title: "Kept")
        let ids = try await outbox(device).map(\.id)

        #expect(await engine.sync(manual: false).outcome == .stopped(old))
        for trigger in [SyncTrigger.launch, .foreground, .periodic, .pushHint(cursor: 9)] {
            await engine.trigger(trigger)
        }
        await engine.waitUntilIdle()
        #expect(await engine.sync(manual: false).outcome == .stopped(old))
        #expect(await engine.syncFollowingContinuations(manual: false).outcome == .stopped(old))

        #expect(check.calls == 1, "Asked once")
        #expect(server.requests.isEmpty)
        #expect(sleeper.durations.isEmpty, "No retry is armed")
        #expect(try await outbox(device).map(\.id) == ids)
        #expect(try await outbox(device).allSatisfy { $0.status == .pending }, "Not failed: never sent")

        // Pull to refresh asks again: still old.
        #expect(await engine.sync().outcome == .stopped(old))
        #expect(check.calls == 2)

        // The owner updates the server; Retry.
        check.answer(.version("1.20.0"))
        await engine.resetFailures()
        #expect(await engine.sync(manual: false).outcome == .completed)

        #expect(check.calls == 3)
        #expect(server.applied == created)
        let sent = server.requests.flatMap(\.ops).map(\.id)
        #expect(sent.count == ids.count && Set(sent) == Set(ids.map(\.rawValue)), "Each op once, with its ID")
        #expect(try await outbox(device).isEmpty)
        #expect(engine.currentActivity.lastError == nil)
    }

    @Test("A server without the health route is older than 1.1.0: nothing is sent")
    func noHealthRoute() async throws {
        let server = FakeSyncServer()
        let device = Device("opentodo-apple:device-a")
        let missing = AppError.contract(serverVersion: nil, minimumVersion: "1.6.0")
        let check = ScriptedVersionCheck(.failure(missing))
        try await device.createTask("t", title: "Kept")

        #expect(await device.engine(server, versionCheck: check).sync().outcome == .stopped(missing))
        #expect(server.requests.isEmpty)
    }

    // MARK: - What the check cannot read

    @Test(
        "A server without a readable version is not blocked, as at sign-in",
        arguments: [
            ScriptedVersionCheck.Answer.version("dev"), .version("dev+4f2a9c1"), .version("0.0.0-dev"),
            .version(nil), .version("1.16"), .failure(.contract()), .failure(.challenge(cfRay: "ray")),
            .failure(.accessDenied(cfRay: nil)), .refusal(OpenTodoRefusal(statusCode: 403, code: .forbidden)),
        ])
    func unknownVersion(answer: ScriptedVersionCheck.Answer) async throws {
        let server = FakeSyncServer()
        let device = Device("opentodo-apple:device-a")
        let created = try await device.createTask("t", title: "Sent")
        let check = ScriptedVersionCheck(answer)
        let engine = device.engine(server, versionCheck: check)

        #expect(await engine.sync().outcome == .completed)
        #expect(server.applied == created)
        #expect(await engine.sync().outcome == .completed)
        #expect(check.calls == 1, "Not asked again for every run")
    }

    @Test(
        "A check that cannot reach the server sends nothing and is made again by the next run",
        arguments: [
            AppError.offline, .certificate, .tunnelUnavailable(cfRay: nil), .timeout(cfRay: "ray"),
            .server(statusCode: 503),
        ])
    func unreachableCheck(error: AppError) async throws {
        let server = FakeSyncServer()
        let device = Device("opentodo-apple:device-a")
        let created = try await device.createTask("t", title: "Waiting")
        let queued = try await outbox(device)
        let check = ScriptedVersionCheck(.failure(error))
        let engine = device.engine(server, versionCheck: check)

        let report = await engine.sync()

        #expect(report.outcome == .stopped(error))
        #expect(report.exchanges == 0 && report.opsSent == 0)
        #expect(server.requests.isEmpty)
        #expect(try await outbox(device) == queued)
        #expect(engine.currentActivity.isOffline == SyncEngine.meansOffline(error))
        #expect(engine.currentActivity.lastError == error)

        check.answer(.version("1.15.0"))
        #expect(await engine.sync().outcome == .completed)
        #expect(check.calls == 2)
        #expect(server.applied == created)
    }

    @Test("A transient failure of the check is retried with the backoff, which ends")
    func boundedBackoff() async throws {
        let server = FakeSyncServer()
        let device = Device("opentodo-apple:device-a")
        let sleeper = ManualSleeper()
        let check = ScriptedVersionCheck(.failure(.tunnelUnavailable(cfRay: nil)))
        var configuration = automaticConfiguration
        configuration.retry = RetryPolicy(maximumAttempts: 3)
        let engine = device.engine(
            server, versionCheck: check, configuration: configuration,
            clock: device.clock.engineClock(sleep: { try await sleeper.sleep($0) }))
        try await device.createTask("t", title: "Waiting")

        #expect(await engine.sync(manual: false).outcome == .stopped(.tunnelUnavailable(cfRay: nil)))
        for expected in 2...3 {
            await sleeper.waitForSleepers(1)
            #expect(sleeper.waiting == 1, "Retry \(expected - 1) is armed")
            sleeper.releaseAll()
            for _ in 0..<10_000 where check.calls < expected { await Task.yield() }
            await engine.waitUntilIdle()
        }
        await sleeper.waitForSleepers(1)

        #expect(check.calls == 3, "The first run and two retries, each reading the version first")
        #expect(sleeper.waiting == 0, "The policy gave up: nothing loops")
        #expect(server.requests.isEmpty)
    }

    @Test("A 429 for the check holds automatic runs back for its Retry-After; then the check is made")
    func rateLimitedCheck() async throws {
        let server = FakeSyncServer()
        let device = Device("opentodo-apple:device-a")
        let created = try await device.createTask("t", title: "Limited")
        let check = ScriptedVersionCheck(.failure(.rateLimited(retryAfter: 120)))
        let engine = device.engine(server, versionCheck: check)

        #expect(await engine.sync().outcome == .stopped(.rateLimited(retryAfter: 120)))
        check.answer(.version("1.15.0"))
        device.clock.advance(by: 60)
        #expect(await engine.sync(manual: false).outcome == .skipped)
        #expect(check.calls == 1)

        device.clock.advance(by: 61)
        #expect(await engine.sync(manual: false).outcome == .completed)
        #expect(check.calls == 2)
        #expect(server.applied == created)
    }

    @Test(
        "An Access login in front of the server: the exchange meets it as before, and the version is read once it works",
        arguments: [AppError.accessGate, .accessExpired])
    func accessCheck(error: AppError) async throws {
        let server = FakeSyncServer()
        server.update { $0.faults = [.failure(error)] }
        let device = Device("opentodo-apple:device-a")
        let created = try await device.createTask("t", title: "Signed out")
        let check = ScriptedVersionCheck(.failure(error))
        let engine = device.engine(server, versionCheck: check)

        #expect(await engine.sync().outcome == .stopped(error))
        #expect(engine.currentActivity.lastError?.requiresSignIn == true)
        let statuses = try await outbox(device).map(\.status)
        #expect(statuses == Array(repeating: .failed(error), count: created), "Failed for the sign-in, as before")

        // Signed in again: the session resets and retries.
        check.answer(.version("1.15.0"))
        try await device.store.retryFailedOps()
        await engine.resetFailures()
        #expect(await engine.sync().outcome == .completed)
        #expect(check.calls == 2, "Read again once the sign-in works")
        #expect(server.applied == created)
    }

    @Test("A sign-in error while a server is known to be too old sends nothing")
    func accessWhileRefused() async throws {
        let server = FakeSyncServer()
        let device = Device("opentodo-apple:device-a")
        try await device.createTask("t", title: "Kept")
        let check = ScriptedVersionCheck(.version("1.5.0"))
        let engine = device.engine(server, versionCheck: check)
        #expect(await engine.sync().outcome == .stopped(old))

        for answer in [ScriptedVersionCheck.Answer.failure(.accessExpired), .failure(.challenge(cfRay: nil))] {
            check.answer(answer)
            _ = await engine.sync()
        }
        #expect(await engine.sync(manual: false).outcome == .stopped(old), "Still known to be too old")

        #expect(check.calls == 3)
        #expect(server.requests.isEmpty)
        #expect(try await outbox(device).allSatisfy { $0.status == .pending })
    }

    @Test("An inconclusive health check after Retry or reconnect cannot lift a known version block")
    func refusedUntilNewVersion() async throws {
        let server = FakeSyncServer()
        let device = Device("opentodo-apple:device-a")
        let created = try await device.createTask("t", title: "Kept")
        let check = ScriptedVersionCheck(.version("1.5.0"))
        let engine = device.engine(server, versionCheck: check)
        #expect(await engine.sync().outcome == .stopped(old))
        await engine.resetFailures()
        check.answer(.failure(.challenge(cfRay: nil)))
        #expect(await engine.sync().outcome == .stopped(old))
        #expect(await engine.sync(manual: false).outcome == .stopped(old))
        #expect(check.calls == 2, "A challenge did not lift the block or restart polling")
        check.answer(.failure(.accessExpired))
        await engine.trigger(.networkAvailable)
        await engine.waitUntilIdle()
        #expect(server.requests.isEmpty)
        check.answer(.version("1.15.0"))
        #expect(await engine.sync().outcome == .completed)
        #expect(server.applied == created)
    }

    @Test("Credentials that cannot be read stop the run before the check sends anything")
    func unreadableCredentials() async throws {
        let server = FakeSyncServer()
        let device = Device("opentodo-apple:device-a")
        try await device.createTask("t", title: "Locked")
        let check = ScriptedVersionCheck(.unreadableCredentials)
        let engine = device.engine(server, versionCheck: check)

        #expect(await engine.sync().outcome == .credentialsUnavailable)
        #expect(engine.currentActivity.lastError == nil, "Nothing asks for a sign-in")
        check.answer(.version("1.15.0"))
        #expect(await engine.sync().outcome == .completed)
        #expect(check.calls == 2)
    }

    // MARK: - Overlap

    @Test("A run given up while the version is read sends nothing; the next run reads it again")
    func cancelledDuringCheck() async throws {
        let server = FakeSyncServer()
        let device = Device("opentodo-apple:device-a")
        let created = try await device.createTask("t", title: "Given up")
        let queued = try await outbox(device)
        let sleeper = ManualSleeper()
        let check = ScriptedVersionCheck(.version("1.15.0"), holdingWith: sleeper)
        let engine = device.engine(server, versionCheck: check)

        let caller = Task { await engine.sync() }
        await sleeper.waitForSleepers(1)
        caller.cancel()

        #expect(await caller.value.outcome == .cancelled)
        #expect(server.requests.isEmpty)
        #expect(try await outbox(device) == queued)

        let next = Task { await engine.sync() }
        await sleeper.waitForSleepers(1)
        sleeper.releaseAll()
        #expect(await next.value.outcome == .completed)
        #expect(check.calls == 2)
        #expect(server.applied == created)
    }

    @Test(
        "Triggers during a check share the next run; only a reconnect among them reads the version again",
        arguments: [false, true])
    func overlappingTriggers(reconnect: Bool) async throws {
        let server = FakeSyncServer()
        let device = Device("opentodo-apple:device-a")
        let sleeper = ManualSleeper()
        let check = ScriptedVersionCheck(.version("1.15.0"), holdingWith: sleeper)
        let engine = device.engine(server, versionCheck: check)
        try await device.createTask("t", title: "First")

        let first = Task { await engine.sync() }
        await sleeper.waitForSleepers(1)
        try await device.createTask("u", title: "Second")
        var triggers: [SyncTrigger] = [.foreground, .periodic, .pushHint(cursor: nil), .manual]
        if reconnect { triggers.insert(.networkAvailable, at: 1) }
        for trigger in triggers { await engine.trigger(trigger) }
        sleeper.releaseAll()
        #expect(await first.value.outcome == (reconnect ? .skipped : .completed))
        if reconnect {
            #expect(server.requests.isEmpty)
            await sleeper.waitForSleepers(1)
            sleeper.releaseAll()
        }
        await engine.waitUntilIdle()

        #expect(check.calls == (reconnect ? 2 : 1))
        #expect(check.mostAtOnce == 1, "Checks never overlap")
        #expect(server.ids("task") == ["t", "u"])
        #expect(try await outbox(device).isEmpty)
    }

    @Test("A late response from the previous connection cannot authorize the next upload")
    func reconnectToOlderDuringCheck() async throws {
        let server = FakeSyncServer()
        let device = Device("opentodo-apple:device-a")
        try await device.createTask("t", title: "Kept")
        let queued = try await outbox(device)
        let sleeper = ManualSleeper()
        let check = ScriptedVersionCheck(.version("1.15.0"), holdingWith: sleeper)
        let engine = device.engine(server, versionCheck: check)
        let first = Task { await engine.sync() }
        await sleeper.waitForSleepers(1)
        check.answer(.version("1.5.0"))
        await engine.trigger(.networkAvailable)
        sleeper.releaseAll()
        _ = await first.value
        await sleeper.waitForSleepers(1)
        sleeper.releaseAll()
        await engine.waitUntilIdle()
        #expect(engine.currentActivity.lastError == old)
        #expect(server.requests.isEmpty)
        #expect(try await outbox(device) == queued)
    }

    @Test("A reconnect while the version of an old server is being read is not lost")
    func reconnectDuringRefusingCheck() async throws {
        let server = FakeSyncServer()
        let device = Device("opentodo-apple:device-a")
        let sleeper = ManualSleeper()
        let check = ScriptedVersionCheck(.version("1.5.0"), holdingWith: sleeper)
        let engine = device.engine(server, versionCheck: check)
        let created = try await device.createTask("t", title: "Kept")

        let first = Task { await engine.sync(manual: false) }
        await sleeper.waitForSleepers(1)
        // The server is updated and the network comes back while the old answer is on its way.
        check.answer(.version("1.15.0"))
        await engine.trigger(.networkAvailable)
        sleeper.releaseAll()
        _ = await first.value
        await sleeper.waitForSleepers(1)
        sleeper.releaseAll()
        await engine.waitUntilIdle()

        #expect(check.calls == 2)
        #expect(server.applied == created)
        #expect(engine.currentActivity.lastError == nil)
    }
}
