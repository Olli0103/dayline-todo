import Foundation
import OpenTodoAPI
import OpenTodoCredentials
import OpenTodoModel
import OpenTodoRepository
import Testing
@testable import OpenTodoFeatures

/// Issue #387, "sign-in lost after an update": a new process must never end at "sign in"
/// because something could not be read once. Each test is one of the paths the root-cause
/// report names.
@MainActor
@Suite("The sign-in survives what could not be read once (issue #387)")
struct SignInKeptTests {
    let fixture = AccountFixture()
    let registry = FlakyRegistry()

    func manager() -> AccountManager {
        AccountManager(
            registry: registry, credentials: fixture.credentials, presenter: fixture.presenter,
            transport: fixture.transport, environment: testEnvironment, dataDirectory: fixture.directory)
    }

    func session(_ manager: AccountManager, opened: AccountScopeTests.Opened) -> AccountSession {
        AccountSession(
            manager: manager,
            signInService: LiveSignInService(
                transport: fixture.transport, presenter: fixture.presenter, environment: testEnvironment),
            transport: PausableTransport(fixture.transport), defaultServer: liveHost
        ) { account, _, database in
            let repository = FixtureRepository(projects: [], tasks: [])
            opened.accounts.append(account.id)
            opened.databases.append(database)
            opened.repositories.append(repository)
            return OpenedRepository(repository: repository)
        }
    }

    func cleanUp() { try? FileManager.default.removeItem(at: fixture.directory) }

    /// Creates the account's data folder with a database file in it.
    func writeData(of account: AccountID, _ manager: AccountManager) throws -> AccountDataFolder {
        let folder = try #require(manager.dataFolder(for: account))
        try FileManager.default.createDirectory(at: folder.url, withIntermediateDirectories: true)
        try Data("db".utf8).write(to: folder.database)
        return folder
    }

    static let locked = CredentialStoreError.keychain(status: -25308)

    // MARK: - A Keychain that cannot be read (report candidate 3)

    @Test("Keychain unreadable at launch, then readable: no request without a token, the status stays active")
    func keychainReadFailsThenWorks() async throws {
        defer { cleanUp() }
        let stored = manager().store(signInResult(access: nil)).account
        fixture.credentials.setFailure(Self.locked)
        fixture.transport.on("/api/v1/me", Answer.openTodoError(401, "unauthorized"))

        let manager = manager()
        #expect(manager.currentAccount?.status == .active)
        let auth = manager.authProvider(for: stored.id)
        #expect(auth.readError == Self.locked)
        #expect(manager.credentialsProblem(for: stored.id) == Self.locked)
        #expect(manager.lastCredentialError == Self.locked)
        await #expect(throws: AccountCredentialsUnavailable(Self.locked)) { try await auth.authorization() }

        // A request through the account's client never leaves the device: the server
        // cannot answer 401 to a request that carried no token.
        let client = try #require(manager.client(for: stored, transport: fixture.transport))
        await #expect(throws: AccountCredentialsUnavailable.self) { _ = try await client.me() }
        #expect(fixture.transport.requests.isEmpty)
        #expect(manager.currentAccount?.status == .active)
        #expect(try registry.load()[stored.id]?.status == .active)

        // Readable again: the same provider loads the token before its next request.
        fixture.credentials.setFailure(nil)
        fixture.transport.on("/api/v1/me", Answer.me())
        _ = try await client.me()
        #expect(fixture.transport.requests(to: "/api/v1/me").first?.headers["Authorization"] == "Bearer \(liveToken)")
        #expect(auth.readError == nil)
        #expect(manager.credentialsProblem(for: stored.id) == nil)
        #expect(manager.currentAccount?.status == .active)
    }

    @Test("A token that is known to be missing still marks the account; a read error never does")
    func missingIsNotUnreadable() throws {
        defer { cleanUp() }
        let stored = manager().store(signInResult(access: nil)).account
        fixture.credentials.setFailure(.keychain(status: -34018))
        #expect(manager().currentAccount?.status == .active, "A Mac build without the entitlement")
        fixture.credentials.setFailure(.unreadable)
        #expect(manager().currentAccount?.status == .active)
        fixture.credentials.setFailure(nil)
        try fixture.credentials.removeCredential(.openTodoToken, for: stored.id)
        let manager = manager()
        #expect(manager.currentAccount?.status == .tokenRejected)
        #expect(manager.currentAccount?.statusChange?.reason == AccountStatusChange.Reason.tokenMissing.rawValue)
    }

