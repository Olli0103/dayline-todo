import Foundation
import OpenTodoAPI
import OpenTodoCredentials
import OpenTodoModel
import OpenTodoRepository
import Synchronization
import Testing
@testable import OpenTodoFeatures

/// Issue #154 (owner decision D7: one account per device): another user from the token
/// flow replaces the account after a warning with the unsent-change count; sign-out leaves
/// no account; a second account left by an earlier build is forgotten at launch.
@MainActor
@Suite("Account switch (issue #154)")
struct AccountSwitchTests {
    static let newToken = "ot_second-user-token-not-real"

    /// A credential store that records the order of writes and deletions, and whether the
    /// replaced account's data folder still existed when the new token was stored.
    final class RecordingCredentialStore: CredentialStore {
        enum Event: Hashable {
            case set(AccountID, folderOfReplacedExists: Bool)
            case remove(AccountID)
        }

        let base = InMemoryCredentialStore()
        private let state = Mutex<(events: [Event], replacedFolder: URL?)>(([], nil))

        var events: [Event] { state.withLock { $0.events } }

        func watch(replacedFolder: URL) { state.withLock { $0.replacedFolder = replacedFolder } }

        func credential(
            _ kind: CredentialKind, for account: AccountID
        ) throws(CredentialStoreError) -> StoredCredential? {
            try base.credential(kind, for: account)
        }

        func setCredential(
            _ credential: StoredCredential, _ kind: CredentialKind, for account: AccountID
        ) throws(CredentialStoreError) {
            state.withLock { state in
                guard kind == .openTodoToken, let folder = state.replacedFolder else { return }
                state.events.append(
                    .set(account, folderOfReplacedExists: FileManager.default.fileExists(atPath: folder.path)))
            }
            try base.setCredential(credential, kind, for: account)
        }

        func removeCredential(_ kind: CredentialKind, for account: AccountID) throws(CredentialStoreError) {
            state.withLock { state in
                if kind == .openTodoToken, state.replacedFolder != nil { state.events.append(.remove(account)) }
            }
            try base.removeCredential(kind, for: account)
        }

        func accountsWithCredentials() throws(CredentialStoreError) -> Set<AccountID> {
            try base.accountsWithCredentials()
        }
    }

    /// A signed-in session on a tunnel-only server as `user-1`, with `unsent` changes in
    /// its fixture repository, a Quick Add draft and a file in its data folder.
    struct Setup {
        let fixture: AccountFixture
        let credentials: RecordingCredentialStore
        let session: AccountSession
        let opened: AccountScopeTests.Opened
        let old: StoredAccount
        let folder: AccountDataFolder

        func manager() -> AccountManager {
            AccountManager(
                registry: fixture.registry, credentials: credentials, presenter: fixture.presenter,
                transport: fixture.transport, environment: testEnvironment, dataDirectory: fixture.directory)
        }

        func cleanUp() { try? FileManager.default.removeItem(at: fixture.directory) }
    }

