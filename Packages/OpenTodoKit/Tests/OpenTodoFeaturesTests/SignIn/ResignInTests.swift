import Foundation
import OpenTodoAPI
import OpenTodoCredentials
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoRepository
import Synchronization
import Testing
@testable import OpenTodoFeatures

/// "Sign in again" that ended where it started (owner report, Mac, build 20261211.1345):
/// the Access login completed, and the app showed "Sign in again" once more or waited
/// without end.
@Suite("Sign in again: the Access re-login's check")
struct ResignInCheckTests {
    /// `/api/v1/me` as Access answers it: the gate for `ended`, OpenTodo for anything else.
    static func meRejecting(_ ended: String) -> ScriptedTransport.Handler {
        { request in
            try (request.headers["cf-access-token"] == ended ? Answer.accessGate : Answer.me())(request)
        }
    }

    @Test("An account the Keychain could not keep signs in to Access again with the token it uses")
    func tokenOnlyInMemory() async throws {
        let renewed = accessJWT(exp: 1_765_200_000)
        let fixture = AccountFixture(presenter: ScriptedPresenter(.token(Secret(renewed))))
        fixture.transport.on("/api/v1/me", Answer.me())
        // The Keychain refuses: the sign-in works for this launch from memory.
        fixture.credentials.setFailure(.keychain(status: -34018))
        let manager = fixture.manager()
        let (stored, problem) = manager.store(signInResult())
        #expect(problem != nil)
        manager.markNeedsSignIn(stored.id, because: .accessExpired)

        #expect(try await manager.reauthenticateAccess(stored.id))
        // The token was never missing: it is the one every request of this launch carried.
        #expect(manager.currentAccount?.status == .active)
        let check = try #require(fixture.transport.requests(to: "/api/v1/me").first)
        #expect(check.headers["Authorization"] == "Bearer \(liveToken)")
        #expect(check.headers["cf-access-token"] == renewed)
        let headers = try await manager.authProvider(for: stored.id).authorization().headers
        #expect(headers["Authorization"] == "Bearer \(liveToken)")
        #expect(headers["cf-access-token"] == renewed)
    }

    @Test("A Keychain that cannot be read during the re-login does not make the token rejected")
    func keychainUnreadable() async throws {
        let renewed = accessJWT(exp: 1_765_200_000)
        let fixture = AccountFixture(presenter: ScriptedPresenter(.token(Secret(renewed))))
        fixture.transport.on("/api/v1/me", Answer.me())
        let manager = fixture.manager()
        let id = manager.store(signInResult()).account.id
        manager.markNeedsSignIn(id, because: .accessExpired)
        _ = manager.authProvider(for: id)
        fixture.credentials.setFailure(.keychain(status: -25308))

        #expect(try await manager.reauthenticateAccess(id))
        #expect(manager.currentAccount?.status == .active)
        let headers = try await manager.authProvider(for: id).authorization().headers
        #expect(headers["cf-access-token"] == renewed)
        // Nothing was lost: the stored token is still there once the Keychain answers.
        fixture.credentials.setFailure(nil)
        #expect(try fixture.credentials.credential(.openTodoToken, for: id)?.value == liveToken)
    }

    @Test("A token that is in neither place is still missing: the token flow follows")
    func tokenMissing() async throws {
        let fixture = AccountFixture()
        let id = fixture.manager().store(signInResult()).account.id
        try fixture.credentials.removeCredential(.openTodoToken, for: id)
        let manager = fixture.manager()
        await #expect(throws: AppError.unauthorized) { try await manager.reauthenticateAccess(id) }
        #expect(manager.currentAccount?.status == .tokenRejected)
    }