    @Test("What a sign-in put in memory is kept when the Keychain reads again")
    func reloadKeepsNewerCredentials() async throws {
        defer { cleanUp() }
        let stored = manager().store(signInResult(access: nil)).account
        fixture.credentials.setFailure(Self.locked)
        let manager = manager()
        let auth = manager.authProvider(for: stored.id)
        #expect(auth.readError != nil)
        // Signed in again while the Keychain still refuses: the new token is the one in use.
        _ = manager.store(signInResult(token: "ot_newer-test-token-not-real", access: nil))
        #expect(auth.readError == nil)
        fixture.credentials.setFailure(nil)
        #expect(auth.reloadIfNeeded())
        #expect(try await auth.authorization().headers["Authorization"] == "Bearer ot_newer-test-token-not-real")
    }

    @Test("Access re-login with an unreadable Keychain: the token is not called rejected")
    func reloginWithUnreadableKeychain() async throws {
        defer { cleanUp() }
        let first = manager()
        let stored = first.store(signInResult()).account
        first.markNeedsSignIn(stored.id, because: .accessExpired)
        fixture.credentials.setFailure(Self.locked)
        let manager = manager()
        await #expect(throws: AppError.contract()) { _ = try await manager.reauthenticateAccess(stored.id) }
        #expect(manager.currentAccount?.status == .accessExpired, "Not tokenRejected")
        #expect(fixture.transport.requests.isEmpty)
    }

    @Test("Session: an unreadable Keychain shows its own notice, keeps the account active, and heals by itself")
    func sessionWithUnreadableKeychain() async throws {
        defer { cleanUp() }
        let stored = manager().store(signInResult(access: nil)).account
        fixture.credentials.setFailure(Self.locked)
        let opened = AccountScopeTests.Opened()
        let session = session(manager(), opened: opened)
        #expect(session.account?.id == stored.id)
        #expect(session.account?.status == .active)
        #expect(session.gate.signInAgainReason == nil, "No \"Sign in again\"")
        #expect(session.repository != nil, "The cached data shows")
        #expect(session.storageNotice == .credentialsUnavailable)
        #expect(session.gate.storageNotice == .credentialsUnavailable)
        #expect(session.signInDiagnostics.keychainError == Self.locked)

        // Still locked: Retry changes nothing and marks nothing.
        await session.gate.retryStorage()
        #expect(session.storageNotice == .credentialsUnavailable)
        #expect(try registry.load()[stored.id]?.status == .active)

        // Unlocked: the app becoming active is enough.
        fixture.credentials.setFailure(nil)
        await session.recoverSignIn()
        #expect(session.storageNotice == nil)
        #expect(session.gate.storageNotice == nil)
        #expect(session.account?.status == .active)
        #expect(opened.accounts == [stored.id], "The same repository all along")
    }

    @Test("Session: a build without the Keychain entitlement says so instead of asking for a token")
    func sessionWithoutEntitlement() async throws {
        defer { cleanUp() }
        _ = manager().store(signInResult(access: nil))
        fixture.credentials.setFailure(.keychain(status: LoginKeychainFallback.missingEntitlementStatus))
        let session = session(manager(), opened: AccountScopeTests.Opened())
        #expect(session.storageNotice == .signingProblem)
        #expect(session.gate.signInAgainReason == nil)
        #expect(session.account?.status == .active)
    }

    @Test("Storage notice: unreadable credentials rank below a sign-in that is not saved")
    func noticeRule() {
        func notice(
            _ problem: AccountStorageError? = nil, unreadable: CredentialStoreError?, account: Bool = true,
            unfinished: Bool = false
        ) -> StorageNotice? {
            AccountSession.storageNotice(
                problem: problem, isStoreAvailable: true, hasAccount: account, hasUnfinishedSignOut: unfinished,
                unreadableCredentials: unreadable)
        }
        #expect(notice(unreadable: Self.locked) == .credentialsUnavailable)
        #expect(notice(unreadable: Self.locked, unfinished: true) == .credentialsUnavailable)
        #expect(notice(unreadable: Self.locked, account: false) == nil)
        #expect(notice(.registry, unreadable: Self.locked) == .signInNotSaved)
        #expect(notice(unreadable: .keychain(status: -34018)) == .signingProblem)
        #expect(notice(unreadable: nil) == nil)
    }

