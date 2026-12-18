import Foundation
import OpenTodoSync
import Synchronization
import Testing
@testable import OpenTodoFeatures

/// Background sync on iPhone and Mac (issue #377): what is asked of the system and when,
/// the flush on the way to the background, and the Mac's triggers without a window.
@MainActor
@Suite("Background sync (issue #377)")
struct BackgroundSyncTests {
    /// The system's two task queues: what was submitted, and which of them refuse.
    final class Tasks: Sendable {
        private let state = Mutex<(log: [String], refused: Set<String>)>(([], []))

        var log: [String] { state.withLock { $0.log } }

        func refuse(_ name: String) { state.withLock { _ = $0.refused.insert(name) } }

        func requests(_ name: String, kind: BackgroundSyncKind) -> BackgroundRefreshRequests {
            BackgroundRefreshRequests(interval: BackgroundSyncSchedule.earliestStart(for: kind)) { [self] date in
                try state.withLock { state in
                    if state.refused.contains(name) { throw CocoaError(.featureUnsupported) }
                    state.log.append("\(name) \(Int(date.timeIntervalSinceReferenceDate))")
                }
            }
        }

        func both(registered: Bool = true) -> BackgroundSyncRequests {
            let requests = BackgroundSyncRequests(
                refresh: requests("refresh", kind: .refresh), processing: requests("processing", kind: .processing))
            if registered {
                requests.refresh.register { true }
                requests.processing.register { true }
            }
            return requests
        }
    }

    /// The system's background time: tokens handed out and given back, and the handlers
    /// to call when the time is up.
    @MainActor
    final class BackgroundTime {
        var grants = true
        private(set) var begun: [Int] = []
        private(set) var ended: [Int] = []
        private var handlers: [Int: @MainActor @Sendable () -> Void] = [:]

        var system: BackgroundFlush.System {
            BackgroundFlush.System(
                begin: { [self] expired in
                    guard grants else { return nil }
                    let token = begun.count + 1
                    begun.append(token)
                    handlers[token] = expired
                    return token
                },
                end: { [self] token in ended.append(token) })
        }

        func expire(_ token: Int) { handlers[token]?() }
    }

    /// A flush the test holds until it lets it go.
    @MainActor
    final class HeldWork {
        private(set) var starts = 0
        private(set) var finishes = 0
        private(set) var cancels = 0
        var mayRun = true
        var hasPending = true
        private(set) var prepares = 0
        private var gates: [CheckedContinuation<Void, Never>] = []

        var isWaiting: Bool { !gates.isEmpty }

        func release() {
            let waiting = gates
            gates = []
            for gate in waiting { gate.resume() }
        }

        func flush(_ time: BackgroundTime) -> BackgroundFlush {
            BackgroundFlush(
                system: time.system, mayRun: { [self] in mayRun },
                prepare: { [self] in prepares += 1 },
                hasPendingChanges: { [self] in hasPending },
                flush: { [self] in
                    starts += 1
                    await withCheckedContinuation { gates.append($0) }
                    finishes += 1
                },
                cancel: { [self] in cancels += 1 })
        }
    }

    private let now = Date(timeIntervalSinceReferenceDate: 800_000_000)
    let sleeper = ManualSleeper()
    let log = TargetLog()

    // MARK: - Schedule

    @Test("iPhone: the refresh is asked for 15 min ahead, the processing run an hour; the Mac polls every 5 min")
    func schedule() {
        #expect(BackgroundSyncSchedule.refreshEarliestStart == 15 * 60)
        #expect(BackgroundSyncSchedule.earliestStart(for: .refresh) == 15 * 60)
        #expect(BackgroundSyncSchedule.earliestStart(for: .processing) == 60 * 60)
        #expect(BackgroundSyncSchedule.macPollInterval == 5 * 60)
        #expect(BackgroundSyncSchedule.macPollTolerance < BackgroundSyncSchedule.macPollInterval)
    }

