import Foundation
import Observation
import OpenTodoAPI
import OpenTodoCredentials
import OpenTodoModel
import OpenTodoRepository

/// A repository opened for an account, with where its sync triggers go.
public struct OpenedRepository: Sendable {
    public var repository: any Repository
    /// The repository's sync engine, for the session's ``SyncScheduler``; `nil` for a
    /// repository that does not sync (tests).
    public var sync: SyncTarget?
    /// The account's live-updates stream, for the session's ``LiveUpdates``; `nil` when
    /// there is none (tests).
    public var live: LiveUpdatesSource?
    /// The account's OpenTodo user ID as the repository knows it now: the one it was opened
    /// with, or the one it learned from the server while the credentials worked (issue
    /// #159). The session records it with the account (``AccountManager/confirmIdentity(of:userID:)``),
    /// so a profile stored without one can prove who it is at its next sign-in (security
    /// review S18). `nil` when the repository learns none (tests).
    public var userID: (@Sendable () -> String?)?

    public init(
        repository: any Repository, sync: SyncTarget? = nil, live: LiveUpdatesSource? = nil,
        userID: (@Sendable () -> String?)? = nil
    ) {
        self.repository = repository
        self.sync = sync
        self.live = live
        self.userID = userID
    }

    /// Opens the account's ``LiveRepository`` on its SQLite store, with its live-updates
    /// stream through the same client. `userID` is the account's ID on the server
    /// (``SignedInAccount/userID``), for its assignments (issue #159); `nil` when unknown.
    public static func live(databaseAt url: URL, client: OpenTodoClient, userID: String? = nil) throws
        -> OpenedRepository
    {
        let repository = try LiveRepository.open(
            databaseAt: url, client: client, userID: userID.flatMap { $0.isEmpty ? nil : UserID($0) })
        return OpenedRepository(
            repository: repository, sync: .live(repository),
            live: .live(client: client, engine: repository.syncEngine),
            userID: { repository.userID?.rawValue })
    }
}