    // MARK: - A stored "token rejected" (report candidate 11)

    /// An account stored as `tokenRejected` by `error`, with its token still in the Keychain.
    func rejectedAccount(because error: AppError = .unauthorized) -> StoredAccount {
        let manager = manager()
        let stored = manager.store(signInResult(access: nil)).account
        manager.markNeedsSignIn(stored.id, because: error)
        return stored
    }

    @Test("Stored tokenRejected with a token the server accepts: active again after one check")
    func recheckAccepts() async throws {
        defer { cleanUp() }
        let stored = rejectedAccount()
        fixture.transport.on("/api/v1/me", Answer.me())
        let manager = manager()
        #expect(manager.currentAccount?.status == .tokenRejected)
        #expect(await manager.recheckRejectedToken(stored.id) == .accepted)
        #expect(manager.currentAccount?.status == .active)
        let saved = try #require(try registry.load()[stored.id])
        #expect(saved.status == .active)
        #expect(saved.statusChange?.reason == AccountStatusChange.Reason.recheck.rawValue)
        // One request, to the account's own server, with its token and nothing else.
        let requests = fixture.transport.requests
        #expect(requests.count == 1)
        #expect(requests.first?.url.host == liveHost)
        #expect(requests.first?.url.path == "/api/v1/me")
        #expect(requests.first?.headers["Authorization"] == "Bearer \(liveToken)")
        #expect(requests.first?.headers["cookie"] == nil)
    }

    @Test("Stored tokenRejected: a real 401 stands, and so does a token that may not sync")
    func recheckRejects() async throws {
        defer { cleanUp() }
        let stored = rejectedAccount()
        fixture.transport.on("/api/v1/me", Answer.openTodoError(401, "unauthorized"))
        let manager = manager()
        #expect(await manager.recheckRejectedToken(stored.id) == .rejected)
        #expect(manager.currentAccount?.status == .tokenRejected)
        fixture.transport.on("/api/v1/me", Answer.me(scope: "read"))
        #expect(await manager.recheckRejectedToken(stored.id) == .rejected)
        #expect(manager.currentAccount?.status == .tokenRejected)
    }

    @Test("Stored tokenRejected: offline or a locked Keychain decides nothing; no token asks nothing")
    func recheckUndecided() async throws {
        defer { cleanUp() }
        let stored = rejectedAccount()
        let manager = manager()
        // No handler: the transport is offline.
        #expect(await manager.recheckRejectedToken(stored.id) == .undecided)
        #expect(manager.currentAccount?.status == .tokenRejected)

        fixture.credentials.setFailure(Self.locked)
        let locked = self.manager()
        #expect(await locked.recheckRejectedToken(stored.id) == .undecided)
        fixture.credentials.setFailure(nil)

        try fixture.credentials.removeCredential(.openTodoToken, for: stored.id)
        let count = fixture.transport.requests.count
        let without = self.manager()
        #expect(await without.recheckRejectedToken(stored.id) == .rejected)
        #expect(fixture.transport.requests.count == count, "Nothing to ask about")
    }

    @Test("A token rejected for its scope is not asked about: /me answers such a token too")
    func recheckSkipsScope() async throws {
        defer { cleanUp() }
        let stored = rejectedAccount(because: .insufficientScope)
        fixture.transport.on("/api/v1/me", Answer.me())
        let manager = manager()
        #expect(manager.currentAccount?.statusChange?.errorCode == "insufficientScope")
        #expect(await manager.recheckRejectedToken(stored.id) == .rejected)
        #expect(fixture.transport.requests.isEmpty)
    }

