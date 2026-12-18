import Foundation
import OpenTodoCredentials
import OpenTodoModel
import OpenTodoRepository
import Synchronization
import Testing
@testable import OpenTodoFeatures

/// The live background refresh steps against an ``AccountSession`` (issue #156): a real
/// sync run through the session's ``SyncScheduler`` only while signed in and not waiting
/// for "Sign in again", then the reminders, then the next request.
@MainActor
@Suite("Background refresh with an account session")
struct BackgroundRefreshSessionTests {
    let sleeper = ManualSleeper()

    private func session(_ fixture: AccountFixture, log: TargetLog, source: FakeReminderSource) -> AccountSession {
        AccountSession(
            manager: fixture.manager(),
            signInService: LiveSignInService(
                transport: fixture.transport, presenter: fixture.presenter, environment: testEnvironment),
            transport: PausableTransport(fixture.transport), defaultServer: liveHost,
            sync: SyncScheduler(clock: sleeper.clock)
        ) { _, _, _ in
            OpenedRepository(repository: FixtureRepository(projects: [], tasks: []), sync: log.target)
        }
    }

    private func coordinator(_ source: FakeReminderSource) -> (ReminderCoordinator, FakeNotificationCenter) {
        let center = FakeNotificationCenter()
        let settings = ReminderSettingsModel(
            store: InMemoryReminderPreferencesStore(ReminderPreferences(isEnabled: true)), center: center)
        let coordinator = ReminderCoordinator(
            scheduler: ReminderScheduler(center: center, now: { reminderNow }), settings: settings)
        coordinator.follow(source)
        return (coordinator, center)
    }

    private func snapshot() -> ReminderSnapshot {
        ReminderSnapshot(
            tasks: [reminderTask("t")],
            reminders: [timeReminder("r", task: "t", fireAt: reminderNow.adding(minutes: 5))])
    }

    @Test("Signed in: one sync run, then the reminders, then the next request")
    func signedIn() async {
        let fixture = AccountFixture()
        _ = fixture.manager().store(signInResult())
        let log = TargetLog()
        let source = FakeReminderSource(snapshot())
        let session = session(fixture, log: log, source: source)
        let (coordinator, center) = coordinator(source)
        await coordinator.waitUntilIdle()
        let requests = Mutex(0)
        let run = BackgroundRefreshRun(
            steps: .live(session: session, reminders: coordinator) { requests.withLock { $0 += 1 } })
        #expect(await run.run())
        #expect(log.refreshes == 1)
        #expect(center.pendingRequests.map(\.reminderID) == ["r"])
        #expect(requests.withLock { $0 } == 1)
    }

    @Test("Started by iOS while the database still opens: the run waits for it, then syncs")
    func whileOpening() async throws {
        let fixture = AccountFixture()
        _ = fixture.manager().store(signInResult())
        let databases = OpeningInBackgroundTests.Databases()
        let session = AccountSession.openingInBackground(
            manager: fixture.manager(),
            signInService: LiveSignInService(
                transport: fixture.transport, presenter: fixture.presenter, environment: testEnvironment),
            transport: PausableTransport(fixture.transport), defaultServer: liveHost,
            sync: SyncScheduler(clock: sleeper.clock)
        ) { _, _, database in try await databases.open(database) }
        let log = TargetLog()
        let (coordinator, _) = coordinator(FakeReminderSource(snapshot()))
        await coordinator.waitUntilIdle()
        let published = Mutex(0)
        let run = BackgroundRefreshRun(
            steps: .live(
                session: session, reminders: coordinator, publish: { published.withLock { $0 += 1 } },
                scheduleNext: {}))
        let running = Task { await run.run() }
        #expect(await eventually { databases.attempts.count == 1 })
        #expect(await staysTrue { log.refreshes == 0 && published.withLock { $0 } == 0 })

        try databases.finish(
            0,
            with: .success(OpenedRepository(repository: FixtureRepository(projects: [], tasks: []), sync: log.target)))
        #expect(await running.value)
        #expect(log.refreshes == 1)
        #expect(published.withLock { $0 } == 1)
    }