/// The live app's account wiring (WP-21): the stored account, its repository, the
/// sign-in gate and what connects them.
///
/// - **Launch:** with a stored account, its ``LiveRepository`` is opened with the stored
///   credentials and sync starts (``sync``: `.launch`, then the foreground, network and poll
///   triggers); without one, the gate shows the sign-in flow on the live ``SignInService``.
/// - **Sign-in:** the result is stored (``AccountManager/store(_:)``) and the repository
///   opened. A new token for the same account keeps its repository and resends what failed.
///   "The same account" needs the same confirmed OpenTodo user ID on both sides (security
///   review S18); the ID a repository learned from the server is recorded with its account
///   as soon as the session sees it.
/// - **Live updates:** while the repository is open, ``live`` keeps its live-updates
///   stream (``LiveUpdates``); the app says when it wants it (``LiveUpdates/setEnabled(_:)``).
///   Sign-out and an account switch close the stream with the repository.
/// - **Credential stopped working:** the repository's status reports an error that needs
///   a sign-in (an `accessExpired` from sync, for example). The account is marked, the
///   transport is paused (no request leaves the device; sync and background work stop),
///   the sync triggers and the 30 s poll pause (``SyncScheduler/setPaused(_:)``, issue
///   #139), the live-updates stream closes, and the gate shows "Sign in again". Drafts
///   and the outbox stay.
/// - **Signed in again:** the transport and the triggers resume and the failed changes
///   are sent again (`retryFailed()`).
/// - **Another account** (issue #154, D7: one account per device): when the token flow of
///   "Sign in again" returns another OpenTodo user, or one that nothing confirms to be the
///   same (``SignInGateModel/AccountSwitchRequest/identityIsUnconfirmed``), the gate asks first, with the old
///   account's unsent changes (``UnsentChanges``). After the user confirms, the old account
///   is signed out as below (its credentials, Access web data and data folder deleted, its
///   notifications and Watch link following ``onRepositoryChange``), then the new one is
///   stored and opened. Cancelling changes nothing.
/// - **Sign-out** (after the gate's warning about unsent changes): the sign-out is put on
///   record first (``AccountManager/beginSignOut(_:)``, written before the gate's
///   confirmation returns), sync stops (no more triggers, the engine's scheduled runs
///   cancelled), the repository is closed, and the account's credentials, Access web data
///   and local data are deleted. The local data is the account's ``AccountDataFolder``: the
///   database, the Quick Add draft, the Mac's Quick Entry draft and the iPhone's ledger of
///   Watch commands. What could not be deleted is tried again at the next launch and before
///   the next account is stored (security review S02).
/// - **One transition at a time:** a sign-in that finishes while a sign-out's deletion
///   still runs waits for it, so the deletion can never reach the new account.
/// - **Unavailable account store** (security review S03): when the account list could not
///   be read at launch, no account is shown and ``storageProblem`` says so from the start.
///   It is read again without the user (``recoverSignIn()``: the app calls it when it
///   becomes active and when the device is unlocked), and once more before a sign-in is
///   stored; the stored account then opens as at launch (issue #387).
/// - **Unreadable Keychain** (issue #387): the account stays signed in and active, its
///   clients send nothing, and ``storageNotice`` says so until the credentials can be read
///   (``recoverSignIn()``, the notice's Retry, or the next request by itself).
/// - **Stored "token rejected"**: checked once per launch with the server
///   (``AccountManager/recheckRejectedToken(_:)``); a token that works ends "Sign in again".
/// - **Unavailable database** (issue #28): when the account's database cannot be opened or
///   migrated, or was written by a newer version of the app, the account stays signed in,
///   ``repository`` stays `nil` and ``databaseUnavailable`` says which it is, with the
///   unsent changes where they could be counted. That is never an empty account: the
///   database is left as it is, and nothing is deleted, replaced or reset. It is opened
///   again by the notice's Retry (``retryDatabase()``) and with ``recoverSignIn()``.
///
/// Everything that must follow the account (App Intents, Quick Add's and Quick Entry's
/// drafts, the Watch link) listens to ``onRepositoryChange`` and reads ``repository``,
/// ``dataFolder``, ``quickAddDraftStore`` and ``quickEntryDraftStore`` there (issue #123).
/// They always change together: an account switch reports `nil` (the old account closed),
/// then the new repository.
@Observable
@MainActor
public final class AccountSession {
    /// Opens the repository of an account with its API client.
    public typealias OpenRepository =
        @MainActor (StoredAccount, OpenTodoClient, URL?) throws -> OpenedRepository

    public let gate: SignInGateModel
    /// The current account's repository; `nil` while signed out.
    public private(set) var repository: (any Repository)?
    /// The folder of the open account's local data; `nil` while no repository is open (or
    /// without a data directory, in tests).
    public private(set) var dataFolder: AccountDataFolder?
    /// The open account's Quick Add draft: a file in ``dataFolder`` (in memory without one).
    /// Closed, and so no longer read or written, when the repository closes; `nil` while
    /// signed out.
    public private(set) var quickAddDraftStore: AccountQuickAddDraftStore?
    /// The open account's draft of the Mac's Quick Entry panel: a file of its own in
    /// ``dataFolder`` (in memory without one), opened and closed with ``quickAddDraftStore``,
    /// so a draft typed there is deleted at sign-out and never reaches another account.
    public private(set) var quickEntryDraftStore: AccountQuickAddDraftStore?
    /// The account the UI shows.
    public private(set) var account: StoredAccount?
    /// Set when the Keychain or the account list could not be written at sign-in: the
    /// account works for this launch only. Also `.registry` while the account list could
    /// not be read (security review S03).
    public private(set) var storageProblem: AccountStorageError?
    /// What the status banner says about the device's storage, if anything
    /// (``storageNotice(problem:isStoreAvailable:hasAccount:hasUnfinishedSignOut:)``). The
    /// gate carries the same value to the views (``SignInGateModel/storageNotice``), and its
    /// "Retry" is ``retryStorage()``.
    public private(set) var storageNotice: StorageNotice?
    /// Why the signed-in account's database cannot be used, while it cannot (issue #28):
    /// ``repository`` is `nil` then, and the app shows this instead of the account's
    /// content. The gate carries the same value to the views
    /// (``SignInGateModel/databaseUnavailable``), and its "Retry" is ``retryDatabase()``.
    public private(set) var databaseUnavailable: DatabaseUnavailable?
    /// The account's sync triggers; attached to the repository while one is open.
    public let sync: SyncScheduler
    /// The account's live-updates stream; attached while a repository is open.
    public let live: LiveUpdates
    /// Called with the new repository whenever ``repository`` becomes another one (opened
    /// at sign-in, closed at sign-out or before another account opens), so the app
    /// re-registers what uses it. ``dataFolder``, ``quickAddDraftStore`` and
    /// ``quickEntryDraftStore`` are already set for the new state when it is called.
    @ObservationIgnored public var onRepositoryChange: (@MainActor ((any Repository)?) -> Void)?