    @Test("Session: a stored tokenRejected with a working token ends \"Sign in again\" at launch")
    func sessionRecheck() async throws {
        defer { cleanUp() }
        let stored = rejectedAccount()
        fixture.transport.on("/api/v1/me", Answer.me())
        let transport = PausableTransport(fixture.transport)
        let opened = AccountScopeTests.Opened()
        let session = AccountSession(
            manager: manager(),
            signInService: LiveSignInService(
                transport: fixture.transport, presenter: fixture.presenter, environment: testEnvironment),
            transport: transport, defaultServer: liveHost
        ) { account, _, _ in
            opened.accounts.append(account.id)
            return OpenedRepository(repository: FixtureRepository(projects: [], tasks: []))
        }
        // The launch itself applies what is stored: cached data, paused, "Sign in again".
        #expect(session.gate.signInAgainReason == .tokenRejected)
        #expect(transport.pauseReason != nil)
        try await waitUntil { session.account?.status == .active }
        #expect(session.gate.signInAgainReason == nil)
        #expect(transport.pauseReason == nil)
        #expect(!session.sync.isPaused)
        #expect(opened.accounts == [stored.id], "The cached rows' repository stays")
        #expect(try registry.load()[stored.id]?.status == .active)
        // Once per launch.
        await session.recoverSignIn()
        #expect(fixture.transport.requests(to: "/api/v1/me").count == 1)
    }

    @Test("Session: a stored tokenRejected that the server confirms stays, and is asked about once")
    func sessionRecheckStands() async throws {
        defer { cleanUp() }
        _ = rejectedAccount()
        fixture.transport.on("/api/v1/me", Answer.openTodoError(401, "unauthorized"))
        let session = session(manager(), opened: AccountScopeTests.Opened())
        try await waitUntil { fixture.transport.requests(to: "/api/v1/me").count == 1 }
        await session.recoverSignIn()
        await session.recoverSignIn()
        #expect(session.gate.signInAgainReason == .tokenRejected)
        #expect(session.account?.status == .tokenRejected)
        #expect(fixture.transport.requests(to: "/api/v1/me").count == 1)
    }

    @Test("Session: offline at launch, the check runs again when the app becomes active")
    func sessionRecheckLater() async throws {
        defer { cleanUp() }
        _ = rejectedAccount()
        let session = session(manager(), opened: AccountScopeTests.Opened())
        try await waitUntil { fixture.transport.requests(to: "/api/v1/me").count == 1 }
        await session.recoverSignIn()
        #expect(session.gate.signInAgainReason == .tokenRejected)
        fixture.transport.on("/api/v1/me", Answer.me())
        await session.recoverSignIn()
        #expect(session.gate.signInAgainReason == nil)
        #expect(session.account?.status == .active)
    }

    // MARK: - An account list that cannot be read (report candidate 4)

    @Test("Account list unreadable at launch, then readable: the stored account opens without a tap on Retry")
    func storeReloadsByItself() async throws {
        defer { cleanUp() }
        let first = manager()
        let old = first.store(signInResult(access: nil)).account
        let folder = try writeData(of: old.id, first)
        registry.failLoad(true)
        let opened = AccountScopeTests.Opened()
        let session = session(manager(), opened: opened)
        #expect(session.account == nil)
        #expect(session.storageNotice == .storeUnavailable)

        // Still locked: nothing happens, nothing is deleted.
        await session.recoverSignIn()
        #expect(session.account == nil)
        #expect(FileManager.default.fileExists(atPath: folder.database.path))

        registry.failLoad(false)
        await session.recoverSignIn()
        #expect(session.account?.id == old.id)
        #expect(session.gate.account == old.account)
        #expect(session.gate.signIn == nil, "The sign-in flow closes")
        #expect(session.storageNotice == nil)
        #expect(session.repository != nil)
        #expect(opened.accounts == [old.id])
        #expect(FileManager.default.fileExists(atPath: folder.database.path))
        #expect(try fixture.credentials.credential(.openTodoToken, for: old.id)?.value == liveToken)
    }

    @Test("A sign-in after the list became readable renews the stored account: same ID, data kept, saved")
    func signInFindsTheStoredAccount() async throws {
        defer { cleanUp() }
        let first = manager()
        let old = first.store(signInResult(access: nil)).account
        let folder = try writeData(of: old.id, first)
        registry.failLoad(true)
        let opened = AccountScopeTests.Opened()
        let session = session(manager(), opened: opened)
        registry.failLoad(false)
        // The same user signs in on the sign-in screen that the unreadable list left.
        try await AccountScopeTests.signIn(session.gate.signIn, as: "user-1", fixture)
        #expect(session.account?.id == old.id)
        #expect(session.storageNotice == nil, "Saved, not in memory only")
        #expect(try registry.load().accounts.map(\.id) == [old.id])
        #expect(FileManager.default.fileExists(atPath: folder.database.path))
        #expect(opened.accounts == [old.id])
    }