    @Test("Time up while the database still opens: once it is open, nothing is taken in, sent or published")
    func expiredWhileOpening() async throws {
        let fixture = AccountFixture()
        _ = fixture.manager().store(signInResult())
        let databases = OpeningInBackgroundTests.Databases()
        let session = AccountSession.openingInBackground(
            manager: fixture.manager(),
            signInService: LiveSignInService(
                transport: fixture.transport, presenter: fixture.presenter, environment: testEnvironment),
            transport: PausableTransport(fixture.transport), defaultServer: liveHost,
            sync: SyncScheduler(clock: sleeper.clock)
        ) { _, _, database in try await databases.open(database) }
        let log = TargetLog()
        let (coordinator, _) = coordinator(FakeReminderSource(snapshot()))
        await coordinator.waitUntilIdle()
        let order = Mutex<[String]>([])
        let steps = BackgroundRefreshSteps.live(
            session: session, reminders: coordinator,
            beforeSync: { order.withLock { $0.append("queue") } },
            publish: { order.withLock { $0.append("publish") } },
            scheduleNext: { order.withLock { $0.append("next") } })

        // The run's sync step waits for the database; the system's time ends meanwhile
        // (``BackgroundRefreshRun/expire()`` cancels the step's task).
        let sync = Task { await steps.sync() }
        sync.cancel()
        await steps.cancelSync()
        for _ in 0..<10_000 where databases.attempts.isEmpty { await Task.yield() }
        try #require(databases.attempts.count == 1)
        try databases.finish(
            0,
            with: .success(OpenedRepository(repository: FixtureRepository(projects: [], tasks: []), sync: log.target)))
        await sync.value

        #expect(order.withLock { $0 }.isEmpty, "the extensions' queue stays where it is")
        #expect(log.refreshes == 0)
        #expect(session.repository != nil, "the database itself opened")
    }

    @Test("Signed out: no sync; the reminders step still runs (it removes nothing more)")
    func signedOut() async {
        let fixture = AccountFixture()
        let log = TargetLog()
        let source = FakeReminderSource(snapshot())
        let session = session(fixture, log: log, source: source)
        let (coordinator, _) = coordinator(source)
        coordinator.follow(nil)
        #expect(!session.sync.isAttached)
        let run = BackgroundRefreshRun(steps: .live(session: session, reminders: coordinator) {})
        #expect(await run.run())
        #expect(log.refreshes == 0)
    }

    @Test("Waiting for Sign in again: no request leaves the device")
    func needsSignIn() async {
        let fixture = AccountFixture()
        let manager = fixture.manager()
        let (stored, _) = manager.store(signInResult())
        _ = manager.markNeedsSignIn(stored.id, because: .accessExpired)
        let log = TargetLog()
        let source = FakeReminderSource(snapshot())
        let session = session(fixture, log: log, source: source)
        #expect(session.sync.isAttached)
        #expect(session.account?.status == .accessExpired)
        let (coordinator, center) = coordinator(source)
        let run = BackgroundRefreshRun(steps: .live(session: session, reminders: coordinator) {})
        #expect(await run.run())
        #expect(log.refreshes == 0)
        // The local copy still has the reminders: they stay scheduled.
        #expect(center.pendingRequests.map(\.reminderID) == ["r"])
    }

    @Test("The processing run syncs twice; the extensions' queue goes in first and the widgets follow")
    func processing() async {
        let fixture = AccountFixture()
        _ = fixture.manager().store(signInResult())
        let log = TargetLog()
        let source = FakeReminderSource(snapshot())
        let session = session(fixture, log: log, source: source)
        let (coordinator, _) = coordinator(source)
        await coordinator.waitUntilIdle()
        let order = Mutex<[String]>([])
        let run = BackgroundRefreshRun(
            steps: .live(
                session: session, reminders: coordinator, kind: .processing,
                beforeSync: { order.withLock { $0.append("queue, \(log.refreshes) runs before") } },
                publish: { order.withLock { $0.append("publish, \(log.refreshes) runs before") } },
                scheduleNext: { order.withLock { $0.append("next") } }))
        #expect(await run.run())
        #expect(log.refreshes == 2)
        #expect(order.withLock { $0 } == ["queue, 0 runs before", "publish, 2 runs before", "next"])
    }

    @Test("The refresh syncs once, with the queue first and the widgets after")
    func refreshPublishes() async {
        let fixture = AccountFixture()
        _ = fixture.manager().store(signInResult())
        let log = TargetLog()
        let source = FakeReminderSource(snapshot())
        let session = session(fixture, log: log, source: source)
        let (coordinator, _) = coordinator(source)
        await coordinator.waitUntilIdle()
        let order = Mutex<[String]>([])
        let run = BackgroundRefreshRun(
            steps: .live(
                session: session, reminders: coordinator,
                beforeSync: { order.withLock { $0.append("queue") } },
                publish: { order.withLock { $0.append("publish") } }, scheduleNext: {}))
        #expect(await run.run())
        #expect(log.refreshes == 1)
        #expect(order.withLock { $0 } == ["queue", "publish"])
    }

