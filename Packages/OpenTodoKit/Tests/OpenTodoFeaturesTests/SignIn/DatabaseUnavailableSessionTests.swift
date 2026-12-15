import Foundation
import OpenTodoAPI
import OpenTodoCredentials
import OpenTodoModel
import OpenTodoRepository
import Testing
@testable import OpenTodoFeatures

/// Issue #28: a database that cannot be used is told apart from an empty account. The
/// account stays signed in, the session says which problem it is, Retry opens the same
/// database again, and nothing of it belongs to another account. Accounts and files are
/// invented.
@MainActor
@Suite("Account session: an unavailable database is not an empty account (issue #28)")
struct DatabaseUnavailableSessionTests {
    /// What opening an account's database does, and what was asked of it.
    final class Databases {
        /// Thrown by every try while set; `nil` opens an empty repository.
        var failure: (any Error)?
        var accounts: [AccountID] = []
        var attempts: [URL?] = []
        var repositories: [FixtureRepository] = []
        var logs: [TargetLog] = []
    }

    /// An error that does not say which problem it is.
    struct UnnamedFailure: Error {}

    static func session(_ fixture: AccountFixture, _ databases: Databases) -> AccountSession {
        AccountSession(
            manager: fixture.manager(),
            signInService: LiveSignInService(
                transport: fixture.transport, presenter: fixture.presenter, environment: testEnvironment),
            transport: PausableTransport(fixture.transport), defaultServer: liveHost,
            sync: SyncScheduler(clock: ManualSleeper().clock)
        ) { account, _, database in
            databases.accounts.append(account.id)
            databases.attempts.append(database)
            if let failure = databases.failure { throw failure }
            let repository = FixtureRepository(projects: [], tasks: [])
            let log = TargetLog()
            databases.repositories.append(repository)
            databases.logs.append(log)
            return OpenedRepository(repository: repository, sync: log.target)
        }
    }

    static func identity(_ repository: (any Repository)?) -> ObjectIdentifier? {
        repository.map { ObjectIdentifier($0 as AnyObject) }
    }

    // MARK: - Told apart from an empty account

    @Test(
        "Each kind of failure is reported; the account stays signed in and no empty repository opens",
        arguments: DatabaseProblem.allCases)
    func reported(problem: DatabaseProblem) async {
        let fixture = AccountFixture()
        let (stored, _) = fixture.manager().store(signInResult(access: nil))
        let databases = Databases()
        // Only a failed migration reports a count (``SQLiteLocalStore``).
        let failure = DatabaseUnavailable(problem, unsentChangeCount: problem == .migrationFailed ? 3 : nil)
        databases.failure = failure
        let session = Self.session(fixture, databases)

        #expect(session.databaseUnavailable == failure)
        #expect(session.gate.databaseUnavailable == failure)
        #expect(session.repository == nil)
        #expect(session.account?.id == stored.id)
        #expect(session.gate.account != nil, "Still signed in: not the sign-in screen")
        #expect(!session.sync.isAttached)
        #expect(fixture.manager().accounts.map(\.id) == [stored.id])
        #expect(databases.attempts == [fixture.manager().databaseURL(for: stored.id)])
        let counted = await session.gate.unsentChangeCount?()
        #expect(counted == (failure.unsentChangeCount ?? 0))
    }

    @Test("An empty account opens without a notice")
    func emptyAccount() {
        let fixture = AccountFixture()
        _ = fixture.manager().store(signInResult(access: nil))
        let databases = Databases()
        let session = Self.session(fixture, databases)

        #expect(session.repository != nil)
        #expect(session.databaseUnavailable == nil)
        #expect(session.gate.databaseUnavailable == nil)
        #expect(session.sync.isAttached)
    }

