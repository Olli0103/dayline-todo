import Foundation
import OpenTodoCredentials
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoRepository
import Testing
@testable import OpenTodoFeatures

/// Issue #412: a Quick Add (or Quick Entry) draft survives a sign-in that interrupts
/// capture. It is kept per account until it is saved or discarded, offered again after the
/// sign-in, and never reaches another account.
@MainActor
@Suite("A Quick Add draft through a sign-in (issue #412)")
struct DraftThroughSignInTests {
    let fixture = AccountFixture()
    let registry = FlakyRegistry()

    func manager() -> AccountManager {
        AccountManager(
            registry: registry, credentials: fixture.credentials, presenter: fixture.presenter,
            transport: fixture.transport, environment: testEnvironment, dataDirectory: fixture.directory)
    }

    func session(opened: AccountScopeTests.Opened = AccountScopeTests.Opened()) -> AccountSession {
        AccountSession(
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
    }

    func cleanUp() { try? FileManager.default.removeItem(at: fixture.directory) }

    /// Quick Add as a window has it: on the account's repository, with the account's draft
    /// behind the app's coalescing store (`AppQuickAddDraft`).
    func quickAdd(_ session: AccountSession, slot: QuickAddDraftSlot) throws -> (QuickAddModel, Task<Void, Never>) {
        let repository = try #require(session.repository as? FixtureRepository)
        slot.use(try #require(session.quickAddDraftStore))
        let (lists, run) = makeLists(repository)
        let model = QuickAddModel(
            repository: repository, projects: lists.projects, store: slot.store,
            calendar: Fixtures.referenceCalendar, now: { Fixtures.referenceDate })
        return (model, run)
    }

    /// "Sign in again" with a new token, finished as `userID`.
    func signInAgain(_ session: AccountSession, as userID: String) async throws {
        session.gate.markNeedsSignIn(.tokenRejected)
        await session.gate.signInAgain()
        try await AccountScopeTests.signIn(session.gate.signIn, as: userID, fixture)
    }

    @Test("The draft survives a forced \"Sign in again\" during capture and is offered again afterwards")
    func survivesSignInAgain() async throws {
        defer { cleanUp() }
        _ = manager().store(signInResult(access: nil))
        let opened = AccountScopeTests.Opened()
        let session = session(opened: opened)
        let slot = QuickAddDraftSlot(delay: .seconds(3600), sleep: { _ in try await Task.sleep(for: .seconds(3600)) })
        let typed: QuickAddDraft
        do {
            let (model, run) = try quickAdd(session, slot: slot)
            defer { run.cancel() }
            model.present(in: .inbox)
            model.title = "Call the dentist"
            model.priority = 2
            typed = model.draft

            // Sync finds the token rejected while the user is still typing.
            let repository = try #require(opened.repositories.first)
            await repository.setFailure(.failingSync(.expired))
            _ = try await repository.perform(
                .create(id: .generate(), task: TaskItem(id: "t1", title: "Another change", createdAt: testNow)))
            try await waitUntil { session.gate.signInAgainReason == .tokenRejected }
            #expect(model.draft == typed, "Nothing was taken from the open capture")

            // The app leaves the foreground for the sign-in (or is quit): the draft is on disk.
            slot.flush()
            let folder = try #require(session.dataFolder)
            #expect(FileQuickAddDraftStore(url: folder.quickAddDraft).load() == typed)

            // The same user signs in again: the same account, the same draft.
            try await signInAgain(session, as: "user-1")
            #expect(session.gate.signInAgainReason == nil)
            #expect(opened.accounts.count == 1, "The account's repository stays open")
            #expect(model.draft == typed, "The open capture keeps it")
        }
        // A capture built once that one is gone (its window built anew) is offered it too.
        let (again, secondRun) = try quickAdd(session, slot: slot)
        defer { secondRun.cancel() }
        #expect(again.draft == typed, "Offered again, with its options")
        #expect(again.title == "Call the dentist")
        #expect(again.priority == 2)

        // And after a relaunch that still needs the sign-in.
        let relaunched = self.session()
        let (afterLaunch, thirdRun) = try quickAdd(relaunched, slot: QuickAddDraftSlot())
        defer { thirdRun.cancel() }
        #expect(afterLaunch.draft == typed)
    }

    @Test("A different account does not see the draft")
    func otherAccountSeesNothing() async throws {
        defer { cleanUp() }
        _ = manager().store(signInResult(access: nil))
        let session = session()
        let slot = QuickAddDraftSlot(delay: .seconds(3600), sleep: { _ in try await Task.sleep(for: .seconds(3600)) })
        let (model, run) = try quickAdd(session, slot: slot)
        defer { run.cancel() }
        model.present(in: .inbox)
        model.title = "For the first account only"
        let first = try #require(session.dataFolder)

        // The token flow ends with another user; the gate asks, the user confirms.
        try await signInAgain(session, as: "user-2")
        #expect(await eventually { session.gate.accountSwitchRequest != nil })
        session.gate.confirmAccountSwitch()
        #expect(await eventually { session.dataFolder != nil && session.dataFolder != first })
        // What the first account's capture still had in memory goes nowhere.
        slot.flush()
        model.title = "Typed after the switch"
        slot.flush()
        let (other, secondRun) = try quickAdd(session, slot: slot)
        defer { secondRun.cancel() }
        #expect(!other.isEdited)
        #expect(other.title.isEmpty)
        #expect(session.quickAddDraftStore?.load() == nil)
        #expect(!FileManager.default.fileExists(atPath: first.url.path), "Deleted with the first account")
    }

    @Test("Cancelling the switch to another account keeps the signed-in account's draft")
    func cancelledSwitchKeepsTheDraft() async throws {
        defer { cleanUp() }
        _ = manager().store(signInResult(access: nil))
        let session = session()
        let slot = QuickAddDraftSlot()
        let (model, run) = try quickAdd(session, slot: slot)
        defer { run.cancel() }
        model.present(in: .inbox)
        model.title = "Kept"
        slot.flush()
        try await signInAgain(session, as: "user-2")
        #expect(await eventually { session.gate.accountSwitchRequest != nil })
        session.gate.cancelAccountSwitch()
        #expect(session.quickAddDraftStore?.load()?.title == "Kept")
    }

    @Test("Discarding deletes the draft: nothing is offered after the sign-in")
    func discardDeletes() async throws {
        defer { cleanUp() }
        _ = manager().store(signInResult(access: nil))
        let session = session()
        let slot = QuickAddDraftSlot()
        let (model, run) = try quickAdd(session, slot: slot)
        defer { run.cancel() }
        model.present(in: .inbox)
        model.title = "Not needed after all"
        slot.flush()
        let folder = try #require(session.dataFolder)
        #expect(FileManager.default.fileExists(atPath: folder.quickAddDraft.path))

        session.gate.markNeedsSignIn(.tokenRejected)
        model.cancel()
        #expect(model.isConfirmingDiscard, "An edited draft asks first")
        model.discard()
        #expect(!FileManager.default.fileExists(atPath: folder.quickAddDraft.path))

        await session.gate.signInAgain()
        try await AccountScopeTests.signIn(session.gate.signIn, as: "user-1", fixture)
        let (again, secondRun) = try quickAdd(session, slot: slot)
        defer { secondRun.cancel() }
        #expect(!again.isEdited)
        #expect(session.quickAddDraftStore?.load() == nil)
    }

    @Test("Saving removes the draft, also while the account waits for the sign-in")
    func savingRemoves() async throws {
        defer { cleanUp() }
        _ = manager().store(signInResult(access: nil))
        let session = session()
        let slot = QuickAddDraftSlot()
        let (model, run) = try quickAdd(session, slot: slot)
        defer { run.cancel() }
        model.present(in: .inbox)
        model.title = "Saved while signed out of sync"
        slot.flush()
        session.gate.markNeedsSignIn(.tokenRejected)
        #expect(await model.save(), "The task goes to the account's own store; sync sends it after the sign-in")
        #expect(session.quickAddDraftStore?.load() == nil)
    }

    @Test("An unreadable account list at launch (issue #387) costs no draft: it is offered once the account opens")
    func survivesAnUnavailableStore() async throws {
        defer { cleanUp() }
        _ = manager().store(signInResult(access: nil))
        let before = session()
        let slot = QuickAddDraftSlot()
        let (model, run) = try quickAdd(before, slot: slot)
        defer { run.cancel() }
        model.present(in: .inbox)
        model.title = "Typed before the restart"
        // The Mac's Quick Entry draft is a second file of the same account.
        before.quickEntryDraftStore?.save(AccountScopeTests.draft("Quick Entry"))
        let typed = model.draft
        slot.flush()

        // The next launch cannot read the account list (before the first unlock).
        registry.failLoad(true)
        let session = session()
        #expect(session.account == nil)
        #expect(session.isWaitingForAccountStore)
        #expect(session.quickAddDraftStore == nil, "Nothing is kept for nobody")
        let accountID = try #require(before.account?.id)
        let folder = try #require(manager().dataFolder(for: accountID))
        #expect(FileManager.default.fileExists(atPath: folder.quickAddDraft.path), "And nothing is deleted")

        registry.failLoad(false)
        await session.recoverSignIn()
        #expect(!session.isWaitingForAccountStore)
        let (again, secondRun) = try quickAdd(session, slot: QuickAddDraftSlot())
        defer { secondRun.cancel() }
        #expect(again.draft == typed)
        #expect(session.quickEntryDraftStore?.load()?.title == "Quick Entry")
    }
}
