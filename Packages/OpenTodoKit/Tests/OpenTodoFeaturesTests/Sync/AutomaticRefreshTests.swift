import Foundation
import OpenTodoCredentials
import OpenTodoModel
import OpenTodoRepository
import Testing
@testable import OpenTodoFeatures

/// Runs the app starts itself are not the user's request (docs/architecture.md, "Error
/// taxonomy"): the background flush, the background refresh and a notification's action
/// ask the session's ``SyncScheduler`` for an automatic run, which the sync engine holds
/// back while the server's `Retry-After` lasts (``SyncEngine/sync(manual:)``). Pull to
/// refresh and ⌘R stay the user's own (`SyncSchedulerTests`).
@MainActor
@Suite("Runs the app starts itself wait for the server's Retry-After")
struct AutomaticRefreshTests {
    let sleeper = ManualSleeper()

    /// A signed-in account whose repository is `repository` and whose sync goes to `log`.
    private func session(
        _ log: TargetLog, repository: FixtureRepository = FixtureRepository(projects: [], tasks: [])
    ) async throws -> AccountSession {
        let fixture = AccountFixture()
        _ = fixture.manager().store(signInResult())
        let session = AccountSession(
            manager: fixture.manager(),
            signInService: LiveSignInService(
                transport: fixture.transport, presenter: fixture.presenter, environment: testEnvironment),
            transport: PausableTransport(fixture.transport), defaultServer: liveHost,
            sync: SyncScheduler(clock: sleeper.clock)
        ) { _, _, _ in
            OpenedRepository(repository: repository, sync: log.target)
        }
        try await waitUntil { session.repository != nil && session.sync.isAttached }
        return session
    }

    private func reminders() async -> ReminderCoordinator {
        let center = FakeNotificationCenter()
        let settings = ReminderSettingsModel(
            store: InMemoryReminderPreferencesStore(ReminderPreferences(isEnabled: true)), center: center)
        let coordinator = ReminderCoordinator(
            scheduler: ReminderScheduler(center: center, now: { reminderNow }), settings: settings)
        coordinator.follow(FakeReminderSource())
        await coordinator.waitUntilIdle()
        return coordinator
    }

    @Test("The flush on the way to the background asks for an automatic run")
    func backgroundFlush() async throws {
        let log = TargetLog()
        let session = try await session(log)
        let flush = BackgroundFlush(
            system: BackgroundFlush.System(begin: { _ in 1 }, end: { _ in }), session: session,
            hasPendingChanges: { true })

        #expect(flush.start())
        await flush.waitUntilDone()

        #expect(log.refreshKinds == [.automatic])
    }

    @Test(
        "The background refresh asks for automatic runs, also the second one of the processing task",
        arguments: [BackgroundSyncKind.refresh, .processing])
    func backgroundRefresh(kind: BackgroundSyncKind) async throws {
        let log = TargetLog()
        let session = try await session(log)
        let run = BackgroundRefreshRun(steps: .live(session: session, reminders: await reminders(), kind: kind) {})

        #expect(await run.run())

        #expect(log.refreshKinds == Array(repeating: .automatic, count: kind == .processing ? 2 : 1))
    }

    @Test("Complete on a reminder notification asks for an automatic run")
    func notificationAction() async throws {
        let log = TargetLog()
        let repository = FixtureRepository(tasks: [reminderTask("t")], now: { reminderNow })
        let session = try await session(log, repository: repository)
        let account = try #require(session.account?.id)
        let handler = ReminderResponseHandler(center: FakeNotificationCenter(), now: { reminderNow })
        handler.follow(session: session)
        let request = ReminderNotificationRequest(
            reminderID: "r", taskID: "t", fireAt: reminderNow.adding(minutes: -1), title: nil, accountID: account,
            category: .reminder)

        let outcome = await handler.handle(
            ReminderNotificationResponse(identifier: request.identifier, action: .complete, request: request))

        #expect(outcome == .completed("t"))
        #expect(log.refreshKinds == [.automatic])
    }
}
