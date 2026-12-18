import Foundation
import OpenTodoAPI
import OpenTodoModel
import Synchronization
import Testing

@testable import OpenTodoPersistence
@testable import OpenTodoSync

/// The wire between the engine and the fake server (audit R3). An exchange named in `held`
/// waits on the wire until the test releases it, or until the task that sends it is
/// cancelled, which ends it as `URLSession` does: with `CancellationError` (or with
/// `cancellationFailure`, for a transport that reports it as a failure). `afterAnswer` runs
/// inside the exchange once the server answered, in the sending task. The test waits for an
/// exchange to be on the wire without sleeping.
final class WireGate: SyncTransport {
    private struct State {
        var count = 0
        var held: Set<Int>
        var waiting: [Int: CheckedContinuation<Void, any Error>] = [:]
        var released: Set<Int> = []
        var arrived: Set<Int> = []
        var arrivals: [Int: [CheckedContinuation<Void, Never>]] = [:]
        var cancelled: [Int] = []
        var requests: [SyncRequest] = []
        var answers: [SyncResponse] = []
    }

    let server: FakeSyncServer
    private let state: Mutex<State>
    private let cancellationFailure: AppError?
    private let afterAnswer: @Sendable (Int) -> Void

    init(
        _ server: FakeSyncServer, holding held: Set<Int> = [], cancellationFailure: AppError? = nil,
        afterAnswer: @escaping @Sendable (Int) -> Void = { _ in }
    ) {
        self.server = server
        self.state = Mutex(State(held: held))
        self.cancellationFailure = cancellationFailure
        self.afterAnswer = afterAnswer
    }

    /// The exchanges whose request was cancelled on the wire, in order.
    var cancelled: [Int] { state.withLock { $0.cancelled } }
    /// Every request that reached the wire, also those cancelled there.
    var requests: [SyncRequest] { state.withLock { $0.requests } }
    /// Every answer the server gave, in order.
    var answers: [SyncResponse] { state.withLock { $0.answers } }

    func exchange(_ request: SyncRequest) async throws -> SyncResponse {
        let (index, holds) = state.withLock { state in
            defer { state.count += 1 }
            state.requests.append(request)
            return (state.count, state.held.contains(state.count))
        }
        if holds { try await hold(index) }
        let answer = try await server.exchange(request)
        state.withLock { $0.answers.append(answer) }
        afterAnswer(index)
        return answer
    }

    private func hold(_ index: Int) async throws {
        let failure: any Error = cancellationFailure ?? CancellationError()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                let (arrivals, go) = state.withLock { state -> ([CheckedContinuation<Void, Never>], Bool?) in
                    state.arrived.insert(index)
                    let arrivals = state.arrivals.removeValue(forKey: index) ?? []
                    if Task.isCancelled {
                        state.cancelled.append(index)
                        return (arrivals, false)
                    }
                    if state.released.contains(index) { return (arrivals, true) }
                    state.waiting[index] = continuation
                    return (arrivals, nil)
                }
                switch go {
                case true?: continuation.resume()
                case false?: continuation.resume(throwing: failure)
                case nil: break
                }
                for arrival in arrivals { arrival.resume() }
            }
        } onCancel: {
            let waiting = state.withLock { state -> CheckedContinuation<Void, any Error>? in
                guard let waiting = state.waiting.removeValue(forKey: index) else { return nil }
                state.cancelled.append(index)
                return waiting
            }
            waiting?.resume(throwing: failure)
        }
    }

    /// Returns once exchange `index` is on the wire (or was cancelled when it got there).
    func waitUntilOnWire(_ index: Int) async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let arrived = state.withLock { state -> Bool in
                if state.arrived.contains(index) { return true }
                state.arrivals[index, default: []].append(continuation)
                return false
            }
            if arrived { continuation.resume() }
        }
    }

    /// Lets exchange `index` go on to the server; nothing when it ended already.
    func release(_ index: Int) {
        let waiting = state.withLock { state in
            state.released.insert(index)
            return state.waiting.removeValue(forKey: index)
        }
        waiting?.resume()
    }
}