    @Test("Waiting for Sign in again: the processing run sends nothing and takes in no queue")
    func processingNeedsSignIn() async {
        let fixture = AccountFixture()
        let manager = fixture.manager()
        let (stored, _) = manager.store(signInResult())
        _ = manager.markNeedsSignIn(stored.id, because: .accessExpired)
        let log = TargetLog()
        let source = FakeReminderSource(snapshot())
        let session = session(fixture, log: log, source: source)
        let (coordinator, _) = coordinator(source)
        let order = Mutex<[String]>([])
        let requests = Mutex(0)
        let run = BackgroundRefreshRun(
            steps: .live(
                session: session, reminders: coordinator, kind: .processing,
                beforeSync: { order.withLock { $0.append("queue") } },
                publish: { order.withLock { $0.append("publish") } },
                scheduleNext: { requests.withLock { $0 += 1 } }))
        #expect(await run.run())
        #expect(log.refreshes == 0)
        // The local copy is still the account's: the widgets may show it.
        #expect(order.withLock { $0 } == ["publish"])
        #expect(requests.withLock { $0 } == 1, "The next run is still asked for")
    }

    @Test("Signed out: nothing is taken in, sent or published; the next run is still asked for")
    func signedOutPublishesNothing() async {
        let fixture = AccountFixture()
        let log = TargetLog()
        let source = FakeReminderSource(snapshot())
        let session = session(fixture, log: log, source: source)
        let (coordinator, _) = coordinator(source)
        coordinator.follow(nil)
        let order = Mutex<[String]>([])
        let run = BackgroundRefreshRun(
            steps: .live(
                session: session, reminders: coordinator, kind: .processing,
                beforeSync: { order.withLock { $0.append("queue") } },
                publish: { order.withLock { $0.append("publish") } },
                scheduleNext: { order.withLock { $0.append("next") } }))
        #expect(await run.run())
        #expect(log.refreshes == 0)
        #expect(order.withLock { $0 } == ["next"])
    }

    @Test("A background run cannot start a sync on the account opened during intake", arguments: [false, true])
    func switchDuringIntake(flushing: Bool) async {
        let fixture = AccountFixture()
        let (original, _) = fixture.manager().store(signInResult())
        let log = TargetLog()
        let source = FakeReminderSource(snapshot())
        let session = session(fixture, log: log, source: source)
        let changeAccount: @MainActor @Sendable () async -> Void = {
            session.gate.onSignedIn?(signInResult(token: AccountSwitchTests.newToken, userID: "user-2"))
            #expect(await eventually { session.account != nil && session.account?.id != original.id })
        }
        if flushing {
            let time = BackgroundSyncTests.BackgroundTime()
            let flush = BackgroundFlush(
                system: time.system, session: session, before: changeAccount, hasPendingChanges: { true })
            #expect(flush.start())
            await flush.waitUntilDone()
            #expect(time.ended == [1])
        } else {
            let (coordinator, _) = coordinator(source)
            let steps = BackgroundRefreshSteps.live(
                session: session, reminders: coordinator, beforeSync: changeAccount, scheduleNext: {})
            await steps.sync()
        }
        #expect(log.refreshes == 0)
    }

    @Test("The flush on the way to the background: only for an open account that needs no sign-in")
    func flushGate() async throws {
        let time = BackgroundSyncTests.BackgroundTime()
        let queue = Mutex(0)

        let signedOut = AccountFixture()
        let signedOutLog = TargetLog()
        let none = BackgroundFlush(
            system: time.system, session: session(signedOut, log: signedOutLog, source: FakeReminderSource(snapshot())))
        #expect(!none.start())

        let expiredFixture = AccountFixture()
        let manager = expiredFixture.manager()
        let (stored, _) = manager.store(signInResult())
        _ = manager.markNeedsSignIn(stored.id, because: .accessExpired)
        let expiredLog = TargetLog()
        let paused = BackgroundFlush(
            system: time.system, session: session(expiredFixture, log: expiredLog, source: FakeReminderSource(snapshot())))
        #expect(!paused.start())
        #expect(time.begun.isEmpty)
        #expect(expiredLog.refreshes == 0)

        let fixture = AccountFixture()
        _ = fixture.manager().store(signInResult())
        let log = TargetLog()
        let open = session(fixture, log: log, source: FakeReminderSource(snapshot()))
        // The outbox is empty (this repository has none): the queue is looked at, nothing is sent.
        let idle = BackgroundFlush(system: time.system, session: open, before: { queue.withLock { $0 += 1 } })
        #expect(idle.start())
        await idle.waitUntilDone()
        try await waitUntil { !idle.isRunning }
        #expect(log.refreshes == 0)
        #expect(queue.withLock { $0 } == 1)
        #expect(time.begun == [1])
        #expect(time.ended == [1])

        // The queue's commands went into the outbox: one sync run sends them.
        let flush = BackgroundFlush(
            system: time.system, session: open, before: { queue.withLock { $0 += 1 } },
            hasPendingChanges: { queue.withLock { $0 } == 2 })
        #expect(flush.start())
        await flush.waitUntilDone()
        try await waitUntil { !flush.isRunning }
        #expect(log.refreshes == 1)
        #expect(time.begun == [1, 2])
        #expect(time.ended == [1, 2])
    }
}