    @Test("A login that hands back the ended session's token runs once more in a fresh session")
    func endedTokenHandedBack() async throws {
        let ended = accessJWT(exp: 1_765_086_400)
        let renewed = accessJWT(exp: 1_765_200_000)
        // The web view's store of this launch still holds the old cookie: the first login
        // ends with it at once; the fresh session's login is the real one.
        let fixture = AccountFixture(presenter: ScriptedPresenter(.token(Secret(ended)), .token(Secret(renewed))))
        fixture.transport.on("/api/v1/me", Self.meRejecting(ended))
        let manager = fixture.manager()
        let id = manager.store(signInResult(access: ended)).account.id
        manager.markNeedsSignIn(id, because: .accessExpired)

        #expect(try await manager.reauthenticateAccess(id))
        #expect(
            fixture.presenter.calls == [
                .logIn(liveServer, freshSession: false), .logIn(liveServer, freshSession: true),
            ])
        #expect(manager.currentAccount?.status == .active)
        #expect(try fixture.credentials.credential(.accessToken, for: id)?.value == renewed)
        let headers = try await manager.authProvider(for: id).authorization().headers
        #expect(headers["cf-access-token"] == renewed)
        // Neither credential went anywhere but the configured host.
        #expect(Set(fixture.transport.requests.compactMap { $0.url.host() }) == [liveHost])
    }

    @Test("The fresh session's login may be closed or fail; nothing changes then")
    func freshRetryClosed() async throws {
        let ended = accessJWT(exp: 1_765_086_400)
        let fixture = AccountFixture(presenter: ScriptedPresenter(.token(Secret(ended)), .cancelled))
        fixture.transport.on("/api/v1/me", Self.meRejecting(ended))
        let manager = fixture.manager()
        let id = manager.store(signInResult(access: ended)).account.id
        manager.markNeedsSignIn(id, because: .accessExpired)
        #expect(try await manager.reauthenticateAccess(id) == false)
        #expect(manager.currentAccount?.status == .accessExpired)
        #expect(try fixture.credentials.credential(.accessToken, for: id)?.value == ended)
    }

    @Test("A new token that Access turns down is reported; no second login is forced")
    func newTokenRejected() async throws {
        let ended = accessJWT(exp: 1_765_086_400)
        let other = accessJWT(exp: 1_765_200_000)
        let fixture = AccountFixture(presenter: ScriptedPresenter(.token(Secret(other))))
        fixture.transport.on("/api/v1/me", Answer.accessGate)
        let manager = fixture.manager()
        let id = manager.store(signInResult(access: ended)).account.id
        manager.markNeedsSignIn(id, because: .accessExpired)
        await #expect(throws: AppError.accessGate) { try await manager.reauthenticateAccess(id) }
        #expect(fixture.presenter.calls == [.logIn(liveServer, freshSession: false)])
        #expect(manager.currentAccount?.status == .accessExpired)
    }

    @Test("\"Sign in with another account\" that gets the ended token back does not loop")
    func freshSessionDoesNotLoop() async throws {
        let ended = accessJWT(exp: 1_765_086_400)
        let fixture = AccountFixture(presenter: ScriptedPresenter(.token(Secret(ended))))
        fixture.transport.on("/api/v1/me", Self.meRejecting(ended))
        let manager = fixture.manager()
        let id = manager.store(signInResult(access: ended)).account.id
        manager.markNeedsSignIn(id, because: .accessExpired)
        await #expect(throws: AppError.accessGate) {
            try await manager.reauthenticateAccess(id, freshSession: true)
        }
        #expect(fixture.presenter.calls == [.logIn(liveServer, freshSession: true)])
    }
}