    private let manager: AccountManager
    private let transport: PausableTransport
    private let openRepository: OpenRepository
    private var opened: OpenedRepository?
    @ObservationIgnored private var statusTask: Task<Void, Never>?
    /// The sign-out or account switch whose background part still runs; the next
    /// transition waits for it.
    @ObservationIgnored private var transition: Task<Void, Never>?
    @ObservationIgnored private var pendingTransitions = 0
    /// Counts the gate's sign-outs, so a sign-in that waited for a transition knows whether
    /// it is still wanted.
    @ObservationIgnored private var signOutCount = 0
    /// Why the open account's credentials cannot be read from the Keychain, while they
    /// cannot (issue #387).
    private var credentialsProblem: CredentialStoreError?
    /// Whether this launch still has to ask the server about a stored "token rejected".
    @ObservationIgnored private var recheckIsDue = false
    /// The check that runs now; a second caller waits for it instead of asking twice.
    @ObservationIgnored private var recheck: Task<Void, Never>?

    /// - Parameters:
    ///   - manager: the stored accounts and their credentials.
    ///   - signInService: the live sign-in.
    ///   - transport: the network for the repositories' clients; paused while the account
    ///     needs a new sign-in.
    ///   - defaultServer: the pre-filled server address of a first sign-in.
    ///   - sync: the sync triggers; a new ``SyncScheduler`` by default.
    ///   - live: the live-updates stream; a new ``LiveUpdates`` on `sync` by default.
    ///   - openRepository: opens an account's repository (``OpenedRepository/live(databaseAt:client:userID:)``
    ///     in the app).
    public init(
        manager: AccountManager,
        signInService: any SignInService,
        transport: PausableTransport,
        defaultServer: String = "",
        sync: SyncScheduler? = nil,
        live: LiveUpdates? = nil,
        openRepository: @escaping OpenRepository
    ) {
        let sync = sync ?? SyncScheduler()
        self.sync = sync
        self.live = live ?? LiveUpdates(scheduler: sync)
        self.manager = manager
        self.transport = transport
        self.openRepository = openRepository
        let current = manager.currentAccount
        account = current
        if !manager.isStoreAvailable { storageProblem = .registry }
        gate = SignInGateModel(
            account: current?.account,
            signInAgainReason: current?.status,
            makeSignIn: { SignInModel(service: signInService, defaultServer: defaultServer) },
            makeSignInAgain: { account in
                SignInModel(service: signInService, defaultServer: account.server.signInText)
            })
        gate.onSignedIn = { [weak self] result in self?.signedIn(result) }
        gate.onSignedOut = { [weak self] _ in self?.signOut() }
        gate.onSignInAgain = { [weak self] (freshSession: Bool) async throws(AppError) -> Bool in
            guard let self else { return false }
            return try await self.reauthenticateAccess(freshSession: freshSession)
        }
        gate.isAnotherAccount = { [weak self] result in
            self?.recordLearnedIdentity()
            return manager.isAnotherAccount(result)
        }
        gate.hasUnconfirmedIdentity = { result in manager.hasUnconfirmedIdentity(result) }
        gate.onRetryStorage = { [weak self] in await self?.retryStorage() }
        gate.onRetryDatabase = { [weak self] in self?.retryDatabase() }
        gate.signInDiagnostics = { [weak self] in self?.signInDiagnostics ?? SettingsDiagnostics.SignIn() }
        refreshStorageNotice()
        gate.unsentChangeCount = { [weak self] in
            guard let self else { return 0 }
            // Without a repository, only what the unavailable database itself reported.
            guard let repository = self.repository else { return self.databaseUnavailable?.unsentChangeCount ?? 0 }
            return await UnsentChanges.count(in: repository)
        }
        if let current {
            if let error = current.status.error { pause(because: error) }
            open(current)
            recheckIsDue = current.status == .tokenRejected
            if recheckIsDue { Task { [weak self] in await self?.recheckRejectedToken() } }
        }
    }

