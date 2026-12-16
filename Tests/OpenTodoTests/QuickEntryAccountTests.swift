#if os(macOS)
import Foundation
import OpenTodoFeatures
import OpenTodoModel
import OpenTodoRepository
import Testing
@testable import OpenTodo

@MainActor
struct QuickEntryAccountTests {
    private func waitFor(_ condition: () -> Bool) async throws {
        for _ in 0..<200 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(condition())
    }

    @Test func switchWithOpenPanelAndConflictedNote() async throws {
        let task = TaskItem(id: "note", title: "Test", notes: "Original", createdAt: Date())
        let first = FixtureRepository(projects: [Project(id: "a", name: "First")], tasks: [task])
        let second = FixtureRepository(projects: [Project(id: "b", name: "Second")], tasks: [task])
        let bridge = QuickAddIntentBridge()
        let controller = QuickEntryController(
            bridge: bridge, draftStore: { InMemoryQuickAddDraftStore() },
            shortcut: QuickEntryShortcutModel(store: InMemoryQuickEntryShortcutStore(), registrar: NoRegistrar()))
        defer { bridge.follow(nil) }
        bridge.follow(first)
        let lists = TaskLists(repository: first)
        let detail = lists.detailModel("note")
        let observation = Task { await detail.run() }
        defer { observation.cancel() }
        try await waitFor { detail.phase == .loaded }
        detail.notesDraft = "Private edit"
        var remote = task
        remote.notes = "Remote edit"
        await first.receiveRevision(remote)
        try await waitFor { detail.noteConflict != nil }
        await detail.commitNotes()

        await controller.present(from: .menu)
        let old = try #require(controller.session?.model)
        try await waitFor { old.projectOptions.map(\.id) == ["a"] }
        old.title = "First draft"
        #expect(controller.panel?.isVisible == true)
        bridge.follow(second)
        #expect(controller.panel?.isVisible != true)
        #expect(controller.session?.model == nil)
        #expect(await !old.save())
        #expect(TaskLists(repository: second).noteDrafts.draft(of: "note") == nil)

        await controller.present(from: .menu)
        let current = try #require(controller.session?.model)
        try await waitFor { current.projectOptions.map(\.id) == ["b"] }
        #expect(current.title.isEmpty)
        current.title = "Second task"
        #expect(await current.save())
        #expect(await first.allTasks().map(\.id) == ["note"])
        #expect(await first.task("note")?.notes == "Remote edit")
        #expect(await second.allTasks().map(\.title).sorted() == ["Second task", "Test"])
        #expect(controller.undoHandoff.pendingCount == 1)

        await controller.present(from: .menu)
        current.title = "Before sign-out"
        bridge.follow(nil)
        #expect(controller.panel?.isVisible != true)
        #expect(controller.undoHandoff.pendingCount == 0)
        #expect(await !current.save())
        #expect(await second.allTasks().map(\.title).sorted() == ["Second task", "Test"])
    }
}
#endif