    @Test("Both tasks are asked for together, each with its own earliest start")
    func bothRequests() {
        let tasks = Tasks()
        let requests = tasks.both()
        let taken = requests.scheduleNext(now: now)
        #expect(taken.refresh && taken.processing)
        #expect(tasks.log == ["refresh 800000900", "processing 800003600"])
        #expect(requests.requests(for: .refresh) === requests.refresh)
        #expect(requests.requests(for: .processing) === requests.processing)
    }

    @Test("A task the system refuses never keeps the other from being asked")
    func oneRefused() {
        let refreshRefused = Tasks()
        refreshRefused.refuse("refresh")
        let first = refreshRefused.both().scheduleNext(now: now)
        #expect(!first.refresh && first.processing)
        #expect(refreshRefused.log == ["processing 800003600"])

        let processingRefused = Tasks()
        processingRefused.refuse("processing")
        let second = processingRefused.both().scheduleNext(now: now)
        #expect(second.refresh && !second.processing)
        #expect(processingRefused.log == ["refresh 800000900"])
    }

    @Test("Nothing is submitted for a task the system did not register")
    func unregistered() {
        let tasks = Tasks()
        let requests = tasks.both(registered: false)
        requests.refresh.register { true }
        requests.processing.register { false }
        let taken = requests.scheduleNext(now: now)
        #expect(taken.refresh && !taken.processing)
        #expect(tasks.log == ["refresh 800000900"])
    }

    // MARK: - Rescheduling on every path

    @Test("The next run is asked for at launch, when an account opens and on the way to the background")
    func reschedulesOnEveryEvent() {
        let tasks = Tasks()
        let requests = tasks.both()
        let lifecycle = BackgroundSyncLifecycle(sync: nil, live: nil) { requests.scheduleNext(now: self.now) }
        lifecycle.launched()
        #expect(tasks.log.count == 2)
        lifecycle.accountOpened()
        #expect(tasks.log.count == 4)
        lifecycle.enteredBackground()
        #expect(tasks.log.count == 6)
        // The Mac's events ask nothing of the iPhone's task scheduler.
        lifecycle.pollTimerFired()
        lifecycle.systemDidWake()
        #expect(tasks.log.count == 6)
    }

    @Test("Every run asks for the next one: finished, expired, or with nothing to refresh")
    func reschedulesAfterEveryRun() async {
        let requested = Mutex(0)
        let next: @Sendable () -> Void = { requested.withLock { $0 += 1 } }

        let finished = BackgroundRefreshRun(
            steps: BackgroundRefreshSteps(sync: {}, cancelSync: {}, reschedule: {}, scheduleNext: next))
        #expect(await finished.run())
        #expect(requested.withLock { $0 } == 1)

        let expired = BackgroundRefreshRun(
            steps: BackgroundRefreshSteps(sync: {}, cancelSync: {}, reschedule: {}, scheduleNext: next))
        expired.expire()
        #expect(await expired.run() == false)
        #expect(requested.withLock { $0 } == 2)

        let idle = BackgroundRefreshRun(steps: .idle(scheduleNext: next))
        #expect(await idle.run())
        #expect(requested.withLock { $0 } == 3)
    }

    @Test("A run publishes to the widgets and the Watch after the reminders; an expired run does not")
    func publishStep() async {
        let log = Mutex<[String]>([])
        let record: @Sendable (String) -> Void = { entry in log.withLock { $0.append(entry) } }
        let steps = BackgroundRefreshSteps(
            sync: { record("sync") }, cancelSync: { record("cancelSync") }, reschedule: { record("reschedule") },
            publish: { record("publish") }, scheduleNext: { record("scheduleNext") })
        #expect(await BackgroundRefreshRun(steps: steps).run())
        #expect(log.withLock { $0 } == ["sync", "reschedule", "publish", "scheduleNext"])

        log.withLock { $0 = [] }
        let expired = BackgroundRefreshRun(steps: steps)
        expired.expire()
        #expect(await expired.run() == false)
        #expect(!log.withLock { $0 }.contains("publish"))
        #expect(log.withLock { $0 }.contains("scheduleNext"))
    }

    // MARK: - Flush