    @Test("Another user's sign-in never replaces a stored account that turned up unasked")
    func signInDoesNotReplaceUnasked() async throws {
        defer { cleanUp() }
        let first = manager()
        let old = first.store(signInResult(access: nil)).account
        let folder = try writeData(of: old.id, first)
        registry.failLoad(true)
        let session = session(manager(), opened: AccountScopeTests.Opened())
        registry.failLoad(false)
        try await AccountScopeTests.signIn(session.gate.signIn, as: "user-2", fixture)
        #expect(session.account?.id == old.id, "The stored account shows")
        #expect(session.gate.account == old.account)
        #expect(session.gate.signIn == nil)
        #expect(try registry.load().accounts.map(\.id) == [old.id])
        #expect(try registry.load().pendingSignOuts.isEmpty)
        #expect(FileManager.default.fileExists(atPath: folder.database.path), "Its unsent changes are kept")
        #expect(try fixture.credentials.credential(.openTodoToken, for: old.id)?.value == liveToken)
    }

    // MARK: - A sign-in that could not be stored (report candidates 4 and 12)

    @Test("A sign-in made while the list stays unreadable is not deleted as left over, and its user gets it back")
    func unsavedSignInIsKept() async throws {
        defer { cleanUp() }
        registry.failLoad(true)
        let unavailable = manager()
        let (memory, problem) = unavailable.store(signInResult(access: nil))
        #expect(problem == .registry)
        let folder = try writeData(of: memory.id, unavailable)
        #expect(FileManager.default.fileExists(atPath: folder.unsavedSignIn.path))
        // The mark names who signed in, and holds no secret.
        let mark = try String(contentsOf: folder.unsavedSignIn, encoding: .utf8)
        #expect(mark.contains("user-1"))
        #expect(!mark.contains(liveToken))

        // The next launch reads the list (it has no account): the folder is not an orphan.
        registry.failLoad(false)
        let next = manager()
        #expect(next.currentAccount == nil)
        #expect(FileManager.default.fileExists(atPath: folder.database.path))

        // The same user signs in: the same ID, so the data and unsent changes are back.
        let (again, saved) = next.store(signInResult(access: nil))
        #expect(saved == nil)
        #expect(again.id == memory.id)
        #expect(FileManager.default.fileExists(atPath: folder.database.path))
        #expect(!FileManager.default.fileExists(atPath: folder.unsavedSignIn.path), "On the list now")
        // And from here on it is an ordinary stored account.
        #expect(manager().currentAccount?.id == memory.id)
        #expect(FileManager.default.fileExists(atPath: folder.database.path))
    }

    @Test("An unsaved sign-in goes when another user is stored, and at sign-out; an unconfirmed one is never adopted")
    func unsavedSignInEnds() async throws {
        defer { cleanUp() }
        registry.failLoad(true)
        let unavailable = manager()
        let memory = unavailable.store(signInResult(access: nil)).account
        let folder = try writeData(of: memory.id, unavailable)
        let unknown = unavailable.store(signInResult(access: nil, userID: nil)).account
        let unknownFolder = try writeData(of: unknown.id, unavailable)
        registry.failLoad(false)

        // Without a confirmed user ID nothing says who it was (security review S18).
        let next = manager()
        #expect(next.store(signInResult(access: nil, userID: nil)).account.id != unknown.id)
        // One account per device: storing another user leaves no one else's data.
        #expect(!FileManager.default.fileExists(atPath: folder.url.path))
        #expect(!FileManager.default.fileExists(atPath: unknownFolder.url.path))

        // Sign-out leaves nothing either.
        registry.failLoad(true)
        let again = manager()
        let third = again.store(signInResult(access: nil)).account
        let thirdFolder = try writeData(of: third.id, again)
        registry.failLoad(false)
        let last = manager()
        let other = last.store(signInResult(access: nil, userID: nil)).account
        #expect(!FileManager.default.fileExists(atPath: thirdFolder.url.path))
        await last.signOut(other.id)
        last.removeUnsavedSignIns()
        let left = (try? FileManager.default.contentsOfDirectory(atPath: fixture.directory.path)) ?? []
        #expect(left.isEmpty)
    }

