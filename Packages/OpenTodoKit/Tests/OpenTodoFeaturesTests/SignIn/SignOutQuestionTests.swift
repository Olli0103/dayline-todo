import Foundation
import GRDB
import OpenTodoAPI
import OpenTodoModel
import OpenTodoRepository
import Testing
@testable import OpenTodoFeatures

/// What the sign-out question and the account-switch question count (audit B-6, B-7): both
/// delete the account's data, the unsaved text of its task details too, so neither may say
/// that nothing is lost when something is, or when nobody could look.
@MainActor
@Suite("Sign-out question: what it counts")
struct SignOutQuestionTests {
    typealias Question = SignInGateModel.SignOutRequest

    @Test("Text the task details could not save counts with the unsent changes, on sign-out and on an account switch")
    func unsavedEdits() async throws {
        let setup = try await AccountSwitchTests.setUp(unsent: 1)
        defer { setup.cleanUp() }
        let store = try #require(setup.session.taskEditDrafts)
        let repository = try #require(setup.opened.repositories.first)
        let task = try #require(await repository.allTasks().first)
        let lists = TaskLists(repository: repository, editDrafts: store)

        // A comment kept on the device after its screen closed: it is never sent on its own.
        let comments = lists.commentsModel(task.id, accountID: "user-1")
        let commentsRun = Task { await comments.run() }
        try #require(await eventually { comments.canCompose })
        comments.draft = "Who has the key"
        commentsRun.cancel()
        await commentsRun.value
        // A subtask still being typed in a detail that is open.
        let detail = lists.detailModel(task.id)
        let detailRun = Task { await detail.run() }
        defer { detailRun.cancel() }
        try #require(await eventually { detail.phase == .loaded })
        detail.subtaskDraft = "Buy a hose"

        setup.session.gate.requestSignOut(unsentChangeCount: 1)
        #expect(setup.session.gate.signOutRequest == Question(unsentChangeCount: 3))
        setup.session.gate.cancelSignOut()

        try await AccountSwitchTests.renew(setup, as: "user-2")
        #expect(await eventually { setup.session.gate.accountSwitchRequest != nil })
        #expect(setup.session.gate.accountSwitchRequest?.unsentChangeCount == 3)
        setup.session.gate.cancelAccountSwitch()

        // Saved text is no longer counted.
        detail.subtaskDraft = ""
        #expect(setup.session.gate.signOutQuestion(unsentChangeCount: 1) == Question(unsentChangeCount: 2))
    }

    @Test("Unsent changes that can't be read are unknown, never 0")
    func unreadableOutbox() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(
            "SignOutQuestionTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let database = folder.appendingPathComponent("store.sqlite")
        let url = try #require(URL(string: "https://example.invalid"))
        let server = try #require(ServerConfiguration(baseURL: url))
        let client = OpenTodoClient(server: server, transport: ScriptedTransport(), auth: NoAuth())
        let repository = try LiveRepository.open(databaseAt: database, client: client)
        try await repository.create(TaskDraft(title: "Unsent"))
        #expect(await UnsentChanges.count(in: repository) == 1)

        // The outbox can no longer be read, as in a damaged database.
        let other = try DatabaseQueue(path: database.path)
        try await other.write { try $0.execute(sql: "ALTER TABLE pending_ops RENAME TO pending_ops_unreadable") }

        let count = await UnsentChanges.count(in: repository)
        #expect(count == nil)
        let gate = SignInGateModel(account: SignInGateModelTests.account) {
            SignInModel(service: FakeSignInService(scenario: .tunnelOnly), defaultServer: "opentodo.example.com")
        }
        gate.requestSignOut(unsentChangeCount: count)
        #expect(gate.signOutRequest == Question(unsentChangeCount: 0, unsentChangesAreUnknown: true))
        #expect(gate.signOutRequest?.warnsAboutUnsentChanges == true)
    }

    @Test("Task edits that can't be read are unknown too")
    func unreadableEdits() {
        var files = QuickAddDraftFiles()
        files.read = { _ in throw CocoaError(.fileReadNoPermission) }
        let store = TaskEditDraftStore(
            file: FileManager.default.temporaryDirectory.appendingPathComponent("unreadable-edits.json"), files: files)
        #expect(store.unsavedEditCount == nil)
        let gate = SignInGateModel(account: SignInGateModelTests.account) {
            SignInModel(service: FakeSignInService(scenario: .tunnelOnly), defaultServer: "opentodo.example.com")
        }
        gate.unsavedEditCount = { store.unsavedEditCount }
        let question = gate.signOutQuestion(unsentChangeCount: 2)
        #expect(question == Question(unsentChangeCount: 2, unsentChangesAreUnknown: true))
    }
}