/// Who a run is for (audit R3): a run belongs to the callers that wait for it and, for the
/// runs the engine starts itself, to the engine until ``SyncEngine/cancelScheduledRuns()``.
/// When the background time ends, its caller leaves and the scheduled runs are cancelled: a
/// run nobody else waits for cancels its request on the wire and fetches no further page,
/// while a transaction in progress still commits. A foreground caller keeps its run. Every
/// order is driven by the test: requests wait on a ``WireGate``, nothing sleeps.
@Suite("SyncEngine: a run belongs to its callers (audit R3)", .timeLimit(.minutes(1)))
struct SyncRunOwnershipTests {
    private func configuration(
        cap: Int = 10_000, automatic: Bool = false, opsPerRequest: Int? = nil
    ) -> SyncEngineConfiguration {
        var configuration = SyncEngineConfiguration.tests
        configuration.maximumExchangesPerRun = cap
        configuration.automaticSync = automatic
        if let opsPerRequest { configuration.opsPerRequest = opsPerRequest }
        return configuration
    }

    private func remoteTasks(_ server: FakeSyncServer, count: Int, pageSize: Int) {
        server.update { $0.pageSize = pageSize }
        for index in 0..<count {
            server.write("task", "remote-\(index)", "title", .string("Item \(index)"), ts: Int64(10 + index))
        }
    }

    private func duplicates(_ server: FakeSyncServer) -> Int {
        server.state.withLock { $0.duplicates }
    }

    /// The next run on the same store, as after the app came back: it goes on from the
    /// stored cursor and outbox, and every op reaches the server once.
    private func expectConverges(
        _ device: Device, _ server: FakeSyncServer, created: Int, tasks: Int,
        sourceLocation: SourceLocation = #_sourceLocation
    ) async throws {
        let resumed = await device.engine(server).sync()
        #expect(resumed.outcome == .completed, sourceLocation: sourceLocation)
        #expect(try await device.store.syncCheckpoint().cursor == server.latestSeq, sourceLocation: sourceLocation)
        #expect(try await device.store.pendingOps(.all, limit: nil).isEmpty, sourceLocation: sourceLocation)
        #expect(server.applied == created, "every op arrived", sourceLocation: sourceLocation)
        #expect(duplicates(server) == 0, "no op was sent twice", sourceLocation: sourceLocation)
        #expect(try await device.tasks().count == tasks, sourceLocation: sourceLocation)
    }

    // MARK: - The background time ends