    static func setUp(unsent: Int) async throws -> Setup {
        let fixture = AccountFixture()
        let credentials = RecordingCredentialStore()
        let opened = AccountScopeTests.Opened()
        func manager() -> AccountManager {
            AccountManager(
                registry: fixture.registry, credentials: credentials, presenter: fixture.presenter,
                transport: fixture.transport, environment: testEnvironment, dataDirectory: fixture.directory)
        }
        let old = manager().store(signInResult(access: nil)).account
        let session = AccountSession(
            manager: manager(),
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
        let folder = try #require(session.dataFolder)
        try FileManager.default.createDirectory(at: folder.url, withIntermediateDirectories: true)
        try Data("db".utf8).write(to: folder.database)
        session.quickAddDraftStore?.save(QuickAddDraft(context: .inbox, title: "Draft of the first account"))
        let repository = try #require(opened.repositories.first)
        // Changes that can't be sent (the server is unreachable) stay in the outbox.
        await repository.setFailure(.failingSync(.offline))
        for index in 0..<unsent { try await repository.create(TaskDraft(title: "Unsent \(index)")) }
        credentials.watch(replacedFolder: folder.url)
        return Setup(
            fixture: fixture, credentials: credentials, session: session, opened: opened, old: old, folder: folder)
    }

    /// "Sign in again" after a rejected token, finished as `userID` with `token`.
    static func renew(_ setup: Setup, as userID: String, token: String = newToken) async throws {
        let gate = setup.session.gate
        gate.markNeedsSignIn(.tokenRejected)
        await gate.signInAgain()
        let flow = try #require(gate.signIn)
        setup.fixture.transport.on("/api/v1/health", Answer.health())
        setup.fixture.transport.on("/api/v1/me", Answer.me(id: userID))
        await flow.submitServer()
        flow.apiToken = token
        await flow.submitAPIToken()
        flow.finish()
    }

    // MARK: - The question

    @Test("Another user from the token flow asks first, with the unsent-change count; nothing changes meanwhile")
    func asksWithCount() async throws {
        let setup = try await Self.setUp(unsent: 2)
        defer { setup.cleanUp() }
        let gate = setup.session.gate
        try await Self.renew(setup, as: "user-2")

        #expect(await eventually { gate.accountSwitchRequest != nil })
        let request = try #require(gate.accountSwitchRequest)
        #expect(request.unsentChangeCount == 2)
        #expect(request.warnsAboutUnsentChanges)
        #expect(request.newAccount.userID == "user-2")
        // The question is asked over the finished sign-in flow; the old account is untouched.
        #expect(gate.isRenewingSignIn)
        #expect(gate.account?.userID == "user-1")
        #expect(setup.session.account?.id == setup.old.id)
        #expect(setup.opened.repositories.count == 1)
        #expect(setup.manager().accounts.map(\.id) == [setup.old.id])
        #expect(try setup.credentials.credential(.openTodoToken, for: setup.old.id)?.value == liveToken)
        #expect(FileManager.default.fileExists(atPath: setup.folder.database.path))
    }

    @Test("Without unsent changes the question still asks, without the warning")
    func asksWithoutUnsentChanges() async throws {
        let setup = try await Self.setUp(unsent: 0)
        defer { setup.cleanUp() }
        try await Self.renew(setup, as: "user-2")
        #expect(await eventually { setup.session.gate.accountSwitchRequest != nil })
        #expect(setup.session.gate.accountSwitchRequest?.unsentChangeCount == 0)
        #expect(setup.session.gate.accountSwitchRequest?.warnsAboutUnsentChanges == false)
    }

    @Test("A new token for the same user asks nothing and keeps the account")
    func sameUserAsksNothing() async throws {
        let setup = try await Self.setUp(unsent: 1)
        defer { setup.cleanUp() }
        try await Self.renew(setup, as: "user-1")
        #expect(setup.session.gate.accountSwitchRequest == nil)
        #expect(setup.session.gate.signIn == nil)
        #expect(setup.session.gate.signInAgainReason == nil)
        #expect(setup.session.account?.id == setup.old.id)
        #expect(try setup.credentials.credential(.openTodoToken, for: setup.old.id)?.value == Self.newToken)
        #expect(await staysTrue { setup.opened.repositories.count == 1 })
    }

    // MARK: - Confirm and cancel

    @Test("Confirming deletes the old account's credentials and data folder before the new one is stored")
    func confirmReplaces() async throws {
        let setup = try await Self.setUp(unsent: 2)
        defer { setup.cleanUp() }
        let gate = setup.session.gate
        let first = try #require(setup.opened.repositories.first)
        let refusal = RefusedStructureChange(
            id: "c1", kind: .label, entityID: "label", currentName: "Original", reason: "invalid", name: "Draft")
        await first.simulateRefusal(refusal)
        var oldNotices = first.refusedStructureChanges().makeAsyncIterator()
        let beforeSwitch = await oldNotices.next()
        #expect(beforeSwitch == [refusal])
        var reported: [ObjectIdentifier?] = []
        setup.session.onRepositoryChange = { repository in
            reported.append(repository.map { ObjectIdentifier($0 as AnyObject) })
        }
        let draftStore = try #require(setup.session.quickAddDraftStore)
        try await Self.renew(setup, as: "user-2")
        #expect(await eventually { gate.accountSwitchRequest != nil })

        gate.confirmAccountSwitch()
        #expect(gate.accountSwitchRequest == nil)
        #expect(gate.signIn == nil)
        #expect(gate.signInAgainReason == nil)
        #expect(gate.account?.userID == "user-2")
        #expect(draftStore.isClosed)
        #expect(await eventually { setup.opened.repositories.count == 2 })

        let new = try #require(setup.session.account)
        #expect(new.id != setup.old.id)
        #expect(new.account.userID == "user-2")
        #expect(setup.opened.accounts == [setup.old.id, new.id])
        // The old account is gone: list entry, credentials, data folder (database and draft).
        #expect(setup.manager().accounts.map(\.id) == [new.id])
        #expect(try setup.fixture.registry.load().currentID == new.id)
        #expect(try setup.credentials.accountsWithCredentials() == [new.id])
        #expect(!FileManager.default.fileExists(atPath: setup.folder.url.path))
        // In that order: the old token was deleted, and its folder too, before the new token was stored.
        #expect(setup.credentials.events == [.remove(setup.old.id), .set(new.id, folderOfReplacedExists: false)])
        #expect(try setup.credentials.credential(.openTodoToken, for: new.id)?.value == Self.newToken)
        // What follows the account saw the old one close, then the new one open (#123).
        let second = try #require(setup.opened.repositories.last)
        #expect(reported == [nil, ObjectIdentifier(second)])
        var newNotices = second.refusedStructureChanges().makeAsyncIterator()
        let afterSwitch = await newNotices.next()
        #expect(afterSwitch == [])
        #expect(setup.session.quickAddDraftStore?.load() == nil, "The new account starts without the old draft")
        #expect(setup.fixture.presenter.calls == [.discard(liveServer)])
    }

    @Test("Cancelling changes nothing: same account, data, credentials and Sign in again")
    func cancelKeeps() async throws {
        let setup = try await Self.setUp(unsent: 2)
        defer { setup.cleanUp() }
        let gate = setup.session.gate
        var reported = 0
        setup.session.onRepositoryChange = { _ in reported += 1 }
        let repository = try #require(setup.session.repository)
        try await Self.renew(setup, as: "user-2")
        #expect(await eventually { gate.accountSwitchRequest != nil })

        gate.cancelAccountSwitch()
        #expect(gate.accountSwitchRequest == nil)
        #expect(gate.signIn == nil, "The sign-in flow closes")
        #expect(gate.account?.userID == "user-1")
        #expect(gate.signInAgainReason == .tokenRejected, "Still asks to sign in again")
        gate.confirmAccountSwitch()
        #expect(await staysTrue { setup.opened.repositories.count == 1 })
        #expect(reported == 0)
        #expect(setup.session.account?.id == setup.old.id)
        let current = setup.session.repository.map { ObjectIdentifier($0 as AnyObject) }
        #expect(current == ObjectIdentifier(repository as AnyObject))
        #expect(setup.manager().accounts.map(\.id) == [setup.old.id])
        #expect(try setup.credentials.accountsWithCredentials() == [setup.old.id])
        #expect(try setup.credentials.credential(.openTodoToken, for: setup.old.id)?.value == liveToken)
        #expect(setup.credentials.events.isEmpty)
        #expect(FileManager.default.fileExists(atPath: setup.folder.database.path))
        #expect(setup.session.quickAddDraftStore?.load()?.title == "Draft of the first account")
        #expect(await (setup.opened.repositories.first?.statusSnapshot().pendingChangeCount) == 2)
        #expect(setup.fixture.presenter.calls.isEmpty)

        // Closing the sign-in flow while the count is still being read drops the result too.
        await gate.signInAgain()
        let flow = try #require(gate.signIn)
        await flow.submitServer()
        flow.apiToken = Self.newToken
        await flow.submitAPIToken()
        flow.finish()
        gate.cancelSignInAgain()
        #expect(await staysTrue { gate.accountSwitchRequest == nil })
        #expect(setup.session.account?.id == setup.old.id)
    }

    // MARK: - The gate alone

    @Test("The gate holds another account's result until the user decides; the same account goes through")
    func gateQuestion() async throws {
        let gate = SignInAgainGateTests.gate(reason: .tokenRejected)
        var results: [SignInResult] = []
        gate.onSignedIn = { results.append($0) }
        gate.isAnotherAccount = { _ in true }
        gate.unsentChangeCount = { 3 }

        func finishTokenFlow() async throws {
            await gate.signInAgain()
            let flow = try #require(gate.signIn)
            await flow.submitServer()
            flow.apiToken = "ot_not-a-real-token"
            await flow.submitAPIToken()
            flow.finish()
        }

        try await finishTokenFlow()
        #expect(await eventually { gate.accountSwitchRequest?.unsentChangeCount == 3 })
        #expect(results.isEmpty)
        gate.cancelAccountSwitch()
        #expect(results.isEmpty)
        #expect(gate.account == SignInAgainGateTests.account)
        #expect(gate.signInAgainReason == .tokenRejected)

        try await finishTokenFlow()
        #expect(await eventually { gate.accountSwitchRequest != nil })
        gate.confirmAccountSwitch()
        #expect(results.count == 1)
        #expect(gate.account == results.first?.account)
        #expect(gate.signInAgainReason == nil)

        gate.isAnotherAccount = { _ in false }
        gate.markNeedsSignIn(.tokenRejected)
        try await finishTokenFlow()
        #expect(results.count == 2, "The same account needs no question")
        #expect(gate.accountSwitchRequest == nil)
    }

    // MARK: - Sign-out and launch

    @Test("Sign-out leaves no account, also after a relaunch")
    func signOutLeavesNone() async throws {
        let setup = try await Self.setUp(unsent: 0)
        defer { setup.cleanUp() }
        setup.session.gate.requestSignOut(unsentChangeCount: 0)
        setup.session.gate.confirmSignOut()
        #expect(setup.session.account == nil)
        #expect(setup.session.gate.signIn != nil)
        // The sign-out is on record at once; the record goes when everything is deleted.
        #expect(try setup.fixture.registry.load().accounts.isEmpty)
        #expect(await eventually { (try? setup.credentials.accountsWithCredentials().isEmpty) == true })
        #expect(await eventually { !setup.session.isInTransition })
        #expect(try setup.fixture.registry.load() == AccountList())
        let relaunched = setup.manager()
        #expect(relaunched.currentAccount == nil)
        #expect(relaunched.accounts.isEmpty)
    }

    @Test("An earlier build's second account is forgotten at launch; the current one and its data stay")
    func launchForgetsSecondAccount() async throws {
        let fixture = AccountFixture()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        let otherServer = try ServerAddress(parsing: "other.example.test")
        let older = StoredAccount(
            id: AccountID(rawValue: "older"),
            account: SignedInAccount(server: otherServer, connectionMode: .accessLogin, userID: "user-1"),
            signedInAt: testNow)
        let current = StoredAccount(
            id: AccountID(rawValue: "current"),
            account: SignedInAccount(server: liveServer, connectionMode: .tunnelOnly, userID: "user-2"),
            signedInAt: testNow)
        try fixture.registry.save(AccountList(accounts: [older, current], currentID: current.id))
        let files = FileManager.default
        for account in [older, current] {
            let token = StoredCredential(value: "ot_\(account.id.rawValue)")
            try fixture.credentials.setCredential(token, .openTodoToken, for: account.id)
            let folder = AccountDataFolder(url: fixture.directory.appendingPathComponent(account.id.rawValue))
            try files.createDirectory(at: folder.url, withIntermediateDirectories: true)
            try Data("db".utf8).write(to: folder.database)
        }

        let manager = fixture.manager()
        #expect(manager.currentAccount?.id == current.id)
        #expect(manager.accounts.map(\.id) == [current.id])
        #expect(try fixture.credentials.accountsWithCredentials() == [current.id])
        #expect(try fixture.credentials.credential(.openTodoToken, for: current.id)?.value == "ot_current")
        // The older account stays on record until its server's login web data is gone too.
        #expect(await eventually { fixture.presenter.calls == [.discard(otherServer)] })
        #expect(
            await eventually {
                (try? fixture.registry.load()) == AccountList(accounts: [current], currentID: current.id)
            })
        #expect(!files.fileExists(atPath: fixture.directory.appendingPathComponent("older").path))
        #expect(files.fileExists(atPath: try #require(manager.databaseURL(for: current.id)).path))
    }