    @Test("Going to the background flushes inside background time, which ends once when the flush is done")
    func flushes() async throws {
        let time = BackgroundTime()
        let work = HeldWork()
        let flush = work.flush(time)
        #expect(flush.start())
        #expect(time.begun == [1])
        try await waitUntil { work.isWaiting }
        #expect(flush.isRunning)
        #expect(time.ended.isEmpty, "The time is kept while the flush runs")

        work.release()
        await flush.waitUntilDone()
        try await waitUntil { !flush.isRunning }
        #expect(work.finishes == 1)
        #expect(time.ended == [1])
        // The system's handler after the end does nothing more.
        time.expire(1)
        #expect(time.ended == [1])
        #expect(work.cancels == 0)
    }

    @Test("One flush at a time; the next trip to the background starts another")
    func oneAtATime() async throws {
        let time = BackgroundTime()
        let work = HeldWork()
        let flush = work.flush(time)
        #expect(flush.start())
        #expect(!flush.start())
        try await waitUntil { work.isWaiting }
        #expect(!flush.start())
        #expect(time.begun == [1])
        work.release()
        try await waitUntil { !flush.isRunning }

        #expect(flush.start())
        try await waitUntil { work.isWaiting }
        #expect(time.begun == [1, 2])
        work.release()
        try await waitUntil { !flush.isRunning }
        #expect(time.ended == [1, 2])
        #expect(work.starts == 2)
    }

    @Test("Time up: the background time ends at once, exactly once, and the engine's scheduled runs stop")
    func flushExpires() async throws {
        let time = BackgroundTime()
        let work = HeldWork()
        let flush = work.flush(time)
        flush.start()
        try await waitUntil { work.isWaiting }

        time.expire(1)
        #expect(time.ended == [1])
        #expect(!flush.isRunning)
        try await waitUntil { work.cancels == 1 }
        time.expire(1)
        #expect(time.ended == [1])

        // The held flush ends later: the time is not given back twice.
        work.release()
        try await waitUntil { work.finishes == 1 }
        #expect(time.ended == [1])
        #expect(work.cancels == 1)
    }

    @Test("Expiration inside the time request returns the grant once and starts no work")
    func expireInsideBegin() async {
        let cancelled = AsyncStream<Void>.makeStream()
        var ended: [Int] = []
        let system = BackgroundFlush.System(
            begin: { expired in
                expired()
                return 42
            }, end: { ended.append($0) })
        let flush = BackgroundFlush(
            system: system, mayRun: { true },
            prepare: { Issue.record("Intake after expiration") }, hasPendingChanges: { true },
            flush: { Issue.record("Sync after expiration") },
            cancel: { cancelled.continuation.finish() })
        #expect(flush.start())
        #expect(!flush.isRunning)
        #expect(ended == [42])
        var iterator = cancelled.stream.makeAsyncIterator()
        _ = await iterator.next()
        #expect(ended == [42])
    }

    @Test("A late expiration of an earlier flush never ends a later flush's time")
    func staleExpiration() async throws {
        let time = BackgroundTime()
        let work = HeldWork()
        let flush = work.flush(time)
        flush.start()
        try await waitUntil { work.isWaiting }
        work.release()
        try await waitUntil { !flush.isRunning }

        flush.start()
        try await waitUntil { work.isWaiting }
        time.expire(1)
        #expect(flush.isRunning)
        #expect(time.ended == [1])
        work.release()
        try await waitUntil { !flush.isRunning }
        #expect(time.ended == [1, 2])
    }

    @Test("Signed out or waiting for Sign in again: no background time is asked for and nothing is sent")
    func flushGate() {
        let time = BackgroundTime()
        let work = HeldWork()
        work.mayRun = false
        let flush = work.flush(time)
        #expect(!flush.start())
        #expect(time.begun.isEmpty)
        #expect(work.starts == 0)
    }