    @Test("Expiry cancels the HTTP request and stops paging. The next sync converges.")
    func expiryDuringRequest() async throws {
        let server = FakeSyncServer()
        remoteTasks(server, count: 6, pageSize: 1)
        let device = Device("opentodo-apple:device-a")
        var created = 0
        for index in 0..<4 { created += try await device.createTask("local-\(index)", title: "Mine \(index)") }
        let gate = WireGate(server, holding: [2])
        // One task's changes per request: the third request carries changes too.
        let engine = device.engine(gate, configuration: configuration(opsPerRequest: 1))

        let background = Task { await engine.sync(manual: false) }
        await gate.waitUntilOnWire(2)
        // The task's expiration handler: its run loses its only owner, then what the engine
        // scheduled is cancelled (``BackgroundRefreshSteps/cancelSync``).
        background.cancel()
        await engine.cancelScheduledRuns()
        // Lets a request through that nothing cancelled.
        gate.release(2)
        let report = await background.value

        #expect(report.outcome == .cancelled)
        #expect(gate.cancelled == [2], "the request on the wire was cancelled")
        #expect(server.requests.count == 2, "no page after the expiry")
        let answered = try #require(gate.answers.last)
        #expect(try await device.store.syncCheckpoint().cursor == answered.cursor)
        let unanswered = Set(try #require(gate.requests.last).ops.map(\.id))
        #expect(!unanswered.isEmpty, "the cancelled request carried changes")
        let pending = Set(try await device.store.pendingOps(.all, limit: nil).map(\.id.rawValue))
        #expect(unanswered.isSubset(of: pending), "they wait in the outbox with their IDs")

        try await expectConverges(device, server, created: created, tasks: 10)
    }

    @Test("Expiry during a write lets the transaction commit and stops paging. The next sync converges.")
    func expiryDuringCommit() async throws {
        let server = FakeSyncServer()
        remoteTasks(server, count: 6, pageSize: 1)
        // GRDB rolls a cancelled task's write back: only the app's store shows it.
        let device = try Device(sqlite: "opentodo-apple:device-a")
        let created = try await device.createTask("local", title: "Mine")
        let background = Mutex<Task<SyncRunReport, Never>?>(nil)
        let repairs = Mutex<[Bool]>([])
        let gate = WireGate(server) { index in
            // The expiration handler runs once the second answer is in, before it is stored.
            if index == 1 { background.withLock { $0 }?.cancel() }
        }
        let engine = SyncEngine(
            store: device.store, transport: gate, clock: device.clock.engineClock,
            configuration: configuration(opsPerRequest: 2),
            afterPull: { _ in repairs.withLock { $0.append(Task.isCancelled) } })

        let run = background.withLock { slot in
            let task = Task { await engine.sync(manual: false) }
            slot = task
            return task
        }
        let report = await run.value
        await engine.cancelScheduledRuns()

        #expect(report.outcome == .cancelled)
        #expect(server.requests.count == 2, "no page after the expiry")
        let answered = try #require(gate.answers.last)
        #expect(try await device.store.syncCheckpoint().cursor == answered.cursor, "the answer was stored")
        let acknowledged = Set(server.requests.flatMap(\.ops).map(\.id))
        let pending = Set(try await device.store.pendingOps(.all, limit: nil).map(\.id.rawValue))
        #expect(acknowledged.isDisjoint(with: pending), "what the server confirmed left the outbox")
        #expect(repairs.withLock { $0 } == [true], "the post-pull hook sees cancellation after the commit")

        try await expectConverges(device, server, created: created, tasks: 7)
    }

    @Test("Post-pull work that needs the network stops on expiry and resumes on the next empty pull")
    func expireBeforeRepair() async throws {
        let server = FakeSyncServer()
        remoteTasks(server, count: 1, pageSize: 10)
        let device = Device("opentodo-apple:device-a")
        let background = Mutex<Task<SyncRunReport, Never>?>(nil)
        let repairs = Mutex(0)
        let gate = WireGate(server) { index in
            if index == 0 { background.withLock { $0 }?.cancel() }
        }
        let engine = SyncEngine(
            store: device.store, transport: gate, clock: device.clock.engineClock, configuration: configuration(),
            afterPull: { _ in
                if !Task.isCancelled { repairs.withLock { $0 += 1 } }
            })
        let run = background.withLock { slot in
            let task = Task { await engine.sync(manual: false) }
            slot = task
            return task
        }
        #expect(await run.value.opsPulled > 0)
        #expect(repairs.withLock { $0 } == 0)
        #expect(await engine.sync().opsPulled == 0)
        #expect(repairs.withLock { $0 } == 1)
        #expect(await engine.sync().outcome == .completed)
        #expect(repairs.withLock { $0 } == 1)
    }

    @Test("A foreground run queued behind the background's runs to the end; only the background's run is cancelled")
    func foregroundQueuedBehind() async throws {
        let server = FakeSyncServer()
        remoteTasks(server, count: 4, pageSize: 1)
        let device = Device("opentodo-apple:device-a")
        let created = try await device.createTask("local", title: "Mine")
        let gate = WireGate(server, holding: [1])
        let engine = device.engine(gate, configuration: configuration(opsPerRequest: 2))

        let background = Task { await engine.sync(manual: false) }
        await gate.waitUntilOnWire(1)
        // Pull to refresh while the background run is out: queued after it.
        let foreground = Task { await engine.sync() }
        background.cancel()
        await engine.cancelScheduledRuns()
        gate.release(1)

        #expect(await foreground.value.outcome == .completed)
        #expect(await background.value.outcome == .cancelled)
        #expect(gate.cancelled == [1], "only the background's request was cancelled")
        #expect(try await device.store.syncCheckpoint().cursor == server.latestSeq)
        #expect(try await device.store.pendingOps(.all, limit: nil).isEmpty)
        #expect(server.applied == created)
        #expect(duplicates(server) == 0)
    }

    @Test("A run the engine queued itself never starts once the background time ended before it")
    func automaticRunBeforeStart() async throws {
        let server = FakeSyncServer()
        remoteTasks(server, count: 3, pageSize: 1)
        let device = Device("opentodo-apple:device-a")
        let gate = WireGate(server, holding: [0])
        let engine = device.engine(gate)

        let foreground = Task { await engine.sync() }
        await gate.waitUntilOnWire(0)
        // Queued behind the foreground run; only the engine wants it.
        await engine.trigger(.periodic)
        await engine.cancelScheduledRuns()
        gate.release(0)

        #expect(await foreground.value.outcome == .completed)
        await engine.waitUntilIdle()
        #expect(server.requests.count == 3, "the queued run sent nothing")
        #expect(gate.cancelled.isEmpty)
        #expect(engine.currentActivity.isSyncing == false)
    }

    /// Lets the callers reach the engine (yielding, no sleeping) until the queued run has
    /// `callers` of them.
    private func waitForQueuedRun(_ engine: SyncEngine, callers: Int) async throws {
        for _ in 0..<10_000 where await engine.queuedRunOwners()?.callers != callers { await Task.yield() }
        try #require(await engine.queuedRunOwners()?.callers == callers)
    }

    @Test("A foreground caller that joined the background's queued run keeps it to the end")
    func foregroundJoinsQueuedRun() async throws {
        let server = FakeSyncServer()
        remoteTasks(server, count: 4, pageSize: 1)
        let device = Device("opentodo-apple:device-a")
        let created = try await device.createTask("local", title: "Mine")
        let gate = WireGate(server, holding: [0])
        let engine = device.engine(gate)

        let first = Task { await engine.sync() }
        await gate.waitUntilOnWire(0)
        // Both wait for the run queued behind the first one.
        let background = Task { await engine.sync(manual: false) }
        let foreground = Task { await engine.sync() }
        try await waitForQueuedRun(engine, callers: 2)
        background.cancel()
        await engine.cancelScheduledRuns()
        #expect(await engine.queuedRunOwners()?.callers == 1, "the foreground caller still owns it")
        gate.release(0)

        #expect(await first.value.outcome == .completed)
        let shared = await foreground.value
        #expect(shared.outcome == .completed)
        #expect(shared.exchanges == 1)
        #expect(await background.value == shared, "the background caller saw the run it left end")
        #expect(gate.cancelled.isEmpty, "nothing of the foreground's work was cancelled")
        #expect(try await device.store.syncCheckpoint().cursor == server.latestSeq)
        #expect(server.applied == created)
        #expect(duplicates(server) == 0)
    }

    @Test("An expired queued run sends nothing. A later caller gets its own run.")
    func expiryBeforeStart() async throws {
        let server = FakeSyncServer()
        remoteTasks(server, count: 3, pageSize: 1)
        let device = Device("opentodo-apple:device-a")
        let gate = WireGate(server, holding: [0])
        let engine = device.engine(gate)

        let first = Task { await engine.sync() }
        await gate.waitUntilOnWire(0)
        let background = Task { await engine.sync(manual: false) }
        try await waitForQueuedRun(engine, callers: 1)
        background.cancel()
        #expect(await engine.queuedRunOwners() == nil, "abandoned at once: nobody can join it")
        await engine.cancelScheduledRuns()
        gate.release(0)

        let firstReport = await first.value
        #expect(firstReport.outcome == .completed)
        #expect(await background.value.outcome == .cancelled)
        #expect(server.requests.count == firstReport.exchanges, "the abandoned run sent nothing")
        #expect(engine.currentActivity.isSyncing == false)

        let later = await engine.sync()
        #expect(later.outcome == .completed)
        #expect(later.exchanges == 1)
        #expect(gate.cancelled.isEmpty)
    }

    @Test("A caller cancelled before it asks sends nothing")
    func cancelledBeforeAsking() async throws {
        let server = FakeSyncServer()
        remoteTasks(server, count: 2, pageSize: 1)
        let device = Device("opentodo-apple:device-a")
        let engine = device.engine(server, configuration: configuration(automatic: true))

        let asked = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            let single = await engine.sync(manual: false)
            let following = await engine.syncFollowingContinuations(manual: false)
            let occurrence = await #expect(throws: CancellationError.self) { try await engine.syncForOccurrence() }
            return (single.outcome, following.outcome, occurrence != nil)
        }
        let (single, following, threw) = await asked.value
        #expect(single == .cancelled)
        #expect(following == .cancelled)
        #expect(threw)
        await engine.waitUntilIdle()
        #expect(server.requests.isEmpty)
    }