    @Test("An error that names no problem is an open failure, without a count")
    func unnamedFailure() {
        let fixture = AccountFixture()
        _ = fixture.manager().store(signInResult(access: nil))
        let databases = Databases()
        databases.failure = UnnamedFailure()
        let session = Self.session(fixture, databases)

        #expect(session.databaseUnavailable == DatabaseUnavailable(.openFailed))
        #expect(session.databaseUnavailable?.unsentChangeCount == nil)
        #expect(session.repository == nil)
        #expect(session.gate.account != nil)
    }

    @Test("A file that is not a database: the session reports the store's open failure and keeps every byte")
    func realFile() async throws {
        let fixture = AccountFixture()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        let manager = fixture.manager()
        let (stored, _) = manager.store(signInResult(access: nil))
        let url = try #require(manager.databaseURL(for: stored.id))
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let bytes = Data(repeating: 0x2A, count: 8_192)
        try bytes.write(to: url)

        let session = AccountSession(
            manager: manager,
            signInService: LiveSignInService(
                transport: fixture.transport, presenter: fixture.presenter, environment: testEnvironment),
            transport: PausableTransport(fixture.transport), defaultServer: liveHost,
            sync: SyncScheduler(clock: ManualSleeper().clock)
        ) { _, _, database in
            // The store the app opens (``LiveRepository/openStore(at:)``).
            if let database { _ = try LiveRepository.openStore(at: database) }
            return OpenedRepository(repository: FixtureRepository(projects: [], tasks: []))
        }

        #expect(session.databaseUnavailable == DatabaseUnavailable(.openFailed))
        await session.gate.retryDatabase()
        await session.recoverSignIn()
        #expect(session.databaseUnavailable == DatabaseUnavailable(.openFailed))
        #expect(session.repository == nil)
        #expect(try Data(contentsOf: url) == bytes, "Never deleted, replaced or reset")
        #expect(fixture.manager().accounts.map(\.id) == [stored.id])
    }

    // MARK: - Retry

    @Test("Retry opens the same account's database again; once it opens, the account starts as at launch")
    func retry() async throws {
        let fixture = AccountFixture()
        let (stored, _) = fixture.manager().store(signInResult(access: nil))
        let databases = Databases()
        databases.failure = DatabaseUnavailable(.migrationFailed, unsentChangeCount: 2)
        let session = Self.session(fixture, databases)
        var reported: [ObjectIdentifier?] = []
        session.onRepositoryChange = { repository in reported.append(Self.identity(repository)) }

        // Still unusable, now for another reason: the notice says what is wrong now.
        databases.failure = DatabaseUnavailable(.newerSchema)
        await session.gate.retryDatabase()
        #expect(session.databaseUnavailable == DatabaseUnavailable(.newerSchema))
        #expect(session.gate.databaseUnavailable == DatabaseUnavailable(.newerSchema))
        #expect(session.repository == nil)
        #expect(reported.isEmpty)
        #expect(!session.gate.isRetryingDatabase)

        // The cause is gone.
        databases.failure = nil
        await session.gate.retryDatabase()
        let repository = try #require(databases.repositories.first)
        let log = try #require(databases.logs.first)
        #expect(session.databaseUnavailable == nil)
        #expect(session.gate.databaseUnavailable == nil)
        #expect(Self.identity(session.repository) == ObjectIdentifier(repository))
        #expect(reported == [ObjectIdentifier(repository)])
        #expect(session.quickAddDraftStore != nil)
        #expect(session.sync.isAttached)
        try await waitUntil { log.triggers == [.launch] }

        // Every try was for the signed-in account's own database.
        let url = fixture.manager().databaseURL(for: stored.id)
        #expect(databases.attempts == [url, url, url])
        #expect(Set(databases.accounts) == [stored.id])

        // Nothing is left to retry: the open database is not opened again.
        await session.gate.retryDatabase()
        session.retryDatabase()
        #expect(databases.attempts.count == 3)
        #expect(databases.repositories.count == 1)
    }