@MainActor
@Suite("Sign in again: the session ends signed in")
struct ResignInSessionTests {
    private func waitUntil(
        _ condition: @MainActor () async -> Bool, sourceLocation: SourceLocation = #_sourceLocation
    ) async throws {
        for _ in 0..<400 {
            if await condition() { return }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        Issue.record("condition not met in time", sourceLocation: sourceLocation)
    }

    /// Lets sync report that the Access session ended, and waits for "Sign in again".
    private func endAccessSession(_ session: AccountSession, _ repository: FixtureRepository) async throws {
        await repository.setFailure(.failingSync(.accessExpired))
        try await repository.create(TaskDraft(title: "Kept while signed out of Access"))
        try await waitUntil { session.gate.signInAgainReason == .accessExpired }
        await repository.setFailure(nil)
    }

    @Test("Signed in on a Keychain that keeps nothing: \"Sign in again\" renews Access and stays signed in")
    func keychainKeepsNothing() async throws {
        let fixture = AccountFixture()
        fixture.transport.on("/api/v1/health", Answer.accessGate, Answer.health())
        fixture.transport.on("/api/v1/me", Answer.me())
        fixture.credentials.setFailure(.keychain(status: -34018))
        let opened = AccountSessionTests.Opened()
        let (session, transport) = AccountSessionTests.session(fixture, opened: opened)
        let flow = try #require(session.gate.signIn)
        await flow.submitServer()
        await flow.signInWithCloudflare()
        flow.apiToken = liveToken
        await flow.submitAPIToken()
        flow.finish()
        let repository = try #require(opened.repositories.first)
        #expect(session.storageProblem != nil)

        try await endAccessSession(session, repository)
        #expect(transport.pauseReason == .accessExpired)
        await session.gate.signInAgain()

        // Not "the token was rejected", and no second sign-in flow over the content.
        #expect(session.gate.signInAgainReason == nil)
        #expect(session.gate.signInAgainError == nil)
        #expect(!session.gate.isRenewingSignIn)
        #expect(!session.gate.isSigningInAgain)
        #expect(session.account?.status == .active)
        #expect(transport.pauseReason == nil)
        try await waitUntil { await repository.statusSnapshot().failedChangeCount == 0 }
    }

    @Test("The login store still holds the ended session: \"Sign in again\" ends signed in, not at the banner")
    func endedSessionInTheLoginStore() async throws {
        let ended = accessJWT(exp: 1_765_086_400)
        let renewed = accessJWT(exp: 1_765_200_000)
        let fixture = AccountFixture(presenter: ScriptedPresenter(.token(Secret(ended)), .token(Secret(renewed))))
        fixture.transport.on("/api/v1/me", ResignInCheckTests.meRejecting(ended))
        let id = fixture.manager().store(signInResult(access: ended)).account.id
        let opened = AccountSessionTests.Opened()
        let (session, transport) = AccountSessionTests.session(fixture, opened: opened)
        let repository = try #require(opened.repositories.first)

        try await endAccessSession(session, repository)
        await session.gate.signInAgain()

        #expect(session.gate.signInAgainReason == nil)
        #expect(session.gate.signInAgainError == nil)
        #expect(transport.pauseReason == nil)
        #expect(try fixture.registry.load()[id]?.status == .active)
        #expect(try fixture.credentials.credential(.accessToken, for: id)?.value == renewed)
        try await waitUntil { await repository.statusSnapshot().failedChangeCount == 0 }
    }

    @Test("A login that never reports ends as timed out, with Retry; the retry signs in")
    func loginNeverReports() async throws {
        let renewed = accessJWT(exp: 1_765_200_000)
        let stuck = StuckPresenter(then: .token(Secret(renewed)))
        // The limit passes at once; a login that reports is never cut short by it.
        let presenter = TimeLimitedAccessLogin(
            stuck, limit: 600, sleep: { _ in await stuck.waitUntilWaiting() }, cancel: { stuck.end() })
        let fixture = AccountFixture()
        fixture.transport.on("/api/v1/me", Answer.me())
        let manager = AccountManager(
            registry: fixture.registry, credentials: fixture.credentials, presenter: presenter,
            transport: fixture.transport, environment: testEnvironment, dataDirectory: fixture.directory)
        let id = manager.store(signInResult()).account.id
        let network = PausableTransport(fixture.transport)
        let session = AccountSession(
            manager: manager,
            signInService: LiveSignInService(
                transport: fixture.transport, presenter: presenter, environment: testEnvironment),
            transport: network, defaultServer: liveHost
        ) { _, _, _ in OpenedRepository(repository: FixtureRepository(projects: [], tasks: [])) }
        session.gate.markNeedsSignIn(.accessExpired)

        await session.gate.signInAgain()
        // The wait ended: no spinner, an error with Retry, and the reason still shown.
        #expect(!session.gate.isSigningInAgain)
        #expect(session.gate.signInAgainError == .timeout())
        #expect(SignInModel.recoveries(for: .timeout()) == [.retry])
        #expect(session.gate.signInAgainReason == .accessExpired)
        #expect(stuck.endCount == 1)

        await session.gate.recoverSignInAgain(.retry)
        #expect(session.gate.signInAgainError == nil)
        #expect(session.gate.signInAgainReason == nil)
        #expect(try fixture.credentials.credential(.accessToken, for: id)?.value == renewed)
    }
}

@Suite("Time-limited Access login")
struct TimeLimitedAccessLoginTests {
    @Test("A login that reports in time passes through, and the limit's wait is stopped")
    func inTime() async {
        let wrapped = ScriptedPresenter(.token(Secret(liveAccessToken)), .cancelled, .failed(.offline))
        let ended = Mutex(0)
        let login = TimeLimitedAccessLogin(
            wrapped, sleep: { _ in try await Task.sleep(nanoseconds: 60_000_000_000) },
            cancel: { ended.withLock { $0 += 1 } })
        #expect(await login.logIn(at: liveServer, freshSession: false) == .token(Secret(liveAccessToken)))
        #expect(await login.logIn(at: liveServer, freshSession: true) == .cancelled)
        #expect(await login.logIn(at: liveServer, freshSession: false) == .failed(.offline))
        await login.discardSession(for: liveServer)
        #expect(ended.withLock { $0 } == 0)
        #expect(
            wrapped.calls == [
                .logIn(liveServer, freshSession: false), .logIn(liveServer, freshSession: true),
                .logIn(liveServer, freshSession: false), .discard(liveServer),
            ])
    }