    // MARK: - Transitions

    // MARK: - Storage notice

    /// Which storage problem the banner names, the most pressing first:
    /// - a build signed without the Keychain's entitlements (security review S10);
    /// - an account list that could not be read (S03): "couldn't be loaded" while no
    ///   account shows, "couldn't be saved" for a sign-in made meanwhile, which lives in
    ///   memory only;
    /// - a sign-in the Keychain or the list refused to keep;
    /// - a signed-out account whose data could not be deleted yet (S02).
    /// - an account whose credentials the Keychain cannot hand out right now (issue
    ///   #387), below a sign-in that is not saved: that one lives in memory and needs none.
    public nonisolated static func storageNotice(
        problem: AccountStorageError?, isStoreAvailable: Bool, hasAccount: Bool, hasUnfinishedSignOut: Bool,
        unreadableCredentials: CredentialStoreError? = nil
    ) -> StorageNotice? {
        if problem?.isSigningProblem == true || unreadableCredentials?.isMissingEntitlement == true {
            return .signingProblem
        }
        if !isStoreAvailable { return hasAccount ? .signInNotSaved : .storeUnavailable }
        if problem != nil { return .signInNotSaved }
        if hasAccount, unreadableCredentials != nil { return .credentialsUnavailable }
        return hasUnfinishedSignOut ? .signOutUnfinished : nil
    }

    private func refreshStorageNotice() {
        let notice = Self.storageNotice(
            problem: storageProblem, isStoreAvailable: manager.isStoreAvailable, hasAccount: account != nil,
            hasUnfinishedSignOut: manager.hasUnfinishedSignOut, unreadableCredentials: credentialsProblem)
        if notice != storageNotice { storageNotice = notice }
        if gate.storageNotice != notice { gate.storageNotice = notice }
    }

    /// "Retry" on the storage notice.
    /// - An account list that could not be read is read again
    ///   (``AccountManager/reloadStore()``); the stored account, if there is one, then opens
    ///   as at launch.
    /// - A sign-out that is not finished is tried again
    ///   (``AccountManager/finishPendingSignOuts()``), after whatever transition still runs.
    /// - Credentials that could not be read are read again
    ///   (``AccountManager/retryCredentials(for:)``); sync then runs.
    /// Nothing else can be retried.
    public func retryStorage() async {
        switch storageNotice {
        case .storeUnavailable:
            reloadStore()
        case .credentialsUnavailable:
            retryCredentials()
        case .signOutUnfinished:
            let manager = manager
            enqueue { await manager.finishPendingSignOuts() }
            await transition?.value
            refreshStorageNotice()
        case .signingProblem, .signInNotSaved, nil:
            break
        }
    }

    /// `true` while no account shows only because the account list could not be read
    /// (issue #387): nobody signed out. The app then takes nothing of the stored account
    /// away (its notifications, the widgets' state, the extensions' queue, the Watch's
    /// copy); they follow the account again when the list is read and it opens.
    public var isWaitingForAccountStore: Bool { account == nil && !manager.isStoreAvailable }

    /// What the device keeps of the sign-in, for Settings › Copy Diagnostics: no secret.
    public var signInDiagnostics: SettingsDiagnostics.SignIn {
        SettingsDiagnostics.SignIn(
            storageNotice: storageNotice, isStoreAvailable: manager.isStoreAvailable,
            keychainError: manager.lastCredentialError,
            statusChange: account.flatMap { account in manager.accounts.first { $0.id == account.id }?.statusChange })
    }