    @Test("A sign-in whose list write failed is kept the same way")
    func unsavedAfterFailedWrite() async throws {
        defer { cleanUp() }
        registry.failSave(true)
        let failing = manager()
        let (memory, problem) = failing.store(signInResult(access: nil))
        #expect(problem == .registry)
        let folder = try writeData(of: memory.id, failing)
        registry.failSave(false)
        let next = manager()
        #expect(next.currentAccount == nil)
        #expect(FileManager.default.fileExists(atPath: folder.database.path))
        #expect(next.store(signInResult(access: nil)).account.id == memory.id)
    }

    // MARK: - The account list across builds (report candidates 5 and 6)

    /// `accounts.json` as build 20261211.1345 wrote it: no `pendingSignOuts`, no
    /// `statusChange`, a server in the local network over http. Invented values.
    static let listFromBuild1345 = #"""
        {
          "accounts" : [
            {
              "account" : {
                "accountName" : "Alex Example",
                "connectionMode" : "tunnelOnly",
                "server" : {
                  "url" : "http:\/\/192.168.1.20:8080"
                },
                "serverVersion" : "1.15.0",
                "userID" : "user-1"
              },
              "id" : "0b6f6a52-3c1e-4c55-9d0e-7a0a4d1f2e11",
              "signedInAt" : 1765000000,
              "status" : "active"
            }
          ],
          "currentID" : "0b6f6a52-3c1e-4c55-9d0e-7a0a4d1f2e11"
        }
        """#

    @Test("Upgrade: an account list written by build 1345 opens with the same ID, active, and nothing deleted")
    func upgradeFromBuild1345() async throws {
        defer { cleanUp() }
        let file = fixture.directory.appendingPathComponent("accounts.json")
        try FileManager.default.createDirectory(at: fixture.directory, withIntermediateDirectories: true)
        try Data(Self.listFromBuild1345.utf8).write(to: file)
        let id = AccountID(rawValue: "0b6f6a52-3c1e-4c55-9d0e-7a0a4d1f2e11")
        try fixture.credentials.setCredential(
            StoredCredential(value: liveToken, acceptedAt: testNow), .openTodoToken, for: id)
        let data = fixture.directory.appendingPathComponent("Accounts", isDirectory: true)
        let database = AccountDataFolder(url: data.appendingPathComponent(id.rawValue, isDirectory: true)).database
        try FileManager.default.createDirectory(at: database.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("db".utf8).write(to: database)

        let manager = AccountManager(
            registry: FileAccountRegistry(fileURL: file), credentials: fixture.credentials,
            presenter: fixture.presenter, transport: fixture.transport, environment: testEnvironment,
            dataDirectory: data)
        #expect(manager.isStoreAvailable)
        let current = try #require(manager.currentAccount)
        #expect(current.id == id)
        #expect(current.status == .active)
        #expect(current.account.server.usesHTTP)
        #expect(!manager.hasPendingSignOut)
        #expect(FileManager.default.fileExists(atPath: database.path), "No orphan deletion")
        #expect(try fixture.credentials.credential(.openTodoToken, for: id)?.value == liveToken)
        #expect(try await manager.authProvider(for: id).authorization().headers["Authorization"] == "Bearer \(liveToken)")
        // A file this build writes still reads back as the same account.
        manager.markNeedsSignIn(id, because: .expired)
        let reread = try FileAccountRegistry(fileURL: file).load()
        #expect(reread[id]?.status == .tokenRejected)
        #expect(reread[id]?.statusChange?.errorCode == "expired")
    }

    @Test(
        "Every address the sign-in accepts is stored and read back as the same address",
        arguments: [
            "https://todo.example.test", "todo.example.test/opentodo", "http://192.168.1.20:8080",
            "http://10.0.0.5", "http://nas.local:3000", "http://nas.local/opentodo", "http://[fe80::1]:8080",
            "http://localhost:8080",
        ])
    func addressRoundTrip(text: String) throws {
        let address: ServerAddress
        do {
            address = try ServerAddress(parsing: text)
        } catch {
            // Not an address this build accepts: nothing is ever stored for it.
            return
        }
        let account = StoredAccount(
            id: .generate(), account: SignedInAccount(server: address, connectionMode: .tunnelOnly), signedInAt: testNow)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        let list = AccountList(accounts: [account], currentID: account.id)
        let decoded = try decoder.decode(AccountList.self, from: encoder.encode(list))
        #expect(decoded == list)
        #expect(decoded.current?.account.server == address)
    }
}