    @Test("Coming back to the app tries the database again (recoverSignIn)")
    func recover() async {
        let fixture = AccountFixture()
        _ = fixture.manager().store(signInResult(access: nil))
        let databases = Databases()
        databases.failure = DatabaseUnavailable(.openFailed)
        let session = Self.session(fixture, databases)

        await session.recoverSignIn()
        #expect(databases.attempts.count == 2)
        #expect(session.databaseUnavailable == DatabaseUnavailable(.openFailed))

        databases.failure = nil
        await session.recoverSignIn()
        #expect(databases.attempts.count == 3)
        #expect(session.databaseUnavailable == nil)
        #expect(session.repository != nil)

        await session.recoverSignIn()
        #expect(databases.attempts.count == 3, "An open database is left alone")
    }

    @Test("The gate's Retry does nothing without a notice")
    func retryWithoutNotice() async {
        let fixture = AccountFixture()
        _ = fixture.manager().store(signInResult(access: nil))
        let databases = Databases()
        let session = Self.session(fixture, databases)
        var retries = 0
        session.gate.onRetryDatabase = { retries += 1 }

        await session.gate.retryDatabase()
        #expect(retries == 0)

        session.gate.databaseUnavailable = DatabaseUnavailable(.openFailed)
        await session.gate.retryDatabase()
        #expect(retries == 1)
        #expect(!session.gate.isRetryingDatabase)
    }

    @Test("Signing in again as the same account tries its database again, without reporting a sign-out")
    func signInAgain() async throws {
        let fixture = AccountFixture()
        let (stored, _) = fixture.manager().store(signInResult(access: nil))
        let databases = Databases()
        databases.failure = DatabaseUnavailable(.openFailed)
        let session = Self.session(fixture, databases)
        var reported: [ObjectIdentifier?] = []
        session.onRepositoryChange = { repository in reported.append(Self.identity(repository)) }

        session.gate.markNeedsSignIn(.tokenRejected)
        await session.gate.signInAgain()
        try await AccountScopeTests.signIn(session.gate.signIn, as: "user-1", fixture)
        #expect(await eventually { databases.attempts.count == 2 })
        #expect(session.databaseUnavailable == DatabaseUnavailable(.openFailed))
        #expect(reported.isEmpty, "Nobody signed out")

        databases.failure = nil
        await session.gate.retryDatabase()
        let repository = try #require(databases.repositories.first)
        #expect(reported == [ObjectIdentifier(repository)])
        #expect(Set(databases.accounts) == [stored.id])
    }

    // MARK: - Sign-out

    @Test("The sign-out question never says that nothing is lost while the database cannot be read")
    func signOutQuestion() {
        typealias Question = SignInGateModel.SignOutRequest
        let fixture = AccountFixture()
        _ = fixture.manager().store(signInResult(access: nil))
        let databases = Databases()
        databases.failure = DatabaseUnavailable(.openFailed)
        let session = Self.session(fixture, databases)

        // Not counted: unknown, and a warning. The caller's 0 comes from no repository.
        session.gate.requestSignOut(unsentChangeCount: 0)
        #expect(session.gate.signOutRequest == Question(unsentChangeCount: 0, unsentChangesAreUnknown: true))
        #expect(session.gate.signOutRequest?.warnsAboutUnsentChanges == true)
        session.gate.cancelSignOut()
        #expect(session.account != nil)

        // Counted by the database itself: that number.
        databases.failure = DatabaseUnavailable(.migrationFailed, unsentChangeCount: 4)
        session.retryDatabase()
        #expect(session.gate.signOutQuestion(unsentChangeCount: 0) == Question(unsentChangeCount: 4))
        databases.failure = DatabaseUnavailable(.migrationFailed, unsentChangeCount: 0)
        session.retryDatabase()
        #expect(session.gate.signOutQuestion(unsentChangeCount: 9) == Question(unsentChangeCount: 0))
        #expect(!session.gate.signOutQuestion(unsentChangeCount: 9).warnsAboutUnsentChanges)

        // An open database: the repository's count, as before.
        databases.failure = nil
        session.retryDatabase()
        #expect(session.gate.signOutQuestion(unsentChangeCount: 2) == Question(unsentChangeCount: 2))
        #expect(!Question(unsentChangeCount: 0).warnsAboutUnsentChanges)
    }