    /// Tries again what a launch could not do, without the user (issue #387). The app
    /// calls it whenever it becomes active and when the device's protected data becomes
    /// available (the first unlock after a restart); it costs nothing when nothing is
    /// wrong.
    /// - An account list that could not be read is read again; the stored account opens.
    /// - A database that could not be used is opened again (issue #28).
    /// - Credentials the Keychain could not hand out are read again; sync runs.
    /// - A stored "token rejected" is checked with the server, until one check in this
    ///   launch got an answer about the token.
    public func recoverSignIn() async {
        // An account that this call opened has just tried its database.
        if !reloadStore() { retryDatabase() }
        retryCredentials()
        await recheckRejectedToken()
    }

    /// "Retry" on the database notice (issue #28): opens the signed-in account's database
    /// again, and only that one. When it opens, the account's repository, drafts and sync
    /// start as at launch and ``databaseUnavailable`` is `nil`; otherwise the notice says
    /// what is wrong now. Nothing is deleted or reset either way. Does nothing while the
    /// database is open or nobody is signed in.
    public func retryDatabase() {
        guard databaseUnavailable != nil, repository == nil, let account else { return }
        open(account)
    }

    /// Reads the account list again after a launch that could not, and opens the stored
    /// account as the launch would have.
    /// - Returns: whether a stored account was opened.
    @discardableResult
    private func reloadStore() -> Bool {
        guard account == nil, !manager.isStoreAvailable, manager.reloadStore() else { return false }
        storageProblem = nil
        defer { refreshStorageNotice() }
        guard let current = manager.currentAccount else { return false }
        account = current
        gate.restore(current.account, signInAgainReason: current.status)
        if let error = current.status.error { pause(because: error) }
        open(current)
        recheckIsDue = current.status == .tokenRejected
        if recheckIsDue { Task { [weak self] in await self?.recheckRejectedToken() } }
        return true
    }

    /// Looks at whether the open account's credentials can be read, and keeps
    /// ``storageNotice`` in step.
    private func refreshCredentialsProblem() {
        let problem = account.flatMap { manager.credentialsProblem(for: $0.id) }
        guard problem != credentialsProblem else { return }
        credentialsProblem = problem
        refreshStorageNotice()
    }

    /// Reads the open account's credentials again when they could not be read; once they
    /// are known, the sync that could not run does.
    private func retryCredentials() {
        guard let account, credentialsProblem != nil || manager.credentialsProblem(for: account.id) != nil else {
            return
        }
        let known = manager.retryCredentials(for: account.id)
        refreshCredentialsProblem()
        guard known else { return }
        let sync = sync
        Task { await sync.refresh() }
    }

    /// Asks the server about a stored "token rejected" (``AccountManager/recheckRejectedToken(_:)``).
    /// A token that works makes the account active: the transport and the triggers resume,
    /// "Sign in again" goes, and the failed changes are sent again.
    private func recheckRejectedToken() async {
        if let recheck {
            await recheck.value
            return
        }
        guard recheckIsDue, let id = account?.id, account?.status == .tokenRejected else { return }
        let running = Task { [weak self] in
            guard let self else { return }
            await self.finishRecheck(of: id)
            self.recheck = nil
        }
        recheck = running
        await running.value
    }

    private func finishRecheck(of id: AccountID) async {
        let result = await manager.recheckRejectedToken(id)
        // Signed out, or signed in again, while the check ran.
        guard account?.id == id, account?.status == .tokenRejected else {
            recheckIsDue = false
            return
        }
        switch result {
        case .undecided:
            refreshCredentialsProblem()
        case .rejected:
            recheckIsDue = false
        case .accepted:
            recheckIsDue = false
            account?.status = .active
            resume()
            gate.signedInAgain()
            if let repository = opened?.repository {
                Task { await repository.retryFailed() }
            }
        }
    }

    /// Whether a sign-out's or an account switch's background work still runs (tests).
    public var isInTransition: Bool { transition != nil }

    private func signedIn(_ result: SignInResult) {
        // A sign-out that is still deleting finishes first.
        guard transition == nil else {
            let generation = signOutCount
            enqueue { [weak self] in
                // Signed out again while it waited: the gate shows no account, so none is stored.
                guard let self, self.signOutCount == generation else { return }
                self.finishSignIn(result)
            }
            return
        }
        finishSignIn(result)
    }

