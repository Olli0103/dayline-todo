import Foundation
import OpenTodoAPI
import OpenTodoCredentials
import OpenTodoModel
import OpenTodoRepository
import Synchronization
import Testing
@testable import OpenTodoFeatures

/// An account list that can refuse to be read or written (a directory that is not there, a
/// file still protected before the first unlock, a full disk).
final class FlakyRegistry: AccountRegistry {
    struct Unavailable: Error {}

    private let state: Mutex<(list: AccountList, failsLoad: Bool, failsSave: Bool, saves: Int)>

    init(_ list: AccountList = AccountList()) {
        state = Mutex((list, false, false, 0))
    }

    var stored: AccountList { state.withLock { $0.list } }
    var saveCount: Int { state.withLock { $0.saves } }

    func failLoad(_ fails: Bool) { state.withLock { $0.failsLoad = fails } }
    func failSave(_ fails: Bool) { state.withLock { $0.failsSave = fails } }

    func load() throws -> AccountList {
        try state.withLock { state in
            if state.failsLoad { throw Unavailable() }
            return state.list
        }
    }

    func save(_ list: AccountList) throws {
        try state.withLock { state in
            if state.failsSave { throw Unavailable() }
            state.list = list
            state.saves += 1
        }
    }
}

/// The security review's account-lifecycle findings (docs/research/security-review.md):
/// S02 (sign-out that can be interrupted or fail part-way), S03 (an account store that is
/// not available) and S18 (a local store reused without a confirmed identity).
@MainActor
@Suite("Account lifecycle (security review S02, S03, S18)")
struct AccountLifecycleTests {
    let fixture = AccountFixture()
    let registry = FlakyRegistry()

    func manager(
        removeFolder: AccountManager.RemoveFolder? = nil, excludeFromBackup: AccountManager.ExcludeFromBackup? = nil
    ) -> AccountManager {
        AccountManager(
            registry: registry, credentials: fixture.credentials, presenter: fixture.presenter,
            transport: fixture.transport, environment: testEnvironment, dataDirectory: fixture.directory,
            removeFolder: removeFolder ?? AccountManager.removeFolderFromDisk,
            excludeFromBackup: excludeFromBackup ?? AccountManager.excludeFromBackupOnDisk)
    }

