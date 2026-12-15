import Foundation
import OpenTodoAPI
import OpenTodoCredentials
import OpenTodoModel
import OpenTodoRepository
import Testing
@testable import OpenTodoFeatures

/// Issue #123: what belongs to an account follows it. App Intents follow the account's
/// repository across sign-in, sign-out and an account switch; the Quick Add draft and the
/// Watch command ledger live in the account's data folder and go with it at sign-out.
@MainActor
@Suite("Account scope (issue #123)")
struct AccountScopeTests {
    final class Opened {
        var accounts: [AccountID] = []
        var databases: [URL?] = []
        var repositories: [FixtureRepository] = []
    }

    static func session(_ fixture: AccountFixture, opened: Opened) -> AccountSession {
        AccountSession(
            manager: fixture.manager(),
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

    /// Runs `flow` to the end on a tunnel-only server, with `/api/v1/me` answering `userID`.
    static func signIn(_ flow: SignInModel?, as userID: String, _ fixture: AccountFixture) async throws {
        fixture.transport.on("/api/v1/health", Answer.health())
        fixture.transport.on("/api/v1/me", Answer.me(id: userID))
        let flow = try #require(flow)
        await flow.submitServer()
        flow.apiToken = liveToken
        await flow.submitAPIToken()
        flow.finish()
    }

    static func draft(_ title: String) -> QuickAddDraft {
        QuickAddDraft(context: .inbox, title: title)
    }

    static func identity(_ repository: (any Repository)?) -> ObjectIdentifier? {
        repository.map { ObjectIdentifier($0 as AnyObject) }
    }

    // MARK: - Following the account's repository

    @Test("The followed repository: the app's latest report wins, nil included; a window's only before any")
    func followedRepository() {
        let window = FixtureRepository(projects: [], tasks: [])
        let first = FixtureRepository(projects: [], tasks: [])
        let second = FixtureRepository(projects: [], tasks: [])
        var target = FollowedRepository()
        #expect(target.repository == nil)
        #expect(!target.isFollowingApp)

        target.registerWindow(window)
        target.registerWindow(first)
        #expect(Self.identity(target.repository) == ObjectIdentifier(window), "Previews: the first window's")

        target.follow(first)
        #expect(Self.identity(target.repository) == ObjectIdentifier(first))
        target.follow(nil)
        #expect(target.repository == nil, "Signed out: no window's repository takes in a task")
        #expect(target.isFollowingApp)
        target.follow(second)
        #expect(Self.identity(target.repository) == ObjectIdentifier(second), "Not first wins")
    }

    @Test("Sign-out, sign-in as another user and an account switch are each reported, in order")
    func repositoryChanges() async throws {
        let fixture = AccountFixture()
        _ = fixture.manager().store(signInResult(access: nil))
        let opened = Opened()
        let session = Self.session(fixture, opened: opened)
        var target = FollowedRepository()
        target.follow(session.repository)
        var reported: [ObjectIdentifier?] = []
        session.onRepositoryChange = { repository in
            target.follow(repository)
            reported.append(Self.identity(repository))
        }
        let first = try #require(opened.repositories.first)
        #expect(Self.identity(target.repository) == ObjectIdentifier(first))

        // A new token for the same account keeps its repository: nothing to report.
        session.gate.markNeedsSignIn(.tokenRejected)
        await session.gate.signInAgain()
        try await Self.signIn(session.gate.signIn, as: "user-1", fixture)
        #expect(reported.isEmpty)
        #expect(opened.repositories.count == 1)

        session.gate.requestSignOut(unsentChangeCount: 0)
        session.gate.confirmSignOut()
        #expect(reported == [nil])
        #expect(target.repository == nil)

        try await Self.signIn(session.gate.signIn, as: "user-2", fixture)
        // finish() may return before the new repository opens. Capture it only after publication.
        try #require(await eventually { reported.count == 2 })
        try #require(opened.repositories.count == 2)
        let second = opened.repositories[1]
        #expect(reported == [nil, ObjectIdentifier(second)])
        #expect(Self.identity(target.repository) == ObjectIdentifier(second))

        // The token flow finished with another user's token: after the warning, another
        // account replaces this one (D7, issue #154).
        session.gate.markNeedsSignIn(.tokenRejected)
        await session.gate.signInAgain()
        try await Self.signIn(session.gate.signIn, as: "user-3", fixture)
        #expect(await eventually { session.gate.accountSwitchRequest != nil })
        session.gate.confirmAccountSwitch()
        #expect(await eventually { opened.repositories.count == 3 })
        let third = try #require(opened.repositories.last)
        #expect(third !== second)
        #expect(await eventually { reported.count == 4 })
        #expect(reported == [nil, ObjectIdentifier(second), nil, ObjectIdentifier(third)])
        #expect(Self.identity(target.repository) == ObjectIdentifier(third))
        #expect(Set(opened.accounts).count == 3)
        #expect(fixture.manager().accounts.map(\.id) == [opened.accounts[2]])
    }

    @Test("A first sign-in after a signed-out launch is followed at once, without a relaunch")
    func firstSignInAfterLaunch() async throws {
        let fixture = AccountFixture()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        let opened = Opened()
        let session = Self.session(fixture, opened: opened)
        #expect(session.repository == nil)
        #expect(session.quickAddDraftStore == nil)
        #expect(session.quickEntryDraftStore == nil)

        // What the app does at launch (`AppAccounts.connect()`): report the state once, then
        // follow every change. A window's placeholder repository never takes in a task.
        var target = FollowedRepository()
        target.follow(session.repository)
        var reported: [ObjectIdentifier?] = []
        var storesAtReport: [Bool] = []
        session.onRepositoryChange = { repository in
            target.follow(repository)
            reported.append(Self.identity(repository))
            storesAtReport.append(session.quickAddDraftStore != nil && session.quickEntryDraftStore != nil)
        }
        target.registerWindow(FixtureRepository(projects: [], tasks: []))
        #expect(target.repository == nil, "Signed out at launch: no window's repository takes in a task")

        try await Self.signIn(session.gate.signIn, as: "user-1", fixture)
        let repository = try #require(opened.repositories.first)
        #expect(reported == [ObjectIdentifier(repository)])
        #expect(Self.identity(target.repository) == ObjectIdentifier(repository))
        #expect(storesAtReport == [true], "Both drafts are the new account's when the change is reported")
        let folder = try #require(session.dataFolder)
        #expect(opened.databases == [folder.database])
    }

    // MARK: - The Quick Add draft

    @Test("Each account has its own draft file in its data folder")
    func draftPerAccount() async throws {
        let fixture = AccountFixture()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        let first = fixture.manager().store(signInResult(access: nil)).account.id
        let opened = Opened()
        let session = Self.session(fixture, opened: opened)
        let folder = try #require(session.dataFolder)
        #expect(folder == fixture.manager().dataFolder(for: first))
        #expect(opened.databases == [folder.database])
        #expect(folder.quickAddDraft.path.hasPrefix(folder.url.path))
        let store = try #require(session.quickAddDraftStore)
        store.save(Self.draft("First account's draft"))
        #expect(FileQuickAddDraftStore(url: folder.quickAddDraft).load()?.title == "First account's draft")

        // Another account (the token flow finished with another user's token, confirmed).
        session.gate.markNeedsSignIn(.tokenRejected)
        await session.gate.signInAgain()
        try await Self.signIn(session.gate.signIn, as: "user-2", fixture)
        #expect(await eventually { session.gate.accountSwitchRequest != nil })
        session.gate.confirmAccountSwitch()
        #expect(store.isClosed)
        #expect(store.load() == nil)
        store.save(Self.draft("Written by a window still open on the first account"))
        #expect(await eventually { session.dataFolder != nil })
        let other = try #require(session.dataFolder)
        #expect(other != folder)
        let otherStore = try #require(session.quickAddDraftStore)
        #expect(otherStore.load() == nil, "The other account never sees the first one's draft")
        // The replaced account's folder went with it (issue #154), and the closed store
        // wrote nothing back.
        #expect(!FileManager.default.fileExists(atPath: folder.url.path))
    }

    @Test("Sign-out deletes the draft and the Watch command ledger with the account's data")
    func signOutWipes() async throws {
        let fixture = AccountFixture()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        _ = fixture.manager().store(signInResult(access: nil))
        let session = Self.session(fixture, opened: Opened())
        let folder = try #require(session.dataFolder)
        let store = try #require(session.quickAddDraftStore)
        store.save(Self.draft("Typed before signing out"))
        // What PhoneWatchBridge writes through FileWatchBridgeStorage.
        try FileManager.default.createDirectory(
            at: folder.watchCommandLedger.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(#"{"entries":[]}"#.utf8).write(to: folder.watchCommandLedger)
        #expect(folder.watchCommandLedger.path.hasPrefix(folder.url.path))

        session.gate.requestSignOut(unsentChangeCount: 0)
        session.gate.confirmSignOut()
        #expect(session.dataFolder == nil)
        #expect(session.quickAddDraftStore == nil)
        #expect(store.isClosed)
        // A Quick Add still on screen can't write the draft back.
        store.save(Self.draft("Too late"))
        let files = FileManager.default
        #expect(await eventually { !files.fileExists(atPath: folder.url.path) })
        #expect(!files.fileExists(atPath: folder.quickAddDraft.path))
        #expect(!files.fileExists(atPath: folder.watchCommandLedger.path))
        store.save(Self.draft("Even later"))
        #expect(!files.fileExists(atPath: folder.url.path), "The closed store recreates nothing")

        // The next account starts without a draft.
        try await Self.signIn(session.gate.signIn, as: "user-2", fixture)
        #expect(session.quickAddDraftStore?.load() == nil)
    }

    @Test("Quick Entry's draft is the account's: a file of its own, deleted at sign-out, never another account's")
    func quickEntryDraft() async throws {
        let fixture = AccountFixture()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        _ = fixture.manager().store(signInResult(access: nil))
        let session = Self.session(fixture, opened: Opened())
        let folder = try #require(session.dataFolder)
        #expect(folder.quickEntryDraft.path.hasPrefix(folder.url.path))
        #expect(folder.quickEntryDraft != folder.quickAddDraft)
        let windows = try #require(session.quickAddDraftStore)
        let quickEntry = try #require(session.quickEntryDraftStore)
        #expect(quickEntry !== windows)

        quickEntry.save(Self.draft("Typed in Quick Entry"))
        windows.save(Self.draft("Typed in a window"))
        #expect(FileQuickAddDraftStore(url: folder.quickEntryDraft).load()?.title == "Typed in Quick Entry")
        #expect(FileQuickAddDraftStore(url: folder.quickAddDraft).load()?.title == "Typed in a window")
        windows.save(nil)
        #expect(quickEntry.load()?.title == "Typed in Quick Entry", "Each keeps its own draft")

        // A file the Mac kept outside any account goes to the open account.
        let legacy = fixture.directory.appendingPathComponent("Legacy/quick-entry-draft.json")
        try FileManager.default.createDirectory(
            at: legacy.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: legacy)
        AccountDataFolder.adoptUnscopedFile(at: legacy, as: session.dataFolder?.quickEntryDraft)
        #expect(!FileManager.default.fileExists(atPath: legacy.path))
        #expect(quickEntry.load()?.title == "Typed in Quick Entry", "The account's own draft wins")

        session.gate.requestSignOut(unsentChangeCount: 0)
        session.gate.confirmSignOut()
        #expect(session.quickEntryDraftStore == nil)
        #expect(quickEntry.isClosed)
        #expect(quickEntry.load() == nil)
        // A Quick Entry panel still open on the old account writes nothing back.
        quickEntry.save(Self.draft("Too late"))
        let files = FileManager.default
        #expect(await eventually { !files.fileExists(atPath: folder.url.path) })
        #expect(!files.fileExists(atPath: folder.quickEntryDraft.path))

        try await Self.signIn(session.gate.signIn, as: "user-2", fixture)
        let next = try #require(session.quickEntryDraftStore)
        #expect(next !== quickEntry)
        #expect(next.load() == nil, "The next account starts without the old Quick Entry draft")
    }

    @Test("Quick Entry's coalesced draft follows the account: written on flush, dropped with a closed account")
    func quickEntryCoalescedDraft() async throws {
        let fixture = AccountFixture()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        _ = fixture.manager().store(signInResult(access: nil))
        let session = Self.session(fixture, opened: Opened())
        let folder = try #require(session.dataFolder)
        let file = FileQuickAddDraftStore(url: folder.quickEntryDraft)

        // What the app does (`AppAccounts`): the panel's draft follows every change, in memory
        // while signed out.
        let slot = QuickAddDraftSlot(try #require(session.quickEntryDraftStore), delay: .seconds(60))
        session.onRepositoryChange = { _ in
            slot.use(session.quickEntryDraftStore ?? InMemoryQuickAddDraftStore())
        }
        let first = slot.store
        for title in ["W", "Wa", "Wat", "Water"] {
            first.save(Self.draft(title))
        }
        #expect(file.load() == nil, "Not written on every keystroke")
        slot.flush()
        #expect(file.load()?.title == "Water", "Written when the app leaves the foreground or quits")

        // Unwritten text at sign-out never reaches the deleted folder or the next account.
        first.save(Self.draft("Water the tomatoes"))
        session.gate.requestSignOut(unsentChangeCount: 0)
        session.gate.confirmSignOut()
        #expect(slot.store !== first)
        first.save(Self.draft("Typed into a panel still open on the old account"))
        first.flush()
        let files = FileManager.default
        #expect(await eventually { !files.fileExists(atPath: folder.url.path) })
        #expect(!files.fileExists(atPath: folder.quickEntryDraft.path), "The closed store recreates nothing")

        try await Self.signIn(session.gate.signIn, as: "user-2", fixture)
        let next = try #require(session.quickEntryDraftStore)
        #expect(slot.store.base === next)
        #expect(slot.store.load() == nil, "The next account starts without the old Quick Entry draft")

        // An account switch: the replaced account's unwritten text is dropped with it.
        let nextFolder = try #require(session.dataFolder)
        slot.store.save(Self.draft("Typed on the second account"))
        session.gate.markNeedsSignIn(.tokenRejected)
        await session.gate.signInAgain()
        try await Self.signIn(session.gate.signIn, as: "user-3", fixture)
        #expect(await eventually { session.gate.accountSwitchRequest != nil })
        session.gate.confirmAccountSwitch()
        #expect(await eventually { session.quickEntryDraftStore != nil })
        #expect(await eventually { !files.fileExists(atPath: nextFolder.url.path) })
        #expect(slot.store.base === session.quickEntryDraftStore)
        #expect(slot.store.load() == nil, "The new account never sees the replaced one's draft")
    }

    @Test("Data folders of accounts not in the list are deleted at launch, unless the list can't be read")
    func orphanedFolders() throws {
        let fixture = AccountFixture()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        let kept = fixture.manager().store(signInResult(access: nil)).account.id
        let files = FileManager.default
        let keptFolder = try #require(fixture.manager().dataFolder(for: kept))
        let orphan = AccountDataFolder(url: fixture.directory.appendingPathComponent("left-behind", isDirectory: true))
        for url in [keptFolder.quickAddDraft, orphan.watchCommandLedger] {
            try files.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("{}".utf8).write(to: url)
        }

        let unreadable = UnreadableRegistry()
        _ = AccountManager(
            registry: unreadable, credentials: fixture.credentials, presenter: fixture.presenter,
            transport: fixture.transport, environment: testEnvironment, dataDirectory: fixture.directory)
        #expect(files.fileExists(atPath: orphan.url.path), "An unreadable list costs no data")
        #expect(files.fileExists(atPath: keptFolder.quickAddDraft.path))

        _ = fixture.manager()
        #expect(!files.fileExists(atPath: orphan.url.path))
        #expect(files.fileExists(atPath: keptFolder.quickAddDraft.path))
    }

    @Test("Files kept outside any account before #123 go to the open account, or away")
    func unscopedFiles() throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent("unscoped-\(UUID().uuidString)", isDirectory: true)
        defer { try? files.removeItem(at: root) }
        let account = AccountDataFolder(url: root.appendingPathComponent("Accounts/a", isDirectory: true))
        let legacy = root.appendingPathComponent("QuickAdd/draft.json")
        func writeLegacy(_ text: String) throws {
            try files.createDirectory(at: legacy.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: legacy)
        }

        AccountDataFolder.adoptUnscopedFile(at: legacy, as: account.quickAddDraft)
        #expect(!files.fileExists(atPath: account.quickAddDraft.path), "Nothing to move")

        try writeLegacy("old draft")
        AccountDataFolder.adoptUnscopedFile(at: legacy, as: account.quickAddDraft)
        #expect(!files.fileExists(atPath: legacy.path))
        #expect(try String(contentsOf: account.quickAddDraft, encoding: .utf8) == "old draft")

        try writeLegacy("older draft")
        AccountDataFolder.adoptUnscopedFile(at: legacy, as: account.quickAddDraft)
        #expect(!files.fileExists(atPath: legacy.path))
        #expect(try String(contentsOf: account.quickAddDraft, encoding: .utf8) == "old draft", "The account's own wins")

        try writeLegacy("signed out")
        AccountDataFolder.adoptUnscopedFile(at: legacy, as: nil)
        #expect(!files.fileExists(atPath: legacy.path))
    }

    // MARK: - Sign in again after access denied

    @Test("Access denies the re-login: the error stays; another account runs a fresh session")
    func accessDeniedThenAnotherAccount() async throws {
        let newAccess = accessJWT(exp: 1_765_200_000)
        let fixture = AccountFixture(presenter: ScriptedPresenter(.token(Secret(newAccess))))
        let id = fixture.manager().store(signInResult()).account.id
        fixture.manager().markNeedsSignIn(id, because: .accessExpired)
        let transport = PausableTransport(fixture.transport)
        let session = AccountSession(
            manager: fixture.manager(),
            signInService: LiveSignInService(
                transport: fixture.transport, presenter: fixture.presenter, environment: testEnvironment),
            transport: transport, defaultServer: liveHost
        ) { _, _, _ in OpenedRepository(repository: FixtureRepository(projects: [], tasks: [])) }
        #expect(session.gate.signInAgainReason == .accessExpired)

        fixture.transport.on("/api/v1/me", Answer.accessDenied, Answer.me())
        await session.gate.signInAgain()
        #expect(session.gate.signInAgainError == .accessDenied(cfRay: nil))
        #expect(session.gate.signInAgainReason == .accessExpired, "Still signed out of Access")
        #expect(session.gate.signIn == nil, "No sheet over the content")
        #expect(transport.pauseReason == .accessExpired)

        await session.gate.recoverSignInAgain(.signInWithAnotherAccount)
        #expect(
            fixture.presenter.calls == [
                .logIn(liveServer, freshSession: false), .logIn(liveServer, freshSession: true),
            ])
        #expect(session.gate.signInAgainError == nil)
        #expect(session.gate.signInAgainReason == nil)
        #expect(transport.pauseReason == nil)
        #expect(try fixture.credentials.credential(.accessToken, for: id)?.value == newAccess)
        #expect(try fixture.credentials.credential(.openTodoToken, for: id)?.value == liveToken)
    }

    @Test("The re-login's check follows no redirect: no credential goes to another host")
    func reloginFollowsNoRedirect() async throws {
        let fixture = AccountFixture(presenter: ScriptedPresenter(.token(Secret(accessJWT(exp: 1_765_200_000)))))
        fixture.transport.on(
            "/api/v1/me",
            { request in
                HTTPResponse(
                    statusCode: 302, headers: ["location": "https://elsewhere.example.test/api/v1/me"],
                    body: Data(), url: request.url)
            })
        let manager = fixture.manager()
        let id = manager.store(signInResult()).account.id
        manager.markNeedsSignIn(id, because: .accessExpired)
        await #expect(throws: AppError.self) { try await manager.reauthenticateAccess(id, freshSession: true) }
        #expect(fixture.transport.requests.count == 1)
        #expect(fixture.transport.requests.allSatisfy { $0.url.host == liveHost })
        #expect(manager.currentAccount?.status == .accessExpired)
        #expect(fixture.presenter.calls == [.logIn(liveServer, freshSession: true)])
    }

    @Test("The re-login error's actions: retry and sign in run it again, the others hide the error")
    func recoveries() async {
        let gate = SignInAgainGateTests.gate(reason: .accessExpired)
        var fresh: [Bool] = []
        gate.onSignInAgain = { (freshSession: Bool) async throws(AppError) -> Bool in
            fresh.append(freshSession)
            throw .accessDenied()
        }
        await gate.signInAgain()
        await gate.recoverSignInAgain(.retry)
        await gate.recoverSignInAgain(.signIn)
        await gate.recoverSignInAgain(.signInWithAnotherAccount)
        await gate.signInWithAnotherAccount()
        #expect(fresh == [false, false, false, true, true])
        #expect(gate.signInAgainError == .accessDenied())
        await gate.recoverSignInAgain(.pasteTokenAgain)
        #expect(gate.signInAgainError == nil)
        #expect(gate.signInAgainReason == .accessExpired)
        #expect(fresh.count == 5)
    }

    // MARK: - One "Sign in again"

    @Test("Lists leave errors that need a sign-in to the gate's banner")
    func statusBannerLeavesSignIn() {
        for error in [AppError.accessExpired, .accessGate, .expired, .unauthorized, .insufficientScope] {
            #expect(StatusBanner.needsAttention(error).leavingSignInToGate == nil)
            #expect(
                StatusBanner.notSynced(failedChanges: 2, error: error).leavingSignInToGate
                    == .notSynced(failedChanges: 2, error: nil))
        }
        let kept: [StatusBanner] = [
            .needsAttention(.accessDenied()), .needsAttention(.contract()),
            .notSynced(failedChanges: 1, error: .server(statusCode: 503)), .notSynced(failedChanges: 1, error: nil),
            .offline(lastSyncedAt: nil, pendingChanges: 1), .serverUnreachable(lastSyncedAt: nil, pendingChanges: 0),
        ]
        for banner in kept { #expect(banner.leavingSignInToGate == banner) }
    }

    @Test("An ended Access session from sync shows no second Sign in again above the lists")
    func statusModelBanner() async throws {
        let repository = FixtureRepository(projects: [], tasks: [])
        let status = StatusModel(repository: repository)
        let run = Task { await status.run() }
        defer { run.cancel() }
        await repository.setFailure(.failingSync(.accessExpired))
        try await repository.create(TaskDraft(title: "Kept while signed out of Access"))
        #expect(await eventually { status.status?.failedChangeCount == 1 })
        #expect(status.banner == .notSynced(failedChanges: 1, error: nil))
    }
}

/// An account list that can't be read (a damaged file).
private struct UnreadableRegistry: AccountRegistry {
    struct Damaged: Error {}

    func load() throws -> AccountList { throw Damaged() }
    func save(_ list: AccountList) throws { throw Damaged() }
}