    private func finishSignIn(_ result: SignInResult) {
        // The account list may be readable by now (the device is unlocked): the stored
        // account turns up before anything is stored in memory only (issue #387). The same
        // user's new sign-in then renews it below. Another one never replaces an account
        // the user was not asked about: the stored account shows instead, with its data and
        // unsent changes, and signing out of it has its own warning.
        if reloadStore(), let current = account, manager.isAnotherAccount(result) {
            gate.show(current.account, signInAgainReason: current.status)
            return
        }
        recordLearnedIdentity()
        if let current = account, manager.isAnotherAccount(result) {
            replace(current, with: result)
        } else {
            store(result)
        }
    }

    /// The user confirmed the gate's question: another account replaces `old`. `old` is
    /// signed out completely (on record first, then sync stopped, repository closed,
    /// credentials, Access web data and local data deleted) before the new account is
    /// stored and opened.
    private func replace(_ old: StoredAccount, with result: SignInResult) {
        manager.beginSignOut(old.id)
        let stopping = sync.detach()
        close()
        account = nil
        storageProblem = manager.isStoreAvailable ? nil : .registry
        refreshStorageNotice()
        let manager = manager
        enqueue { [weak self] in
            await stopping?.cancelScheduledRuns()
            await manager.finishPendingSignOuts()
            self?.store(result)
        }
    }

    /// Runs `work` after the transition that is still running, if any.
    private func enqueue(_ work: @escaping @MainActor () async -> Void) {
        let previous = transition
        let task = Task { @MainActor [weak self] in
            await previous?.value
            await work()
            // Only the last one in the queue ends the transition.
            self?.transitionEnded()
        }
        transition = task
        pendingTransitions += 1
    }

    private func transitionEnded() {
        pendingTransitions -= 1
        if pendingTransitions == 0 { transition = nil }
        // A deletion that failed, or one that went through at last.
        refreshStorageNotice()
    }

    private func store(_ result: SignInResult) {
        // When the Keychain refuses, the account still works for this launch; the next
        // launch asks again.
        let (stored, problem) = manager.store(result)
        storageProblem = problem
        // The new credentials are in memory, whatever the Keychain said before.
        credentialsProblem = nil
        recheckIsDue = false
        resume()
        defer { refreshStorageNotice() }
        if stored.id == account?.id, let opened {
            account = stored
            Task { await opened.repository.retryFailed() }
            return
        }
        if stored.id == account?.id, databaseUnavailable != nil {
            // The same account, whose database could not be used (issue #28): nobody signed
            // out, so nothing is closed or reported as gone. Its database is tried again.
            account = stored
            open(stored)
            return
        }
        close()
        account = stored
        open(stored)
    }

    private func reauthenticateAccess(freshSession: Bool) async throws(AppError) -> Bool {
        guard let account else { return false }
        let signedIn: Bool
        do {
            signedIn = try await manager.reauthenticateAccess(account.id, freshSession: freshSession)
        } catch {
            if let status = manager.accounts.first(where: { $0.id == account.id })?.status {
                self.account?.status = status
            }
            throw error
        }
        guard signedIn else { return false }
        self.account?.status = .active
        refreshCredentialsProblem()
        resume()
        if let repository = opened?.repository {
            Task { await repository.retryFailed() }
        }
        return true
    }

    /// Puts the sign-out on record and closes the repository at once; stopping sync and
    /// deleting the account's data follow in the background.
    private func signOut() {
        signOutCount += 1
        guard let account else { return }
        // Written before the gate reports the sign-out: a launch from here on finishes the
        // deletion and never opens the account again.
        manager.beginSignOut(account.id)
        let stopping = sync.detach()
        close()
        self.account = nil
        storageProblem = manager.isStoreAvailable ? nil : .registry
        credentialsProblem = nil
        recheckIsDue = false
        refreshStorageNotice()
        resume()
        let manager = manager
        enqueue {
            await stopping?.cancelScheduledRuns()
            await manager.finishPendingSignOuts()
            // Nothing of a sign-in that could not be stored stays either.
            manager.removeUnsavedSignIns()
        }
    }

    /// Records the user ID the open repository learned with the account, once.
    private func recordLearnedIdentity() {
        guard let account, account.account.userID?.isEmpty != false, let userID = opened?.userID?(),
            let stored = manager.confirmIdentity(of: account.id, userID: userID)
        else { return }
        self.account = stored
    }