    @Test("Sign-out by an earlier build made the older account current: it is the one kept")
    func launchKeepsCurrentOnly() async throws {
        let fixture = AccountFixture()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        let first = StoredAccount(
            id: AccountID(rawValue: "first"),
            account: SignedInAccount(server: liveServer, connectionMode: .accessLogin, userID: "user-1"),
            signedInAt: testNow)
        let second = StoredAccount(
            id: AccountID(rawValue: "second"),
            account: SignedInAccount(server: liveServer, connectionMode: .accessLogin, userID: "user-2"),
            signedInAt: testNow)
        // A list without a current ID keeps the account earlier builds showed: the first.
        try fixture.registry.save(AccountList(accounts: [first, second]))
        #expect(fixture.manager().accounts.map(\.id) == [first.id])
        #expect(try fixture.registry.load().currentID == first.id)
        // The same server stays signed in to Access: its web data is not discarded.
        #expect(await staysTrue { fixture.presenter.calls.isEmpty })
    }

    @Test("A launch with another server's second account discards that server's login web data")
    func launchDiscardsOtherServer() async throws {
        let fixture = AccountFixture()
        let otherServer = try ServerAddress(parsing: "other.example.test")
        let older = StoredAccount(
            id: AccountID(rawValue: "older"),
            account: SignedInAccount(server: otherServer, connectionMode: .accessLogin), signedInAt: testNow)
        let current = StoredAccount(
            id: AccountID(rawValue: "current"),
            account: SignedInAccount(server: liveServer, connectionMode: .accessLogin), signedInAt: testNow)
        try fixture.registry.save(AccountList(accounts: [older, current], currentID: current.id))
        _ = fixture.manager()
        #expect(await eventually { fixture.presenter.calls == [.discard(otherServer)] })
    }

