#if os(macOS)
import AppKit
import OpenTodoFeatures
import OpenTodoModel
import OpenTodoRepository
import Testing
@testable import OpenTodo

/// The Mac's Quick Entry panel when the app sets another repository: two accounts on
/// repositories in memory, and sign-out. Each test has its own controller and panel.
@MainActor
@Suite("Quick Entry account change", .serialized)
struct QuickEntryAccountChangeTests {
    private let first = Account("First")
    private let second = Account("Second")
    private let bridge = QuickAddIntentBridge()
    private let drafts = QuickAddDraftSlot()
    private let controller: QuickEntryController

    init() {
        let drafts = drafts
        controller = QuickEntryController(
            bridge: bridge, draftStore: { drafts.store },
            shortcut: QuickEntryShortcutModel(store: InMemoryQuickEntryShortcutStore(), registrar: NoRegistrar()),
            repositoryAttempts: 0)
    }

    @Test("The open panel closes; opened again it lists and writes the new account only")
    func switchWithPanelOpen() async throws {
        open(first)
        let old = try await presentForm()
        #expect(await eventually { old.projectOptions.map(\.project.name) == ["First"] })
        old.title = "Draft of the first account"

        open(second)
        expectClosed()

        let model = try await presentForm()
        #expect(model !== old)
        #expect(model.title.isEmpty)
        #expect(await eventually { model.projectOptions.map(\.project.name) == ["Second"] })
        model.title = "Water the herbs"
        #expect(await model.save())
        #expect(await second.inboxTitles() == ["Water the herbs"])
        #expect(await first.inboxTitles().isEmpty)
        controller.close()
    }

    @Test("Each account keeps its own draft")
    func separateDrafts() async throws {
        open(first)
        try await presentForm().title = "First draft"
        open(second)
        #expect(first.draft.draft?.title == "First draft")
        #expect(second.draft.draft == nil)
        try await presentForm().title = "Second draft"
        open(first)
        #expect(second.draft.draft?.title == "Second draft")
        #expect(try await presentForm().title == "First draft")
        controller.close()
    }

    @Test("Sign-out closes the form and asks to sign in; signing in closes that too")
    func signOut() async throws {
        open(first)
        let old = try await presentForm()
        old.title = "Draft of the first account"

        open(nil)
        expectClosed()
        await controller.present(from: .menu)
        #expect(controller.panel?.isVisible == true)
        #expect(controller.shownContent == .signIn)
        #expect(controller.session == nil)
        #expect(await !old.save())

        open(second)
        expectClosed()
        #expect(try await presentForm().title.isEmpty)
        controller.close()
    }

    @Test("A save that had not started when the account changed is refused", arguments: [true, false])
    func staleSave(signsOut: Bool) async throws {
        open(first)
        let model = try await presentForm()
        model.title = "Too late"
        // Return was pressed; the save starts only once this test suspends.
        let save = Task { await model.save() }
        open(signsOut ? nil : second)
        #expect(await !save.value)
        #expect(await first.inboxTitles().isEmpty)
        #expect(await second.inboxTitles().isEmpty)
        #expect(first.draft.draft?.title == "Too late", "The text stays in its own account")
    }

    @Test("A save running when the account changes is not offered for undo")
    func saveDuringSwitch() async throws {
        let slow = Account("Slow", latency: .milliseconds(50))
        open(slow)
        let model = try await presentForm()
        model.title = "Just in time"
        let save = Task { await model.save() }
        try #require(await eventually { model.isSaving })
        open(second)
        _ = await save.value
        #expect(controller.undoHandoff.pendingCount == 0)
        #expect(await second.inboxTitles().isEmpty)
    }

    @Test("Undo and Redo of the previous account leave the window, and waiting saves are dropped")
    func undoEndsWithTheAccount() async throws {
        open(first)
        let window = UndoManager()
        try await save("Taken by a window")
        takeSaves(into: window)
        try await save("Undone")
        takeSaves(into: window)
        try await save("Still waiting")
        #expect(controller.undoHandoff.pendingCount == 1)
        // The reversal is queued and starts only once this test suspends.
        window.undo()
        #expect(window.canUndo)
        #expect(window.canRedo)

        open(second)
        #expect(!window.canUndo)
        #expect(!window.canRedo)
        #expect(controller.undoHandoff.pendingCount == 0)
        #expect(controller.undoScope == nil)
        for _ in 0..<20 { await Task.yield() }
        #expect(await first.inboxTitles() == ["Still waiting", "Taken by a window", "Undone"])

        // The new account's saves can be undone.
        try await save("Second account")
        takeSaves(into: window)
        #expect(window.canUndo)
        controller.close()
    }

    // MARK: - Helpers

    /// What `AppAccounts` does when the account's repository changes; `nil` signs out.
    private func open(_ account: Account?) {
        bridge.follow(account?.repository)
        drafts.use(account?.draft ?? InMemoryQuickAddDraftStore())
    }

    private func presentForm() async throws -> QuickAddModel {
        await controller.present(from: .menu)
        #expect(controller.panel?.isVisible == true)
        #expect(controller.shownContent == .form)
        return try #require(controller.session?.model)
    }

    private func save(_ title: String) async throws {
        let model = try await presentForm()
        model.title = title
        #expect(await model.save())
    }

    /// As the active window does (`quickAddHost(_:)`).
    private func takeSaves(into undoManager: UndoManager) {
        for entry in controller.undoHandoff.take() {
            QuickAddUndoTarget(undo: entry.undo, undoManager: undoManager, scope: controller.undoScope)
                .register(entry.saved.id)
        }
    }

    private func expectClosed(sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(controller.panel?.isVisible == false, sourceLocation: sourceLocation)
        #expect(controller.panel?.contentViewController == nil, sourceLocation: sourceLocation)
        #expect(controller.shownContent == nil, sourceLocation: sourceLocation)
        #expect(controller.session == nil, sourceLocation: sourceLocation)
    }

    /// For the projects, which arrive from the repository's stream.
    private func eventually(_ condition: () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now.advanced(by: .seconds(10))
        while !condition(), ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(5))
        }
        return condition()
    }
}

/// An account with one project and an empty Inbox.
@MainActor
private struct Account {
    let repository: FixtureRepository
    let draft = InMemoryQuickAddDraftStore()

    init(_ name: String, latency: Duration = .zero) {
        repository = FixtureRepository(projects: [Project(id: ProjectID(name), name: name)], latency: latency)
    }

    func inboxTitles() async -> [String] {
        var lists = repository.inbox().makeAsyncIterator()
        return (await lists.next() ?? []).map(\.title).sorted()
    }
}

@MainActor
private final class NoRegistrar: GlobalShortcutRegistrar {
    func register(_ shortcut: GlobalShortcut) -> Bool { true }
    func unregister() {}
}
#endif