    @Test("A run abandoned on a failed request arms no retry; the status shows the failure, the next trigger runs")
    func abandonedArmsNoRetry() async throws {
        let server = FakeSyncServer()
        remoteTasks(server, count: 3, pageSize: 1)
        let device = Device("opentodo-apple:device-a")
        // A transport that reports the cancelled request as a timeout.
        let gate = WireGate(server, holding: [1], cancellationFailure: .timeout())
        let sleeper = ManualSleeper()
        let engine = device.engine(
            gate, configuration: configuration(automatic: true),
            clock: device.clock.engineClock(sleep: { try await sleeper.sleep($0) }))

        let background = Task { await engine.sync(manual: false) }
        await gate.waitUntilOnWire(1)
        background.cancel()

        #expect(await background.value.outcome == .stopped(.timeout()))
        #expect(gate.cancelled == [1])
        #expect(sleeper.waiting == 0, "no retry is armed for a run nobody owns")
        #expect(engine.currentActivity.lastError == .timeout())
        #expect(engine.currentActivity.isSyncing == false)

        await engine.trigger(.foreground)
        await engine.waitUntilIdle()
        #expect(try await device.store.syncCheckpoint().cursor == server.latestSeq)
        #expect(engine.currentActivity == SyncActivity())
    }

    @Test("A 429 that ends a run abandoned on the wire is kept, also after a restart, and arms nothing")
    func abandonedKeepsRetryAfter() async throws {
        let server = FakeSyncServer()
        remoteTasks(server, count: 3, pageSize: 1)
        let device = Device("opentodo-apple:device-a")
        let gate = WireGate(server, holding: [1], cancellationFailure: .rateLimited(retryAfter: 120))
        let sleeper = ManualSleeper()
        let engine = device.engine(
            gate, configuration: configuration(automatic: true),
            clock: device.clock.engineClock(sleep: { try await sleeper.sleep($0) }))

        let background = Task { await engine.sync(manual: false) }
        await gate.waitUntilOnWire(1)
        background.cancel()
        #expect(await background.value.outcome == .stopped(.rateLimited(retryAfter: 120)))
        #expect(sleeper.waiting == 0, "nothing is armed for the abandoned run")
        await engine.cancelScheduledRuns()

        let restarted = device.engine(server)
        #expect(await restarted.sync(manual: false).outcome == .skipped, "the server's wait still holds")
        device.clock.advance(by: 120)
        #expect(await restarted.sync(manual: false).outcome == .completed)
        #expect(try await device.store.syncCheckpoint().cursor == server.latestSeq)
    }