    @Test("Nothing waits to be sent: the queue is still taken in, no sync starts, the time is given back")
    func nothingPending() async throws {
        let time = BackgroundTime()
        let work = HeldWork()
        work.hasPending = false
        let flush = work.flush(time)
        let tasks = Tasks()
        let requests = tasks.both()
        let lifecycle = BackgroundSyncLifecycle(sync: nil, live: nil, flush: flush) {
            requests.scheduleNext(now: self.now)
        }
        lifecycle.enteredBackground()
        await flush.waitUntilDone()
        try await waitUntil { !flush.isRunning }
        #expect(work.prepares == 1)
        #expect(work.starts == 0, "No sync run")
        #expect(time.begun == [1])
        #expect(time.ended == [1])
        #expect(tasks.log.count == 2, "The next background runs are still asked for")

        // Later something is pending: the next trip to the background sends it.
        work.hasPending = true
        lifecycle.enteredBackground()
        try await waitUntil { work.isWaiting }
        work.release()
        try await waitUntil { !flush.isRunning }
        #expect(work.starts == 1)
        #expect(work.prepares == 2)
        #expect(time.ended == [1, 2])
    }

    @Test("Without background time from the system the flush still starts and ends nothing")
    func flushWithoutTime() async throws {
        let time = BackgroundTime()
        time.grants = false
        let work = HeldWork()
        let flush = work.flush(time)
        #expect(flush.start())
        try await waitUntil { work.isWaiting }
        work.release()
        try await waitUntil { !flush.isRunning }
        #expect(work.finishes == 1)
        #expect(time.ended.isEmpty)
    }

    @Test("Going to the background asks for the next run and starts the flush")
    func backgroundEvent() async throws {
        let time = BackgroundTime()
        let work = HeldWork()
        let flush = work.flush(time)
        let tasks = Tasks()
        let requests = tasks.both()
        let lifecycle = BackgroundSyncLifecycle(sync: nil, live: nil, flush: flush) {
            requests.scheduleNext(now: self.now)
        }
        lifecycle.launched()
        lifecycle.accountOpened()
        #expect(work.starts == 0, "Only the way to the background flushes")
        #expect(time.begun.isEmpty)

        lifecycle.enteredBackground()
        #expect(tasks.log.count == 6)
        #expect(time.begun == [1])
        try await waitUntil { work.isWaiting }
        work.release()
        try await waitUntil { !flush.isRunning }
        #expect(time.ended == [1])
    }

    // MARK: - Mac: timer, wake, no window

    private func periodic() -> Int { log.triggers.filter { $0 == .periodic }.count }

    @Test("Mac timer: .periodic while no scene is active, with or without a live stream")
    func backgroundPoll() async {
        let scheduler = SyncScheduler(clock: sleeper.clock)
        #expect(!scheduler.backgroundPoll(), "No account: nothing to sync")
        scheduler.attach(log.target)
        #expect(scheduler.backgroundPoll())
        scheduler.setLiveChannelConnected(true)
        #expect(scheduler.backgroundPoll())
        await scheduler.waitUntilTriggersSent()
        #expect(periodic() == 2)
    }

    @Test("Mac timer: nothing while a scene is active (the scheduler's own poll runs then)")
    func backgroundPollWhileActive() async {
        let scheduler = SyncScheduler(clock: sleeper.clock)
        scheduler.attach(log.target)
        scheduler.setSceneActive(true)
        #expect(!scheduler.backgroundPoll())
        scheduler.setSceneActive(false)
        #expect(scheduler.backgroundPoll())
        await scheduler.waitUntilTriggersSent()
        #expect(periodic() == 1)
    }

    @Test("Sign in again pending: the timer and the wake send nothing")
    func pausedSendsNothing() async {
        let scheduler = SyncScheduler(clock: sleeper.clock)
        scheduler.attach(log.target)
        await scheduler.waitUntilTriggersSent()
        scheduler.setPaused(true)
        let lifecycle = BackgroundSyncLifecycle(sync: scheduler, live: nil) {}
        #expect(!scheduler.backgroundPoll())
        lifecycle.pollTimerFired()
        lifecycle.systemDidWake()
        await scheduler.waitUntilTriggersSent()
        #expect(log.triggers == [.launch])

        scheduler.setPaused(false)
        lifecycle.pollTimerFired()
        await scheduler.waitUntilTriggersSent()
        #expect(log.triggers == [.launch, .periodic])
    }

