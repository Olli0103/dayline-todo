import Foundation
import OpenTodoCredentials
import OpenTodoModel
import OpenTodoRepository
import OpenTodoSync
import Testing
@testable import OpenTodoFeatures

/// The account's repository and its sync triggers follow sign-in and sign-out (WP-24), and
/// what uses the repository hears about every change (issue #123: Quick Add and App
/// Intents re-register instead of keeping the first repository).
@MainActor
@Suite("Account sync and repository changes (WP-24)")
struct AccountSyncTests {
    final class Opened {
        var repositories: [FixtureRepository] = []
        var logs: [TargetLog] = []
    }

    let sleeper = ManualSleeper()

    func session(_ fixture: AccountFixture, opened: Opened) -> AccountSession {
        AccountSession(
            manager: fixture.manager(),
            signInService: LiveSignInService(
                transport: fixture.transport, presenter: fixture.presenter, environment: testEnvironment),
            transport: PausableTransport(fixture.transport), defaultServer: liveHost,
            sync: SyncScheduler(clock: sleeper.clock)
        ) { _, _, _ in
            let repository = FixtureRepository(projects: [], tasks: [])
            let log = TargetLog()
            opened.repositories.append(repository)
            opened.logs.append(log)
            return OpenedRepository(repository: repository, sync: log.target)
        }
    }

    @Test("A stored account opens with .launch; foreground and poll go to its repository")
    func storedAccount() async throws {
        let fixture = AccountFixture()
        _ = fixture.manager().store(signInResult())
        let opened = Opened()
        let session = session(fixture, opened: opened)
        let log = try #require(opened.logs.first)
        #expect(session.sync.isAttached)
        session.sync.setSceneActive(true)
        try await waitUntil { sleeper.pending == [.seconds(30)] }
        sleeper.fire()
        try await waitUntil { log.triggers == [.launch, .foreground, .periodic] }
    }

    @Test("Sign-in reports the new repository and starts its sync; sign-out reports none and stops it")
    func signInAndOut() async throws {
        let fixture = AccountFixture()
        fixture.transport.on("/api/v1/health", Answer.accessGate, Answer.health())
        fixture.transport.on("/api/v1/me", Answer.me())
        let opened = Opened()
        let session = session(fixture, opened: opened)
        var reported: [ObjectIdentifier?] = []
        session.onRepositoryChange = { repository in
            reported.append(repository.map { ObjectIdentifier($0 as AnyObject) })
        }
        #expect(!session.sync.isAttached)
        session.sync.setSceneActive(true)
        #expect(sleeper.pending.isEmpty)

        let flow = try #require(session.gate.signIn)
        await flow.submitServer()
        await flow.signInWithCloudflare()
        flow.apiToken = liveToken
        await flow.submitAPIToken()
        flow.finish()
        let repository = try #require(opened.repositories.first)
        let log = try #require(opened.logs.first)
        #expect(reported == [ObjectIdentifier(repository)])
        #expect(session.sync.isAttached)
        try await waitUntil { log.triggers == [.launch] }
        try await waitUntil { sleeper.pending == [.seconds(30)] }

        session.gate.requestSignOut(unsentChangeCount: 0)
        session.gate.confirmSignOut()
        #expect(reported == [ObjectIdentifier(repository), nil])
        #expect(!session.sync.isAttached)
        try await waitUntil { log.cancels == 1 }
        try await waitUntil { sleeper.pending.isEmpty }
        session.sync.setSceneActive(false)
        session.sync.setSceneActive(true)
        await session.sync.waitUntilTriggersSent()
        #expect(log.triggers == [.launch])
    }

    @Test("Waiting for Sign in again: no .launch and no poll until the account is signed in again (issue #139)")
    func pausedUntilSignedInAgain() async throws {
        let fixture = AccountFixture()
        fixture.transport.on("/api/v1/me", Answer.me())
        let manager = fixture.manager()
        let (stored, _) = manager.store(signInResult())
        _ = manager.markNeedsSignIn(stored.id, because: .accessExpired)
        let opened = Opened()
        let session = session(fixture, opened: opened)
        let log = try #require(opened.logs.first)
        #expect(session.sync.isAttached)
        #expect(session.sync.isPaused)
        session.sync.setSceneActive(true)
        await session.sync.refresh()
        await Task.yield()
        #expect(sleeper.pending.isEmpty, "The 30 s poll does not run")
        await session.sync.waitUntilTriggersSent()
        #expect(log.triggers.isEmpty)
        #expect(log.refreshes == 0)

        // Signed in again (a new token for the same account): the poll starts again.
        session.gate.onSignedIn?(signInResult(token: "ot_another-test-token-not-real"))
        #expect(!session.sync.isPaused)
        try await waitUntil { sleeper.pending == [.seconds(30)] }
        sleeper.fire()
        try await waitUntil { log.triggers == [.periodic] }
    }

    @Test("A sync error that needs a sign-in stops the poll (issue #139)")
    func pausedWhenSignInIsNeeded() async throws {
        let fixture = AccountFixture()
        _ = fixture.manager().store(signInResult())
        let opened = Opened()
        let session = session(fixture, opened: opened)
        let repository = try #require(opened.repositories.first)
        let log = try #require(opened.logs.first)
        session.sync.setSceneActive(true)
        try await waitUntil { sleeper.pending == [.seconds(30)] }

        // The next run finds the Access credential expired.
        await repository.setFailure(.failingSync(.accessExpired))
        let task = TaskItem(id: "t1", title: "Written while the credential expired", createdAt: testNow)
        _ = try await repository.perform(.create(id: .generate(), task: task))
        try await waitUntil { session.sync.isPaused }
        #expect(session.account?.status == .accessExpired)
        try await waitUntil { sleeper.pending.isEmpty }
        sleeper.fire()
        session.sync.setSceneActive(false)
        session.sync.setSceneActive(true)
        session.sync.networkPathChanged(isSatisfied: false)
        session.sync.networkPathChanged(isSatisfied: true)
        await session.sync.waitUntilTriggersSent()
        #expect(log.triggers == [.launch, .foreground], "Nothing after Sign in again became pending")
    }

    @Test("A new token for the same account keeps its repository: nothing is reported")
    func sameAccountAgain() async throws {
        let fixture = AccountFixture()
        fixture.transport.on("/api/v1/me", Answer.me())
        _ = fixture.manager().store(signInResult())
        let opened = Opened()
        let session = session(fixture, opened: opened)
        var reports = 0
        session.onRepositoryChange = { _ in reports += 1 }
        session.gate.onSignedIn?(signInResult(token: "ot_another-test-token-not-real"))
        #expect(reports == 0)
        #expect(opened.repositories.count == 1)
        #expect(session.sync.isAttached)
    }
}