    // MARK: - The rest of a yielded run

    @Test("A caller that follows the rest of a yielded run waits for it to the end")
    func followsContinuations() async throws {
        let server = FakeSyncServer()
        remoteTasks(server, count: 5, pageSize: 1)
        let device = Device("opentodo-apple:device-a")
        let engine = device.engine(server, configuration: configuration(cap: 2, automatic: true))

        let report = await engine.syncFollowingContinuations(manual: false)

        #expect(report.outcome == .completed)
        #expect(server.requests.map(\.cursor) == [0, 1, 2, 3, 4])
        #expect(engine.currentActivity == SyncActivity())
    }

    @Test("Background time ends during the rest of a run its caller follows: the request is cancelled, nothing follows")
    func followerExpires() async throws {
        let server = FakeSyncServer()
        remoteTasks(server, count: 6, pageSize: 1)
        let device = Device("opentodo-apple:device-a")
        let gate = WireGate(server, holding: [2])
        let engine = device.engine(gate, configuration: configuration(cap: 2, automatic: true))

        let background = Task { await engine.syncFollowingContinuations(manual: false) }
        await gate.waitUntilOnWire(2)
        background.cancel()
        #expect(gate.cancelled.isEmpty, "the engine still owns the rest of the run until its runs are cancelled")
        await engine.cancelScheduledRuns()
        #expect(gate.cancelled == [2])
        gate.release(2)

        #expect(await background.value.outcome == .cancelled)
        await engine.waitUntilIdle()
        #expect(server.requests.count == 2, "no page after the expiry")
        #expect(engine.currentActivity.isSyncing == false)
        try await expectConverges(device, server, created: 0, tasks: 6)
    }