    @Test("Switching accounts warns about uncounted edits when the current database cannot open")
    func switchWithUnreadableDatabase() async throws {
        let fixture = AccountFixture()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        let (stored, _) = fixture.manager().store(signInResult(access: nil))
        let databases = Databases()
        databases.failure = DatabaseUnavailable(.openFailed)
        let session = Self.session(fixture, databases)
        session.gate.markNeedsSignIn(.tokenRejected)
        await session.gate.signInAgain()
        try await AccountScopeTests.signIn(session.gate.signIn, as: "user-2", fixture)
        #expect(await eventually { session.gate.accountSwitchRequest != nil })
        let request = try #require(session.gate.accountSwitchRequest)
        #expect(request.unsentChangesAreUnknown)
        #expect(request.warnsAboutUnsentChanges)
        session.gate.cancelAccountSwitch()
        #expect(session.account?.id == stored.id)
        #expect(session.databaseUnavailable == DatabaseUnavailable(.openFailed))
    }

    // MARK: - Account isolation

    @Test("Account isolation: the notice, its count and its Retry belong to one account's database")
    func isolation() async throws {
        let fixture = AccountFixture()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        let (first, _) = fixture.manager().store(signInResult(access: nil))
        let firstURL = fixture.manager().databaseURL(for: first.id)
        let databases = Databases()
        databases.failure = DatabaseUnavailable(.migrationFailed, unsentChangeCount: 5)
        let session = Self.session(fixture, databases)
        var reported: [ObjectIdentifier?] = []
        session.onRepositoryChange = { repository in reported.append(Self.identity(repository)) }
        await session.gate.retryDatabase()
        #expect(databases.attempts == [firstURL, firstURL])
        #expect(reported.isEmpty)

        // The first account signs out, asked with its own count; its notice goes with it,
        // and what followed the account outside the windows is told that it is gone.
        session.gate.requestSignOut(unsentChangeCount: 0)
        #expect(session.gate.signOutRequest?.unsentChangeCount == 5)
        session.gate.confirmSignOut()
        #expect(session.databaseUnavailable == nil)
        #expect(session.gate.databaseUnavailable == nil)
        #expect(reported == [nil])
        session.retryDatabase()
        await session.gate.retryDatabase()
        #expect(databases.attempts.count == 2, "Signed out: nothing to retry")

        // Another user signs in. Their database fails on its own, with its own notice.
        databases.failure = DatabaseUnavailable(.newerSchema)
        try await AccountScopeTests.signIn(session.gate.signIn, as: "user-2", fixture)
        #expect(await eventually { session.databaseUnavailable != nil })
        let second = try #require(session.account)
        let secondURL = fixture.manager().databaseURL(for: second.id)
        #expect(second.id != first.id)
        #expect(secondURL != firstURL)
        #expect(session.databaseUnavailable == DatabaseUnavailable(.newerSchema), "Not the first account's count")
        #expect(session.gate.signOutQuestion(unsentChangeCount: 0).unsentChangesAreUnknown)
        #expect(databases.attempts.last == secondURL)

        // Retry opens the second account's database, and only that one.
        databases.failure = nil
        let before = databases.attempts.count
        await session.gate.retryDatabase()
        #expect(session.repository != nil)
        #expect(session.databaseUnavailable == nil)
        #expect(Array(databases.attempts.dropFirst(before)) == [secondURL])
        #expect(databases.accounts.last == second.id)
        let counted = await session.gate.unsentChangeCount?()
        #expect(counted == 0, "The open repository's count, not a notice's")
    }
}