    @Test("A login that never reports is ended after the limit and fails as timed out")
    func neverReports() async {
        let stuck = StuckPresenter()
        let waited = Mutex<[TimeInterval]>([])
        let login = TimeLimitedAccessLogin(
            stuck, limit: 600,
            sleep: { seconds in
                waited.withLock { $0.append(seconds) }
                await stuck.waitUntilWaiting()
            }, cancel: { stuck.end() })
        #expect(await login.logIn(at: liveServer, freshSession: false) == .failed(.timeout()))
        #expect(waited.withLock { $0 } == [600])
        #expect(stuck.endCount == 1)
    }

    @Test("A token that arrives while the login is being ended still counts")
    func tokenInTheLastMoment() async {
        let stuck = StuckPresenter(endsWith: .token(Secret(liveAccessToken)))
        let login = TimeLimitedAccessLogin(
            stuck, sleep: { _ in await stuck.waitUntilWaiting() }, cancel: { stuck.end() })
        #expect(await login.logIn(at: liveServer, freshSession: false) == .token(Secret(liveAccessToken)))
    }
}

/// A login that reports nothing until it is ended: the web view's sheet that could not be
/// shown. Its first login waits for ``end()``; later ones answer `then` at once.
final class StuckPresenter: AccessLoginPresenter {
    private struct State {
        var waiting: CheckedContinuation<AccessLoginWebResult, Never>?
        var watchers: [CheckedContinuation<Void, Never>] = []
        var logins = 0
        var ends = 0
    }

    private let state = Mutex(State())
    private let endsWith: AccessLoginWebResult
    private let then: AccessLoginWebResult

    /// - Parameters:
    ///   - endsWith: what the stuck login returns once ended (the app's sheet: cancelled).
    ///   - then: what every later login returns.
    init(endsWith: AccessLoginWebResult = .cancelled, then: AccessLoginWebResult = .cancelled) {
        self.endsWith = endsWith
        self.then = then
    }

    /// How often the login was ended from outside.
    var endCount: Int { state.withLock { $0.ends } }

    func logIn(at server: ServerAddress, freshSession: Bool) async -> AccessLoginWebResult {
        let isFirst = state.withLock { state -> Bool in
            state.logins += 1
            return state.logins == 1
        }
        guard isFirst else { return then }
        return await withCheckedContinuation { continuation in
            let watchers = state.withLock { state -> [CheckedContinuation<Void, Never>] in
                state.waiting = continuation
                defer { state.watchers = [] }
                return state.watchers
            }
            for watcher in watchers { watcher.resume() }
        }
    }

    func discardSession(for server: ServerAddress) async {}

    /// Returns once the first login is waiting (or was already ended).
    func waitUntilWaiting() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let isWaiting = state.withLock { state -> Bool in
                if state.waiting != nil || state.ends > 0 { return true }
                state.watchers.append(continuation)
                return false
            }
            if isWaiting { continuation.resume() }
        }
    }

    /// Ends the stuck login, as closing the app's login sheet does.
    func end() {
        let waiting = state.withLock { state -> CheckedContinuation<AccessLoginWebResult, Never>? in
            state.ends += 1
            defer { state.waiting = nil }
            return state.waiting
        }
        waiting?.resume(returning: endsWith)
    }
}
