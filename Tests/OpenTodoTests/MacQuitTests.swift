#if os(macOS)
import AppKit
import OpenTodoFeatures
import OpenTodoModel
import OpenTodoRepository
import Testing
@testable import OpenTodo

/// Quit waits for the text in the task details (audit P0-2). Invented data only.
@MainActor
struct MacQuitTests {
    struct DiskFull: Error {}

    private func waitFor(_ condition: () -> Bool) async throws {
        for _ in 0..<500 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(condition())
    }

    /// An open detail of one task, on a store whose file can't be written when `isFull`.
    private func open(
        _ repository: FixtureRepository, isFull: Bool = false
    ) async throws -> (TaskEditDraftStore, TaskDetailModel, Task<Void, Never>) {
        var files = QuickAddDraftFiles()
        files.read = { _ in throw CocoaError(.fileReadNoSuchFile) }
        files.write = { _, _ in if isFull { throw DiskFull() } }
        let store = TaskEditDraftStore(file: URL(fileURLWithPath: "/nonexistent/drafts.json"), files: files)
        let detail = TaskLists(repository: repository, editDrafts: store).detailModel("task")
        let run = Task { await detail.run() }
        try await waitFor { detail.phase == .loaded }
        return (store, detail, run)
    }

    private func makeRepository() -> FixtureRepository {
        FixtureRepository(
            projects: [], tasks: [TaskItem(id: "task", title: "Plan the garden", createdAt: Date())])
    }

    @Test func quitsAtOnceWithoutUnsavedText() async throws {
        let (store, _, run) = try await open(makeRepository())
        defer { run.cancel() }
        let quit = MacQuit(reply: { _ in Issue.record("no reply is due") }, quitsAnyway: { false })
        #expect(quit.shouldTerminate(saving: store) == .terminateNow)
        #expect(quit.shouldTerminate(saving: nil) == .terminateNow)
    }

    @Test func savesBeforeItQuits() async throws {
        let repository = makeRepository()
        let (store, detail, run) = try await open(repository)
        defer { run.cancel() }
        detail.titleDraft = "Plan the herb garden"
        detail.subtaskDraft = "Buy a hose"
        var replies: [Bool] = []
        let quit = MacQuit(
            reply: { replies.append($0) },
            quitsAnyway: {
                Issue.record("nothing is lost")
                return false
            })
        #expect(quit.shouldTerminate(saving: store) == .terminateLater)
        // ⌘Q again while it waits.
        #expect(quit.shouldTerminate(saving: store) == .terminateLater)
        try await waitFor { !replies.isEmpty }
        #expect(replies == [true])
        #expect(await repository.allTasks().map(\.title).sorted() == ["Buy a hose", "Plan the herb garden"])
    }

    @Test(arguments: [true, false])
    func asksWhenTextWouldBeLost(quitsAnyway: Bool) async throws {
        let repository = makeRepository()
        await repository.setFailure(.throwing(.offline))
        let (store, detail, run) = try await open(repository, isFull: true)
        defer { run.cancel() }
        detail.titleDraft = "Plan the herb garden"
        var replies: [Bool] = []
        let quit = MacQuit(reply: { replies.append($0) }, quitsAnyway: { quitsAnyway })
        #expect(quit.shouldTerminate(saving: store) == .terminateLater)
        try await waitFor { !replies.isEmpty }
        #expect(replies == [quitsAnyway])
        #expect(detail.titleDraft == "Plan the herb garden")
    }

    /// The hook is installed: SwiftUI's own delegate passes the question on.
    @Test func appDelegateAnswersQuit() throws {
        let delegate = try #require(NSApplication.shared.delegate)
        #expect(delegate.applicationShouldTerminate?(NSApplication.shared) == .terminateNow)
    }
}
#endif