    @Test("Which sign-in is another account: another user ID, another server, or an ID that is not known")
    func anotherAccountRule() throws {
        let manager = AccountFixture().manager()
        #expect(!manager.isAnotherAccount(signInResult()), "No account yet")
        #expect(!manager.hasUnconfirmedIdentity(signInResult(userID: nil)), "No account yet")
        _ = manager.store(signInResult())
        #expect(!manager.isAnotherAccount(signInResult(token: Self.newToken)))
        #expect(!manager.hasUnconfirmedIdentity(signInResult(token: Self.newToken)))
        // Security review S18: an unknown ID no longer counts as the same account. The
        // question is asked, worded for an identity that could not be confirmed.
        #expect(manager.isAnotherAccount(signInResult(userID: nil)))
        #expect(manager.hasUnconfirmedIdentity(signInResult(userID: nil)))
        #expect(manager.isAnotherAccount(signInResult(userID: "user-2")))
        #expect(!manager.hasUnconfirmedIdentity(signInResult(userID: "user-2")), "A known other user")
        let other = signInResult(server: try ServerAddress(parsing: "other.example.test"))
        #expect(manager.isAnotherAccount(other))
        #expect(!manager.hasUnconfirmedIdentity(other), "Another server is another account, whoever signs in")
    }
}