    @Test("Signed out: the timer and the wake send nothing")
    func detachedSendsNothing() async {
        let scheduler = SyncScheduler(clock: sleeper.clock)
        scheduler.attach(log.target)
        await scheduler.waitUntilTriggersSent()
        scheduler.detach()
        let lifecycle = BackgroundSyncLifecycle(sync: scheduler, live: nil) {}
        lifecycle.pollTimerFired()
        lifecycle.systemDidWake()
        await scheduler.waitUntilTriggersSent()
        #expect(log.triggers == [.launch])
    }

    @Test("Wake from sleep: a run starts at once with the backoff cleared")
    func wake() async {
        let scheduler = SyncScheduler(clock: sleeper.clock)
        scheduler.attach(log.target)
        let lifecycle = BackgroundSyncLifecycle(sync: scheduler, live: nil) {}
        lifecycle.systemDidWake()
        await scheduler.waitUntilTriggersSent()
        #expect(log.triggers == [.launch, .networkAvailable])
    }

    @Test("Wake from sleep: the live stream is opened again at once and its first event runs an exchange")
    func wakeReconnectsStream() async throws {
        let server = ScriptedLiveServer()
        let scheduler = SyncScheduler(clock: sleeper.clock)
        scheduler.attach(log.target)
        let live = LiveUpdates(scheduler: scheduler, clock: ManualSleeper().clock)
        live.attach(server.source)
        live.setEnabled(true)
        try await waitUntil { server.hasOpenConnection }
        server.send(.ping)
        try await waitUntil { live.isConnected }
        #expect(server.opens == 1)

        let lifecycle = BackgroundSyncLifecycle(sync: scheduler, live: live) {}
        lifecycle.systemDidWake()
        #expect(!live.isConnected)
        #expect(!scheduler.isLiveChannelConnected)
        try await waitUntil { server.opens == 2 && server.hasOpenConnection }
        #expect(server.closed >= 1, "The connection the computer slept with is let go")
        server.send(.ping)
        try await waitUntil { live.isConnected }
        await scheduler.waitUntilTriggersSent()
        #expect(log.triggers == [.launch, .pushHint(cursor: nil), .networkAvailable, .pushHint(cursor: nil)])
    }

    @Test("Wake from sleep opens no stream that is not wanted: disabled, paused or signed out")
    func wakeWithoutStream() async throws {
        let server = ScriptedLiveServer()
        let scheduler = SyncScheduler(clock: sleeper.clock)
        let live = LiveUpdates(scheduler: scheduler, clock: ManualSleeper().clock)
        live.systemDidWake()
        live.attach(server.source)
        live.systemDidWake()
        live.setEnabled(true)
        try await waitUntil { server.opens == 1 }
        live.setPaused(true)
        live.systemDidWake()
        #expect(live.state == .off)
        live.setPaused(false)
        try await waitUntil { server.opens == 2 }
        live.detach()
        live.systemDidWake()
        #expect(live.state == .off)
        await Task.yield()
        #expect(server.opens == 2)
    }

    @Test("Mac without a window: the stream stays open while no scene is active, and the timer polls")
    func noWindow() async throws {
        let server = ScriptedLiveServer()
        let scheduler = SyncScheduler(clock: sleeper.clock)
        scheduler.attach(log.target)
        let live = LiveUpdates(scheduler: scheduler, clock: ManualSleeper().clock)
        live.attach(server.source)
        // The Mac enables the stream once at launch; the scene phase never closes it.
        live.setEnabled(true)
        scheduler.setSceneActive(true)
        try await waitUntil { server.hasOpenConnection }
        server.send(.ping)
        try await waitUntil { live.isConnected }

        scheduler.setSceneActive(false)
        #expect(live.isConnected)
        #expect(server.hasOpenConnection)
        server.send(.ops(cursor: 7))
        try await waitUntil { log.triggers.contains(.pushHint(cursor: 7)) }
        // The scheduler's own poll is off without an active scene.
        try await waitUntil { sleeper.pending.isEmpty }
        BackgroundSyncLifecycle(sync: scheduler, live: live) {}.pollTimerFired()
        await scheduler.waitUntilTriggersSent()
        #expect(periodic() == 1)
    }
}