    func session(
        _ manager: AccountManager, opened: AccountScopeTests.Opened, learnedUserID: String? = nil
    ) -> AccountSession {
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
            return OpenedRepository(repository: repository, userID: { learnedUserID })
        }
    }

    /// "Sign in again" after a rejected token, finished with `me` as the answer of
    /// `GET /api/v1/me`.
    func renew(_ session: AccountSession, me: @escaping ScriptedTransport.Handler) async throws {
        let gate = session.gate
        gate.markNeedsSignIn(.tokenRejected)
        await gate.signInAgain()
        let flow = try #require(gate.signIn)
        fixture.transport.on("/api/v1/health", Answer.health())
        fixture.transport.on("/api/v1/me", me)
        await flow.submitServer()
        flow.apiToken = AccountSwitchTests.newToken
        await flow.submitAPIToken()
        flow.finish()
    }

    /// `GET /api/v1/me` without `user.id`.
    static let meWithoutID = Answer.json(
        200, #"{"user":{"name":"Alex Example"},"auth":{"method":"token","scope":"full","token_name":"iPhone"}}"#)

    func cleanUp() { try? FileManager.default.removeItem(at: fixture.directory) }

    /// Creates the account's data folder with a database file in it.
    func writeData(of account: AccountID, _ manager: AccountManager) throws -> AccountDataFolder {
        let folder = try #require(manager.dataFolder(for: account))
        try FileManager.default.createDirectory(at: folder.url, withIntermediateDirectories: true)
        try Data("db".utf8).write(to: folder.database)
        return folder
    }

    // MARK: - S02: sign-out

    @Test("S02: the sign-out is on record before the gate reports it")
    func signOutIsRecordedFirst() async throws {
        defer { cleanUp() }
        let old = manager().store(signInResult(access: nil)).account
        let session = session(manager(), opened: AccountScopeTests.Opened())
        session.gate.requestSignOut(unsentChangeCount: 0)
        session.gate.confirmSignOut()
        // Nothing has run in the background yet: a launch from here must not find the account.
        #expect(registry.stored.current == nil)
        #expect(registry.stored.accounts.isEmpty)
        #expect(manager().currentAccount == nil)
        #expect(await eventually { (try? fixture.credentials.accountsWithCredentials()) == [] })
        _ = old
    }

    @Test("S02: a sign-in right after sign-out is not undone by the sign-out's clean-up")
    func signInAfterSignOutIsKept() async throws {
        defer { cleanUp() }
        let old = manager().store(signInResult(access: nil)).account
        let opened = AccountScopeTests.Opened()
        let session = session(manager(), opened: opened)
        session.gate.requestSignOut(unsentChangeCount: 0)
        session.gate.confirmSignOut()
        // The sign-in flow finishes before the sign-out's background work has started.
        session.gate.onSignedIn?(signInResult(token: AccountSwitchTests.newToken, access: nil))

        #expect(await eventually { session.account != nil && opened.accounts.count == 2 })
        let new = try #require(session.account)
        #expect(new.id != old.id, "The signed-out account's ID and data are never taken over")
        #expect(await eventually { (try? fixture.credentials.accountsWithCredentials()) == [new.id] })
        #expect(await staysTrue { registry.stored.current?.id == new.id })
        #expect(try fixture.credentials.credential(.openTodoToken, for: new.id)?.value == AccountSwitchTests.newToken)
        #expect(manager().currentAccount?.id == new.id)
    }

    @Test("S02: signing out again while a sign-in waits for the first sign-out leaves no account")
    func signOutWhileASignInWaits() async throws {
        defer { cleanUp() }
        _ = manager().store(signInResult(access: nil))
        let opened = AccountScopeTests.Opened()
        let session = session(manager(), opened: opened)
        let gate = session.gate
        gate.requestSignOut(unsentChangeCount: 0)
        gate.confirmSignOut()
        // A sign-in finishes while the deletion runs, and the user signs out again at once.
        let result = signInResult(token: AccountSwitchTests.newToken, access: nil)
        gate.onSignedIn?(result)
        #expect(session.isInTransition)
        gate.onSignedOut?(result.account)
        #expect(await eventually { !session.isInTransition })
        #expect(session.account == nil)
        #expect(opened.accounts.count == 1, "The waiting sign-in was never opened")
        #expect(registry.stored == AccountList())
        #expect(try fixture.credentials.accountsWithCredentials() == [])
    }

    @Test("S02: credentials that could not be deleted at sign-out are deleted before the next account is stored")
    func failedDeletionIsRetriedBeforeTheNextSignIn() async throws {
        defer { cleanUp() }
        let manager = manager()
        let old = manager.store(signInResult(access: nil)).account
        fixture.credentials.setFailure(.keychain(status: -25308))
        await manager.signOut(old.id)
        fixture.credentials.setFailure(nil)
        #expect(try fixture.credentials.accountsWithCredentials() == [old.id], "The Keychain refused")

        let new = manager.store(signInResult(token: AccountSwitchTests.newToken, access: nil, userID: "user-2")).account
        #expect(try fixture.credentials.accountsWithCredentials() == [new.id])
    }

    @Test("Sign-out deletes the cached profile pictures with the account's data (issue #397)")
    func signOutDeletesProfilePictures() async throws {
        defer { cleanUp() }
        let manager = manager()
        let account = manager.store(signInResult()).account
        let folder = try writeData(of: account.id, manager)
        #expect(folder.avatars == LiveRepository.avatarFolder(forDatabaseAt: folder.database))
        try FileManager.default.createDirectory(at: folder.avatars, withIntermediateDirectories: true)
        let picture = folder.avatars.appendingPathComponent("0190aaaa-bbbb-7ccc-8ddd-000000000001.2.avatar")
        try Data([0xFF, 0xD8, 0xFF]).write(to: picture)

        #expect(await manager.signOut(account.id))
        #expect(!FileManager.default.fileExists(atPath: picture.path))
        #expect(!FileManager.default.fileExists(atPath: folder.avatars.path))
        #expect(!FileManager.default.fileExists(atPath: folder.url.path))
    }

    @Test("S02: a sign-out cut short after its record is finished at the next launch; the account never opens again")
    func interruptedSignOutIsFinishedAtLaunch() async throws {
        defer { cleanUp() }
        let first = manager()
        let old = first.store(signInResult()).account
        let folder = try writeData(of: old.id, first)
        // The record is written; the app is ended before anything is deleted.
        #expect(first.beginSignOut(old.id))
        #expect(registry.stored.pendingSignOuts == [PendingSignOut(id: old.id, server: liveServer)])
        #expect(try fixture.credentials.accountsWithCredentials() == [old.id])
        #expect(FileManager.default.fileExists(atPath: folder.database.path))

        let relaunched = manager()
        #expect(relaunched.currentAccount == nil)
        #expect(relaunched.accounts.isEmpty)
        #expect(try fixture.credentials.accountsWithCredentials() == [])
        #expect(!FileManager.default.fileExists(atPath: folder.url.path))
        // The Access login web data goes too, and then the record.
        #expect(await eventually { fixture.presenter.calls == [.discard(liveServer)] })
        #expect(await eventually { !relaunched.hasPendingSignOut && registry.stored == AccountList() })
    }

    @Test("S02: a data folder that cannot be deleted stays on record and is deleted at a later launch")
    func failedFolderDeletionIsRetriedAtLaunch() async throws {
        defer { cleanUp() }
        struct Busy: Error {}
        let refuses: AccountManager.RemoveFolder = { _ in throw Busy() }
        let first = manager(removeFolder: refuses)
        let old = first.store(signInResult(access: nil)).account
        let folder = try writeData(of: old.id, first)
        #expect(await first.signOut(old.id) == false)
        #expect(first.hasPendingSignOut)
        #expect(first.currentAccount == nil)
        #expect(try fixture.credentials.accountsWithCredentials() == [], "What can be deleted is")
        #expect(FileManager.default.fileExists(atPath: folder.database.path))
        #expect(registry.stored.pendingSignOuts.map(\.id) == [old.id])

        // Still refused at the next launch: on record, and not opened.
        let second = manager(removeFolder: refuses)
        #expect(second.currentAccount == nil)
        #expect(second.hasPendingSignOut)

        let third = manager()
        #expect(third.currentAccount == nil)
        #expect(!FileManager.default.fileExists(atPath: folder.url.path))
        #expect(await eventually { !third.hasPendingSignOut && registry.stored.pendingSignOuts.isEmpty })
    }

    @Test("S02: a Keychain that refuses at sign-out keeps the record; the account stays closed and goes later")
    func lockedKeychainAtSignOut() async throws {
        defer { cleanUp() }
        let first = manager()
        let old = first.store(signInResult(access: nil)).account
        fixture.credentials.setFailure(.keychain(status: -25308))
        #expect(await first.signOut(old.id) == false)
        #expect(first.hasPendingSignOut)

        // A launch while the Keychain still refuses: the account is not back.
        let second = manager()
        #expect(second.currentAccount == nil)
        #expect(second.accounts.isEmpty)
        #expect(second.hasPendingSignOut)

        fixture.credentials.setFailure(nil)
        #expect(try fixture.credentials.accountsWithCredentials() == [old.id])
        #expect(await second.finishPendingSignOuts())
        #expect(try fixture.credentials.accountsWithCredentials() == [])
        #expect(registry.stored == AccountList())
    }

    @Test("S02: an account that is listed and on record as signed out is never opened")
    func recordWinsOverTheList() throws {
        defer { cleanUp() }
        let old = manager().store(signInResult(access: nil)).account
        // What an interrupted write or an older build could leave: both at once.
        var list = registry.stored
        list.pendingSignOuts = [PendingSignOut(id: old.id, server: liveServer)]
        try registry.save(list)
        let relaunched = manager()
        #expect(relaunched.currentAccount == nil)
        #expect(relaunched.accounts.isEmpty)
        #expect(try fixture.credentials.accountsWithCredentials() == [])
    }

    @Test("S02: a list that cannot be written at sign-out still deletes the account's credentials and data")
    func unwritableListAtSignOut() async throws {
        defer { cleanUp() }
        let first = manager()
        let old = first.store(signInResult(access: nil)).account
        let folder = try writeData(of: old.id, first)
        registry.failSave(true)
        #expect(first.beginSignOut(old.id) == false, "The record could not be written")
        #expect(await first.finishPendingSignOuts())
        #expect(first.currentAccount == nil)
        #expect(try fixture.credentials.accountsWithCredentials() == [])
        #expect(!FileManager.default.fileExists(atPath: folder.url.path))
    }

    @Test("S02: the web data of the server the next account uses is kept when an old sign-out is finished")
    func retrySparesTheNewAccountsServer() async throws {
        defer { cleanUp() }
        let other = try ServerAddress(parsing: "other.example.test")
        var list = AccountList()
        list.pendingSignOuts = [
            PendingSignOut(id: AccountID(rawValue: "gone-1"), server: liveServer),
            PendingSignOut(id: AccountID(rawValue: "gone-2"), server: other),
        ]
        try registry.save(list)
        fixture.credentials.setFailure(.keychain(status: -25308))
        let manager = manager()
        #expect(manager.hasPendingSignOut)
        #expect(await eventually { Set(fixture.presenter.calls) == [.discard(liveServer), .discard(other)] })
        fixture.credentials.setFailure(nil)

        let before = fixture.presenter.calls.count
        _ = manager.store(signInResult(access: nil))
        #expect(await eventually { !manager.hasPendingSignOut })
        #expect(Array(fixture.presenter.calls.dropFirst(before)) == [.discard(other)])
    }

    @Test("S02: the account list keeps the record across launches and reads a list written without one")
    func recordIsStored() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
            "AccountLifecycleTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = LiveAccounts.registry(in: directory)
        let account = StoredAccount(
            id: AccountID(rawValue: "a"), account: SignedInAccount(server: liveServer, connectionMode: .tunnelOnly),
            signedInAt: testNow)
        let list = AccountList(
            accounts: [account], currentID: account.id,
            pendingSignOuts: [PendingSignOut(id: AccountID(rawValue: "b"), server: liveServer)])
        try file.save(list)
        #expect(try file.load() == list)

        // A list as builds before the record wrote it.
        let earlier = #"{"accounts":[],"currentID":null}"#
        try Data(earlier.utf8).write(to: file.fileURL)
        #expect(try file.load() == AccountList())
        try Data(#"{"accounts":[]}"#.utf8).write(to: file.fileURL)
        #expect(try file.load() == AccountList())
    }

    // MARK: - S03: an account store that is not available

    @Test("S03: without a storage directory the account list is unavailable, not empty")
    func missingDirectoryIsUnavailable() throws {
        defer { cleanUp() }
        // An account from an earlier launch: its credentials are in the Keychain.
        let old = AccountID(rawValue: "stored-earlier")
        try fixture.credentials.setCredential(StoredCredential(value: liveToken), .openTodoToken, for: old)

        let registry = LiveAccounts.registry(inAvailable: nil)
        #expect(throws: (any Error).self) { try registry.load() }
        #expect(throws: (any Error).self) { try registry.save(AccountList()) }
        let manager = AccountManager(
            registry: registry, credentials: fixture.credentials, presenter: fixture.presenter,
            transport: fixture.transport, environment: testEnvironment)
        #expect(!manager.isStoreAvailable)
        #expect(manager.currentAccount == nil)
        #expect(try fixture.credentials.credential(.openTodoToken, for: old)?.value == liveToken)

        // A sign-in works for this launch and writes nothing.
        let (signedIn, problem) = manager.store(signInResult(token: AccountSwitchTests.newToken, access: nil))
        #expect(problem == .registry)
        #expect(manager.currentAccount == signedIn)
        #expect(manager.authProvider(for: signedIn.id).hasToken)
        #expect(try fixture.credentials.accountsWithCredentials() == [old])
    }

    @Test("S03: the list's file: missing is empty, unreadable is unavailable; the account is back once it reads")
    func unreadableFile() throws {
        defer { cleanUp() }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
            "AccountLifecycleTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = LiveAccounts.registry(in: directory)
        #expect(try file.load() == AccountList(), "No file: nothing is stored")
        func manager() -> AccountManager {
            AccountManager(
                registry: file, credentials: fixture.credentials, presenter: fixture.presenter,
                transport: fixture.transport, environment: testEnvironment, dataDirectory: fixture.directory)
        }
        let first = manager()
        let old = first.store(signInResult(access: nil)).account
        let folder = try writeData(of: old.id, first)
        let good = try Data(contentsOf: file.fileURL)

        // The file is there but does not read.
        try Data("not the list".utf8).write(to: file.fileURL)
        #expect(throws: (any Error).self) { try file.load() }
        let unavailable = manager()
        #expect(!unavailable.isStoreAvailable)
        #expect(unavailable.currentAccount == nil)
        #expect(try fixture.credentials.credential(.openTodoToken, for: old.id)?.value == liveToken)
        #expect(FileManager.default.fileExists(atPath: folder.database.path))
        #expect(try Data(contentsOf: file.fileURL) == Data("not the list".utf8), "Nothing was written over it")

        // In place of the file, something that is no file at all.
        try FileManager.default.removeItem(at: file.fileURL)
        try FileManager.default.createDirectory(at: file.fileURL, withIntermediateDirectories: true)
        #expect(throws: (any Error).self) { try file.load() }
        #expect(!manager().isStoreAvailable)
        #expect(try fixture.credentials.accountsWithCredentials() == [old.id])

        // Access returns.
        try FileManager.default.removeItem(at: file.fileURL)
        try good.write(to: file.fileURL)
        let recovered = manager()
        #expect(recovered.isStoreAvailable)
        #expect(recovered.currentAccount?.id == old.id)
        #expect(recovered.currentAccount?.status == .active)
        #expect(FileManager.default.fileExists(atPath: folder.database.path))
    }

    @Test("S03: the session of a launch with an unavailable store shows no account and says why")
    func sessionSaysTheStoreIsUnavailable() throws {
        defer { cleanUp() }
        _ = manager().store(signInResult(access: nil))
        registry.failLoad(true)
        let session = session(manager(), opened: AccountScopeTests.Opened())
        #expect(session.account == nil)
        #expect(session.storageProblem == .registry)
        #expect(session.gate.signIn != nil)
    }

    @Test("S03: a list that could not be read at launch is never overwritten")
    func unreadableListIsNotOverwritten() async throws {
        defer { cleanUp() }
        let old = manager().store(signInResult(access: nil)).account
        let before = registry.stored
        registry.failLoad(true)
        let unavailable = manager()
        #expect(unavailable.currentAccount == nil)
        // The directory is back while the app still runs, and the user signs in.
        registry.failLoad(false)
        _ = unavailable.store(signInResult(token: AccountSwitchTests.newToken, access: nil, userID: "user-2"))
        #expect(registry.stored == before)
        #expect(try fixture.credentials.credential(.openTodoToken, for: old.id)?.value == liveToken)
        // The next launch reads the list and finds the account as it was.
        let next = manager()
        #expect(next.currentAccount?.id == old.id)
        #expect(next.currentAccount?.status == .active)
        #expect(try fixture.credentials.accountsWithCredentials() == [old.id])
    }

    // MARK: - S18: reusing the local store

    @Test("S18: a sign-in without a confirmed user ID on both sides is never the same account")
    func unconfirmedIdentityIsAnotherAccount() throws {
        defer { cleanUp() }
        let confirmed = manager()
        _ = confirmed.store(signInResult(access: nil))
        #expect(!confirmed.isAnotherAccount(signInResult(token: AccountSwitchTests.newToken, access: nil)))
        #expect(confirmed.isAnotherAccount(signInResult(access: nil, userID: nil)), "An incomplete answer")
        #expect(confirmed.isAnotherAccount(signInResult(access: nil, userID: "")), "An empty ID")

        // A legacy profile: stored before the app kept the user ID.
        let legacy = AccountManager(
            registry: InMemoryAccountRegistry(), credentials: InMemoryCredentialStore(), presenter: nil,
            transport: fixture.transport, environment: testEnvironment)
        _ = legacy.store(signInResult(access: nil, userID: nil))
        #expect(legacy.isAnotherAccount(signInResult(access: nil)))
        #expect(legacy.isAnotherAccount(signInResult(access: nil, userID: nil)))
    }

    @Test("S18: a profile without a user ID whose repository learned it keeps its data for the same user")
    func learnedIdentityKeepsTheAccount() async throws {
        defer { cleanUp() }
        let old = manager().store(signInResult(access: nil, userID: nil)).account
        let opened = AccountScopeTests.Opened()
        let session = session(manager(), opened: opened, learnedUserID: "user-1")
        try await renew(session, me: Answer.me(id: "user-1"))
        #expect(session.gate.accountSwitchRequest == nil)
        #expect(session.gate.signIn == nil)
        #expect(session.account?.id == old.id)
        #expect(session.account?.account.userID == "user-1")
        #expect(registry.stored.current?.account.userID == "user-1", "Recorded with the account")
        #expect(try fixture.credentials.credential(.openTodoToken, for: old.id)?.value == AccountSwitchTests.newToken)
        #expect(await staysTrue { opened.repositories.count == 1 })
    }

    @Test("S18: the learned user ID is recorded with the account as soon as the session sees it")
    func learnedIdentityIsRecorded() async throws {
        defer { cleanUp() }
        let old = manager().store(signInResult(access: nil, userID: nil)).account
        let session = session(manager(), opened: AccountScopeTests.Opened(), learnedUserID: "user-1")
        #expect(await eventually { session.account?.account.userID == "user-1" })
        #expect(registry.stored.current?.account.userID == "user-1")
        // A known ID is never replaced.
        #expect(manager().confirmIdentity(of: old.id, userID: "user-2") == nil)
        #expect(manager().confirmIdentity(of: old.id, userID: "") == nil)
        #expect(registry.stored.current?.account.userID == "user-1")
    }

    @Test("S18: a learned ID of another user asks like any other account")
    func learnedIdentityOfAnotherUser() async throws {
        defer { cleanUp() }
        _ = manager().store(signInResult(access: nil, userID: nil))
        let session = session(manager(), opened: AccountScopeTests.Opened(), learnedUserID: "user-1")
        try await renew(session, me: Answer.me(id: "user-2"))
        #expect(await eventually { session.gate.accountSwitchRequest != nil })
        #expect(session.gate.accountSwitchRequest?.identityIsUnconfirmed == false)
    }

    @Test("S18: a profile without any user ID asks before a new sign-in; its unsent changes are never taken over")
    func legacyProfileAsksFirst() async throws {
        defer { cleanUp() }
        let old = manager().store(signInResult(access: nil, userID: nil)).account
        let opened = AccountScopeTests.Opened()
        let session = session(manager(), opened: opened)
        let folder = try writeData(of: old.id, manager())
        let repository = try #require(opened.repositories.first)
        await repository.setFailure(.failingSync(.offline))
        for index in 0..<2 { try await repository.create(TaskDraft(title: "Unsent \(index)")) }

        try await renew(session, me: Answer.me(id: "user-1"))
        #expect(await eventually { session.gate.accountSwitchRequest != nil })
        let request = try #require(session.gate.accountSwitchRequest)
        #expect(request.identityIsUnconfirmed)
        #expect(request.unsentChangeCount == 2)
        // Nothing has changed yet: the old account, its token and its data are as they were.
        #expect(session.account?.id == old.id)
        #expect(try fixture.credentials.credential(.openTodoToken, for: old.id)?.value == liveToken)
        #expect(FileManager.default.fileExists(atPath: folder.database.path))

        // Cancel keeps everything.
        session.gate.cancelAccountSwitch()
        #expect(session.account?.id == old.id)
        #expect(await staysTrue { opened.repositories.count == 1 && registry.stored.current?.id == old.id })

        // Confirming takes the explicit switch: a store of its own for the new sign-in.
        try await renew(session, me: Answer.me(id: "user-1"))
        #expect(await eventually { session.gate.accountSwitchRequest != nil })
        session.gate.confirmAccountSwitch()
        #expect(await eventually { opened.repositories.count == 2 && session.account != nil })
        let new = try #require(session.account)
        #expect(new.id != old.id)
        #expect(opened.databases.last != opened.databases.first, "Never the old account's database")
        #expect(await UnsentChanges.count(in: repository) == 2, "The old outbox was not handed to the new sign-in")
        #expect(await UnsentChanges.count(in: opened.repositories[1]) == 0)
        #expect(await eventually { (try? fixture.credentials.accountsWithCredentials()) == [new.id] })
        #expect(!FileManager.default.fileExists(atPath: folder.url.path))
    }

    @Test("S18: an answer without a user ID is not confirmed as the stored user")
    func incompleteAnswerAsksFirst() async throws {
        defer { cleanUp() }
        let old = manager().store(signInResult(access: nil)).account
        let session = session(manager(), opened: AccountScopeTests.Opened())
        try await renew(session, me: Self.meWithoutID)
        #expect(await eventually { session.gate.accountSwitchRequest != nil })
        #expect(session.gate.accountSwitchRequest?.identityIsUnconfirmed == true)
        #expect(session.account?.id == old.id)
        #expect(try fixture.credentials.credential(.openTodoToken, for: old.id)?.value == liveToken)
    }

    // MARK: - S07: local data stays out of backups

    /// Records which folders were marked as excluded from backup, and whether each was
    /// there, and still empty, at that moment.
    final class BackupExclusions: Sendable {
        struct Mark: Hashable {
            var url: URL
            var existed: Bool
            var wasEmpty: Bool
        }

        struct Refused: Error {}

        private let state = Mutex<(marks: [Mark], fails: Bool)>(([], false))

        var marks: [Mark] { state.withLock { $0.marks } }

        func fail(_ fails: Bool) { state.withLock { $0.fails = fails } }

        var mark: AccountManager.ExcludeFromBackup {
            { [self] url in
                let files = FileManager.default
                let contents = (try? files.contentsOfDirectory(atPath: url.path)) ?? []
                try state.withLock { state in
                    state.marks.append(
                        Mark(url: url, existed: files.fileExists(atPath: url.path), wasEmpty: contents.isEmpty))
                    if state.fails { throw Refused() }
                }
            }
        }
    }

    @Test("S07: the whole data directory is out of the backups before an account keeps anything in it")
    func dataDirectoryIsExcludedBeforeTheFirstFile() throws {
        defer { cleanUp() }
        let exclusions = BackupExclusions()
        let manager = manager(excludeFromBackup: exclusions.mark)
        #expect(exclusions.marks.isEmpty, "Nothing to mark before there is a folder")
        #expect(!FileManager.default.fileExists(atPath: fixture.directory.path))

        let account = manager.store(signInResult(access: nil)).account
        // One mark, on the directory that holds every account's folder, made while it was empty.
        #expect(exclusions.marks == [BackupExclusions.Mark(url: fixture.directory, existed: true, wasEmpty: true)])
        // Everything of an account is inside it: database, drafts, the ledgers.
        let folder = try #require(manager.dataFolder(for: account.id))
        let inside = fixture.directory.standardizedFileURL.path + "/"
        for url in [
            folder.database, folder.quickAddDraft, folder.quickEntryDraft, folder.watchCommandLedger,
            folder.extensionCommandLedger, folder.avatars,
        ] {
            #expect(url.standardizedFileURL.path.hasPrefix(inside), "\(url.lastPathComponent)")
        }
    }

    @Test("S07: an existing install's data directory is marked again at every launch")
    func existingInstallIsMarkedAtLaunch() throws {
        defer { cleanUp() }
        // A build before the exclusion signed in and stored data.
        let earlier = manager(excludeFromBackup: { _ in })
        let account = earlier.store(signInResult(access: nil)).account
        _ = try writeData(of: account.id, earlier)

        let exclusions = BackupExclusions()
        let updated = manager(excludeFromBackup: exclusions.mark)
        #expect(updated.currentAccount?.id == account.id)
        #expect(exclusions.marks == [BackupExclusions.Mark(url: fixture.directory, existed: true, wasEmpty: false)])
        _ = manager(excludeFromBackup: exclusions.mark)
        #expect(exclusions.marks.count == 2, "Every launch, so a flag that was lost comes back")
    }

    @Test("S07: a mark that fails costs nothing else and is tried again; an unavailable store still marks")
    func failedMarkIsRetried() throws {
        defer { cleanUp() }
        let exclusions = BackupExclusions()
        exclusions.fail(true)
        let first = manager(excludeFromBackup: exclusions.mark)
        let (account, problem) = first.store(signInResult(access: nil))
        #expect(problem == nil, "The sign-in is not held up")
        #expect(first.currentAccount?.id == account.id)
        #expect(exclusions.marks.count == 1)

        exclusions.fail(false)
        registry.failLoad(true)
        let unavailable = manager(excludeFromBackup: exclusions.mark)
        #expect(!unavailable.isStoreAvailable)
        #expect(exclusions.marks.count == 2, "Marking deletes nothing, so it needs no account list")
    }

    @Test("S07: the account list is out of the backups after every write and read; a failed mark costs nothing")
    func accountListIsExcluded() throws {
        defer { cleanUp() }
        let exclusions = BackupExclusions()
        let file = fixture.directory.appendingPathComponent("accounts.json")
        let registry = FileAccountRegistry(fileURL: file, excludeFromBackup: exclusions.mark)
        #expect(try registry.load() == AccountList(), "No file yet")
        #expect(exclusions.marks.isEmpty, "Nothing to mark before there is a file")

        // Each write puts a new file in place, so each one is marked again.
        try registry.save(AccountList())
        try registry.save(AccountList())
        #expect(exclusions.marks.map(\.url) == [file, file])
        #expect(exclusions.marks.map(\.existed) == [true, true])

        // The file of a build before the exclusion is marked when it is read.
        let later = FileAccountRegistry(fileURL: file, excludeFromBackup: exclusions.mark)
        _ = try later.load()
        #expect(exclusions.marks.count == 3)

        exclusions.fail(true)
        try later.save(AccountList())
        #expect(try later.load() == AccountList(), "The list is stored and read all the same")
        #expect(exclusions.marks.count == 5)
    }

    // MARK: - The storage notice

    @Test("Storage notice: which problem the banner names")
    func storageNoticeRule() {
        func notice(
            _ problem: AccountStorageError?, available: Bool = true, account: Bool = true, unfinished: Bool = false
        ) -> StorageNotice? {
            AccountSession.storageNotice(
                problem: problem, isStoreAvailable: available, hasAccount: account, hasUnfinishedSignOut: unfinished)
        }
        #expect(notice(nil) == nil)
        #expect(notice(nil, account: false) == nil)
        #expect(notice(nil, unfinished: true) == .signOutUnfinished)
        #expect(notice(.registry) == .signInNotSaved)
        #expect(notice(.credentials(.keychain(status: -25308))) == .signInNotSaved, "A locked Keychain")
        #expect(notice(.credentials(.keychain(status: -34018))) == .signingProblem)
        #expect(notice(.registry, available: false, account: false) == .storeUnavailable)
        #expect(notice(.registry, available: false, account: true) == .signInNotSaved, "Signed in meanwhile")
        // The most pressing one wins.
        #expect(notice(.credentials(.keychain(status: -34018)), available: false, unfinished: true) == .signingProblem)
        #expect(notice(.registry, unfinished: true) == .signInNotSaved)
        #expect(notice(nil, available: false, account: false, unfinished: true) == .storeUnavailable)
    }

    @Test("Storage notice: an unavailable store says so, and Retry opens the stored account once the list reads")
    func retryReloadsTheStore() async throws {
        defer { cleanUp() }
        let old = manager().store(signInResult(access: nil)).account
        registry.failLoad(true)
        let opened = AccountScopeTests.Opened()
        let session = session(manager(), opened: opened)
        let gate = session.gate
        #expect(session.storageNotice == .storeUnavailable)
        #expect(gate.storageNotice == .storeUnavailable)
        #expect(gate.account == nil && gate.signIn != nil)

        // Still unreadable: nothing changes.
        await gate.retryStorage()
        #expect(session.storageNotice == .storeUnavailable)
        #expect(session.account == nil)

        registry.failLoad(false)
        await gate.retryStorage()
        #expect(session.storageNotice == nil)
        #expect(gate.storageNotice == nil)
        #expect(session.storageProblem == nil)
        #expect(session.account?.id == old.id)
        #expect(gate.account == old.account)
        #expect(gate.signIn == nil, "The sign-in flow closes")
        #expect(opened.accounts == [old.id])
        #expect(session.repository != nil)
        #expect(try fixture.credentials.credential(.openTodoToken, for: old.id)?.value == liveToken)
        #expect(!gate.isRetryingStorage)
    }

    @Test("Storage notice: Retry on an unavailable store brings an account back with its \"Sign in again\"")
    func retryRestoresSignInAgain() async throws {
        defer { cleanUp() }
        let first = manager()
        let old = first.store(signInResult(access: nil)).account
        first.markNeedsSignIn(old.id, because: .expired)
        registry.failLoad(true)
        let session = session(manager(), opened: AccountScopeTests.Opened())
        registry.failLoad(false)
        await session.gate.retryStorage()
        #expect(session.account?.status == .tokenRejected)
        #expect(session.gate.signInAgainReason == .tokenRejected)
        #expect(session.gate.account == old.account)
    }

    @Test("Storage notice: a sign-in during an unavailable store is kept in memory, and says it is not saved")
    func signInWhileUnavailable() async throws {
        defer { cleanUp() }
        let old = manager().store(signInResult(access: nil)).account
        registry.failLoad(true)
        let session = session(manager(), opened: AccountScopeTests.Opened())
        try await AccountScopeTests.signIn(session.gate.signIn, as: "user-2", fixture)
        #expect(session.account != nil)
        #expect(session.storageNotice == .signInNotSaved)
        #expect(session.gate.storageNotice == .signInNotSaved)
        // Retry is not offered, and reading the list now would not replace the account.
        registry.failLoad(false)
        await session.gate.retryStorage()
        await session.retryStorage()
        #expect(session.account?.account.userID == "user-2")
        #expect(registry.stored.current?.id == old.id, "The stored account is untouched")
    }

    @Test("Storage notice: a sign-out that could not delete says so; Retry deletes and clears it")
    func retryFinishesTheSignOut() async throws {
        defer { cleanUp() }
        let old = manager().store(signInResult(access: nil)).account
        let session = session(manager(), opened: AccountScopeTests.Opened())
        #expect(session.storageNotice == nil)
        fixture.credentials.setFailure(.keychain(status: -25308))
        session.gate.requestSignOut(unsentChangeCount: 0)
        session.gate.confirmSignOut()
        #expect(await eventually { !session.isInTransition })
        #expect(session.storageNotice == .signOutUnfinished)
        #expect(session.gate.storageNotice == .signOutUnfinished)

        // Still refused.
        await session.gate.retryStorage()
        #expect(session.storageNotice == .signOutUnfinished)

        fixture.credentials.setFailure(nil)
        #expect(try fixture.credentials.accountsWithCredentials() == [old.id])
        await session.gate.retryStorage()
        #expect(session.storageNotice == nil)
        #expect(session.gate.storageNotice == nil)
        #expect(try fixture.credentials.accountsWithCredentials() == [])
        #expect(registry.stored == AccountList())
    }

    @Test("Storage notice: an unfinished sign-out found at launch is named; the wait for web data alone is not")
    func noticeAtLaunch() async throws {
        defer { cleanUp() }
        let first = manager()
        let old = first.store(signInResult()).account
        first.beginSignOut(old.id)
        // Interrupted, nothing refuses: the launch deletes; only the web data takes a moment.
        let clean = session(manager(), opened: AccountScopeTests.Opened())
        #expect(clean.storageNotice == nil)

        var list = AccountList()
        list.pendingSignOuts = [PendingSignOut(id: old.id, server: liveServer)]
        try registry.save(list)
        fixture.credentials.setFailure(.keychain(status: -25308))
        let refused = session(manager(), opened: AccountScopeTests.Opened())
        #expect(refused.storageNotice == .signOutUnfinished)
        #expect(refused.account == nil)
    }

    @Test("Storage notice: a Keychain that refuses at sign-in, or a build without its entitlements")
    func noticeAtSignIn() async throws {
        defer { cleanUp() }
        let session = session(manager(), opened: AccountScopeTests.Opened())
        fixture.credentials.setFailure(.keychain(status: -25308))
        try await AccountScopeTests.signIn(session.gate.signIn, as: "user-1", fixture)
        #expect(session.storageNotice == .signInNotSaved)

        fixture.credentials.setFailure(.keychain(status: -34018))
        session.gate.onSignedIn?(signInResult(token: AccountSwitchTests.newToken, access: nil))
        #expect(session.storageNotice == .signingProblem)
        #expect(session.gate.storageNotice == .signingProblem)
        let before = fixture.presenter.calls
        await session.gate.retryStorage()
        #expect(session.storageNotice == .signingProblem, "Nothing to retry")
        #expect(fixture.presenter.calls == before)

        // A sign-in that can be saved clears it.
        fixture.credentials.setFailure(nil)
        session.gate.onSignedIn?(signInResult(access: nil))
        #expect(session.storageNotice == nil)
    }
}