    // MARK: - Repository

    private func open(_ account: StoredAccount) {
        guard let client = manager.client(for: account, transport: transport) else { return }
        do {
            let folder = manager.dataFolder(for: account.id)
            let opened = try openRepository(account, client, folder?.database)
            self.opened = opened
            setDatabaseUnavailable(nil)
            dataFolder = folder
            quickAddDraftStore = AccountQuickAddDraftStore(
                folder.map { FileQuickAddDraftStore(url: $0.quickAddDraft) } ?? InMemoryQuickAddDraftStore())
            quickEntryDraftStore = AccountQuickAddDraftStore(
                folder.map { FileQuickAddDraftStore(url: $0.quickEntryDraft) } ?? InMemoryQuickAddDraftStore())
            repository = opened.repository
            watch(opened.repository, account: account.id)
            onRepositoryChange?(opened.repository)
            if let target = opened.sync { sync.attach(target) }
            if let source = opened.live { live.attach(source) }
            refreshCredentialsProblem()
        } catch {
            // The database could not be used (issue #28). The account stays signed in and
            // its database stays as it is: the app shows why instead of an empty account,
            // and Retry opens it again. A failure that does not say what it is (the
            // account's folder could not be made, …) is one of opening.
            opened = nil
            repository = nil
            setDatabaseUnavailable((error as? DatabaseUnavailable) ?? DatabaseUnavailable(.openFailed))
        }
    }

    private func setDatabaseUnavailable(_ unavailable: DatabaseUnavailable?) {
        if databaseUnavailable != unavailable { databaseUnavailable = unavailable }
        if gate.databaseUnavailable != unavailable { gate.databaseUnavailable = unavailable }
    }

    private func close() {
        live.detach()
        if let detached = sync.detach() {
            Task { await detached.cancelScheduledRuns() }
        }
        statusTask?.cancel()
        statusTask = nil
        // An account whose database could not be used had no repository, but what follows
        // the account outside the windows was left with it (issue #28): its end is reported
        // like a closed repository's, so nothing of it stays after a sign-out.
        let followedAccount = repository != nil || databaseUnavailable != nil
        opened = nil
        repository = nil
        // The notice belongs to the account that was open: none after a sign-out, and
        // another account's database is opened and judged on its own.
        setDatabaseUnavailable(nil)
        dataFolder = nil
        // A window still open on this account must not write its draft back (sign-out
        // deletes the folder; another account has its own draft).
        quickAddDraftStore?.close()
        quickAddDraftStore = nil
        quickEntryDraftStore?.close()
        quickEntryDraftStore = nil
        if followedAccount { onRepositoryChange?(nil) }
    }

    /// Reacts when the repository's status starts reporting an error that needs a sign-in.
    /// A repeat of the same error (for example, while the failed changes are being retried
    /// after a new sign-in) is not a new reason.
    private func watch(_ repository: any Repository, account: AccountID) {
        statusTask?.cancel()
        let stream = repository.status()
        statusTask = Task { [weak self] in
            var previous: AppError?
            for await status in stream {
                defer { previous = status.lastError }
                self?.recordLearnedIdentity()
                // A run that could not read the Keychain, or the first one that could.
                self?.refreshCredentialsProblem()
                guard let error = status.lastError, error != previous, error.requiresSignIn else { continue }
                self?.needsSignIn(account, because: error)
            }
        }
    }

    private func needsSignIn(_ id: AccountID, because error: AppError) {
        guard id == account?.id, transport.pauseReason == nil, let status = AccountStatus(signInError: error)
        else { return }
        manager.markNeedsSignIn(id, because: error)
        account?.status = status
        pause(because: status.error ?? error)
        gate.markNeedsSignIn(status)
    }

    /// The account needs a new sign-in: no request leaves the device, and the sync
    /// triggers and their poll stop, so no run is started only to fail locally.
    private func pause(because error: AppError) {
        transport.pause(because: error)
        sync.setPaused(true)
        live.setPaused(true)
    }

    /// Signed in again (or signed out): requests may leave again and the triggers resume.
    private func resume() {
        transport.resume()
        sync.setPaused(false)
        live.setPaused(false)
    }
}