    @Test("Background time ends during the rest of a yielded run: its request is cancelled, no page follows")
    func expiryDuringContinuation() async throws {
        let server = FakeSyncServer()
        remoteTasks(server, count: 6, pageSize: 1)
        let device = Device("opentodo-apple:device-a")
        let gate = WireGate(server, holding: [2])
        let engine = device.engine(gate, configuration: configuration(cap: 2, automatic: true))

        let background = Task { await engine.sync(manual: false) }
        // The background's own run yielded; the engine's continuation is on the wire.
        await gate.waitUntilOnWire(2)
        background.cancel()
        await engine.cancelScheduledRuns()
        gate.release(2)

        #expect(await background.value.outcome == .yielded)
        await engine.waitUntilIdle()
        #expect(gate.cancelled == [2])
        #expect(server.requests.count == 2, "no page after the expiry")
        #expect(try await device.store.syncCheckpoint().cursor == gate.answers.last?.cursor)
        #expect(engine.currentActivity.isSyncing == false)

        try await expectConverges(device, server, created: 0, tasks: 6)
    }

    @Test("A series action in front keeps the rest of its run when the background time ends elsewhere")
    func foregroundKeepsContinuations() async throws {
        let server = FakeSyncServer()
        remoteTasks(server, count: 5, pageSize: 1)
        let device = Device("opentodo-apple:device-a")
        let slot = Mutex<SyncEngine?>(nil)
        let transport = HookedTransport(server) { index in
            // A background refresh's time ends while the series action's first run is out.
            if index == 1 { await slot.withLock { $0 }?.cancelScheduledRuns() }
        }
        let engine = device.engine(transport, configuration: configuration(cap: 2, automatic: true))
        slot.withLock { $0 = engine }

        #expect(try await engine.syncForOccurrence() == .completed)
        #expect(server.requests.map(\.cursor) == [0, 1, 2, 3, 4])
    }
}
