import Foundation
import OpenTodoAPI
import OpenTodoCredentials
import OpenTodoModel
import Testing
@testable import OpenTodoFeatures

/// An invented, unsigned Access JWT expiring at `exp`.
func accessJWT(exp: TimeInterval) -> String {
    let payload = Data(#"{"exp":\#(Int(exp))}"#.utf8).base64EncodedString()
        .replacingOccurrences(of: "=", with: "").replacingOccurrences(of: "+", with: "-")
        .replacingOccurrences(of: "/", with: "_")
    return "eyJhbGciOiJub25lIn0.\(payload).not-a-signature"
}

/// `testEnvironment`'s clock.
let testNow = Date(timeIntervalSince1970: 1_765_000_000)

func signInResult(
    token: String = liveToken, access: String? = accessJWT(exp: 1_765_086_400), userID: String? = "user-1",
    server: ServerAddress = liveServer
) -> SignInResult {
    SignInResult(
        account: SignedInAccount(
            server: server, connectionMode: access == nil ? .tunnelOnly : .accessLogin, accountName: "Alex Example",
            serverVersion: "1.15.0", userID: userID),
        credentials: SignInCredentials(apiToken: Secret(token), access: access.map { .loginToken(Secret($0)) }))
}

struct AccountFixture {
    let registry = InMemoryAccountRegistry()
    let credentials = InMemoryCredentialStore()
    let transport = ScriptedTransport()
    let presenter: ScriptedPresenter
    let directory: URL

    init(presenter: ScriptedPresenter = ScriptedPresenter()) {
        self.presenter = presenter
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(
            "AccountManagerTests-\(UUID().uuidString)", isDirectory: true)
    }

    func manager() -> AccountManager {
        AccountManager(
            registry: registry, credentials: credentials, presenter: presenter, transport: transport,
            environment: testEnvironment, dataDirectory: directory)
    }
}

@Suite("AccountManager")
struct AccountManagerTests {
    @Test("A sign-in stores both credentials as accepted, the JWT expiry, and the account")
    func store() throws {
        let fixture = AccountFixture()
        let manager = fixture.manager()
        let (stored, problem) = manager.store(signInResult())
        #expect(problem == nil)
        #expect(stored.status == .active)
        #expect(manager.currentAccount == stored)
        let token = try #require(try fixture.credentials.credential(.openTodoToken, for: stored.id))
        #expect(token.value == liveToken)
        #expect(token.acceptedAt == testNow)
        let access = try #require(try fixture.credentials.credential(.accessToken, for: stored.id))
        #expect(access.expiresAt == Date(timeIntervalSince1970: 1_765_086_400))
        #expect(access.wasAccepted)
        // The list holds no secret.
        let list = try fixture.registry.load()
        #expect(list.currentID == stored.id)
        #expect(!"\(list)".contains(liveToken))
        #expect(manager.databaseURL(for: stored.id)?.path.hasSuffix("\(stored.id.rawValue)/store.sqlite") == true)
    }

    @Test("Mode A stores no Access credential and removes an old one")
    func storeModeA() throws {
        let fixture = AccountFixture()
        let manager = fixture.manager()
        let first = manager.store(signInResult()).account
        let second = manager.store(signInResult(access: nil)).account
        #expect(second.id == first.id)
        #expect(try fixture.credentials.credential(.accessToken, for: first.id) == nil)
    }

    @Test("Signing in again to the same account keeps its ID; another account gets a new one and replaces it")
    func identity() throws {
        let fixture = AccountFixture()
        let manager = fixture.manager()
        let first = manager.store(signInResult()).account
        #expect(manager.store(signInResult(token: "ot_new-not-real")).account.id == first.id)
        let other = manager.store(signInResult(userID: "user-2")).account
        #expect(other.id != first.id)
        #expect(manager.currentAccount?.id == other.id)
        // One account per device (issue #154): the first one is gone, credentials included.
        #expect(manager.accounts.map(\.id) == [other.id])
        #expect(try fixture.credentials.accountsWithCredentials() == [other.id])
        // Without a user ID nothing confirms the same account (security review S18): a new
        // ID, so the stored account's local data and unsent changes are never taken over.
        let unknown = manager.store(signInResult(userID: nil)).account
        #expect(unknown.id != other.id)
        #expect(manager.accounts.map(\.id) == [unknown.id])
        #expect(try fixture.credentials.accountsWithCredentials() == [unknown.id])
    }

    @Test("A refusing Keychain still gives a working account for this launch")
    func keychainRefuses() async throws {
        let fixture = AccountFixture()
        fixture.credentials.setFailure(.keychain(status: -34018))
        let manager = fixture.manager()
        let (stored, problem) = manager.store(signInResult())
        #expect(problem == .credentials(.keychain(status: -34018)))
        let headers = try await manager.authProvider(for: stored.id).authorization().headers
        #expect(headers["Authorization"] == "Bearer \(liveToken)")
    }

    @Test("Launch: an expired Access JWT, a missing Access credential or a missing token mark the account")
    func launchChecks() throws {
        let expired = AccountFixture()
        let id = expired.manager().store(signInResult(access: accessJWT(exp: 1_764_000_000))).account.id
        #expect(expired.manager().currentAccount?.status == .accessExpired)
        #expect(try expired.registry.load()[id]?.status == .accessExpired)

        let noAccess = AccountFixture()
        let second = noAccess.manager().store(signInResult()).account.id
        try noAccess.credentials.removeCredential(.accessToken, for: second)
        #expect(noAccess.manager().currentAccount?.status == .accessExpired)

        let noToken = AccountFixture()
        let third = noToken.manager().store(signInResult()).account.id
        try noToken.credentials.removeCredential(.openTodoToken, for: third)
        #expect(noToken.manager().currentAccount?.status == .tokenRejected)
    }

    @Test("Launch with a locked Keychain changes nothing and deletes nothing")
    func launchLocked() throws {
        let fixture = AccountFixture()
        let id = fixture.manager().store(signInResult(access: accessJWT(exp: 1_764_000_000))).account.id
        fixture.credentials.setFailure(.keychain(status: -25308))
        #expect(fixture.manager().currentAccount?.status == .active)
        fixture.credentials.setFailure(nil)
        #expect(try fixture.credentials.credential(.openTodoToken, for: id) != nil)
    }

    @Test("Credentials of accounts that are not in the list are deleted at launch")
    func orphans() throws {
        let fixture = AccountFixture()
        let orphan = AccountID(rawValue: "left-behind")
        try fixture.credentials.setCredential(StoredCredential(value: "ot_old"), .openTodoToken, for: orphan)
        let kept = fixture.manager().store(signInResult()).account.id
        _ = fixture.manager()
        #expect(try fixture.credentials.accountsWithCredentials() == [kept])
    }

    @Test("Sync errors that need a sign-in mark the account once; others do nothing")
    func markNeedsSignIn() throws {
        let fixture = AccountFixture()
        let manager = fixture.manager()
        let id = manager.store(signInResult()).account.id
        #expect(manager.markNeedsSignIn(id, because: .offline) == nil)
        #expect(manager.markNeedsSignIn(id, because: .tunnelUnavailable()) == nil)
        #expect(manager.markNeedsSignIn(id, because: .accessExpired) == .accessExpired)
        #expect(manager.markNeedsSignIn(id, because: .accessGate) == nil)
        #expect(try fixture.registry.load()[id]?.status == .accessExpired)
        #expect(manager.markNeedsSignIn(id, because: .expired) == .tokenRejected)
    }

    @Test("Access re-login keeps the token, checks /me with both and stores the new credential")
    func reauthenticate() async throws {
        let newAccess = accessJWT(exp: 1_765_200_000)
        let fixture = AccountFixture(presenter: ScriptedPresenter(.token(Secret(newAccess))))
        fixture.transport.on("/api/v1/me", Answer.me())
        let manager = fixture.manager()
        let id = manager.store(signInResult()).account.id
        manager.markNeedsSignIn(id, because: .accessExpired)
        #expect(try await manager.reauthenticateAccess(id))
        #expect(manager.currentAccount?.status == .active)
        #expect(try fixture.credentials.credential(.accessToken, for: id)?.value == newAccess)
        #expect(try fixture.credentials.credential(.openTodoToken, for: id)?.value == liveToken)
        let check = try #require(fixture.transport.requests(to: "/api/v1/me").first)
        #expect(check.headers["cf-access-token"] == newAccess)
        #expect(check.headers["Authorization"] == "Bearer \(liveToken)")
        #expect(fixture.presenter.calls == [.logIn(liveServer, freshSession: false)])
        // The account's clients use the new credential from now on.
        let headers = try await manager.authProvider(for: id).authorization().headers
        #expect(headers["cf-access-token"] == newAccess)
    }

    @Test("A closed re-login changes nothing")
    func reauthenticateCancelled() async throws {
        let fixture = AccountFixture(presenter: ScriptedPresenter(.cancelled))
        let manager = fixture.manager()
        let id = manager.store(signInResult()).account.id
        manager.markNeedsSignIn(id, because: .accessExpired)
        #expect(try await manager.reauthenticateAccess(id) == false)
        #expect(manager.currentAccount?.status == .accessExpired)
        #expect(fixture.transport.requests.isEmpty)
    }

    @Test("A re-login whose token OpenTodo no longer accepts marks the token")
    func reauthenticateTokenRejected() async {
        let fixture = AccountFixture()
        fixture.transport.on("/api/v1/me", Answer.openTodoError(401, "unauthorized"))
        let manager = fixture.manager()
        let id = manager.store(signInResult()).account.id
        manager.markNeedsSignIn(id, because: .accessExpired)
        await #expect(throws: AppError.expired) { try await manager.reauthenticateAccess(id) }
        #expect(manager.currentAccount?.status == .tokenRejected)
    }

    @Test("Sign-out deletes the credentials, the login web data, the local data and the entry")
    func signOut() async throws {
        let fixture = AccountFixture()
        let manager = fixture.manager()
        let id = manager.store(signInResult()).account.id
        let database = try #require(manager.databaseURL(for: id))
        try FileManager.default.createDirectory(
            at: database.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("db".utf8).write(to: database)
        await manager.signOut(id)
        #expect(fixture.credentials.itemCount == 0)
        #expect(manager.currentAccount == nil)
        #expect(try fixture.registry.load().accounts.isEmpty)
        #expect(fixture.presenter.calls == [.discard(liveServer)])
        #expect(!FileManager.default.fileExists(atPath: database.deletingLastPathComponent().path))
    }
}

@Suite("AccountAuth and PausableTransport")
struct AccountAuthTests {
    @Test("Acceptance is written to the store once, after the first proof")
    func persistsAcceptance() async throws {
        let store = InMemoryCredentialStore()
        let id = AccountID(rawValue: "a")
        try store.setCredential(StoredCredential(value: liveToken), .openTodoToken, for: id)
        try store.setCredential(StoredCredential(value: liveAccessToken), .accessToken, for: id)
        let auth = AccountAuth(
            accountID: id, token: try store.credential(.openTodoToken, for: id),
            access: try store.credential(.accessToken, for: id), store: store, now: { testNow })
        #expect(try await auth.authorization().access == .neverAccepted)
        await auth.record(.accessCredentialAccepted)
        #expect(try await auth.authorization().access == .previouslyAccepted)
        #expect(try store.credential(.accessToken, for: id)?.acceptedAt == testNow)
        #expect(try store.credential(.openTodoToken, for: id)?.acceptedAt == nil)
        await auth.record(.tokenAccepted)
        #expect(try store.credential(.openTodoToken, for: id)?.acceptedAt == testNow)
    }

    @Test("A stored acceptance makes a later Access gate accessExpired, across a relaunch")
    func expiredAfterRelaunch() async throws {
        let fixture = AccountFixture()
        let id = fixture.manager().store(signInResult()).account.id
        // Relaunch: a new manager reads the stored acceptance.
        let manager = fixture.manager()
        fixture.transport.on("/api/v1/tasks", Answer.accessGate)
        let current = try #require(manager.currentAccount)
        let client = try #require(manager.client(for: current, transport: fixture.transport))
        await #expect(throws: AppError.accessExpired) { _ = try await client.tasks() }
        #expect(manager.currentAccount?.id == id)
    }

    @Test("A paused transport fails at once without sending; resumed, it sends again")
    func pause() async throws {
        let network = ScriptedTransport()
        network.on("/api/v1/health", Answer.health())
        let transport = PausableTransport(network)
        let request = HTTPRequest(method: .get, url: URL(string: "https://\(liveHost)/api/v1/health")!)
        transport.pause(because: .accessExpired)
        await #expect(throws: AppError.accessExpired) { _ = try await transport.send(request) }
        #expect(network.requests.isEmpty)
        transport.resume()
        #expect(try await transport.send(request).statusCode == 200)
    }
}
