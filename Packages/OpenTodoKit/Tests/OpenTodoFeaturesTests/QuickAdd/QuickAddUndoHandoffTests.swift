import Foundation
import OpenTodoFeatures
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoRepository
import Testing

/// The Mac's Quick Entry panel hands its saves to a window's undo stack (issue #106).
@Suite("Quick Add undo handoff")
@MainActor
struct QuickAddUndoHandoffTests {
    let repository = makeRepository()
    let store = InMemoryQuickAddDraftStore()

    /// A Quick Add model like the panel's: its own model on the account's repository.
    private func makeModel() -> (QuickAddModel, TaskLists, Task<Void, Never>) {
        let (lists, run) = makeLists(repository)
        let model = QuickAddModel(
            repository: repository, projects: lists.projects, store: store,
            calendar: Fixtures.referenceCalendar, now: { Fixtures.referenceDate })
        return (model, lists, run)
    }

    private func save(_ title: String, with model: QuickAddModel) async -> QuickAddSavedTask? {
        model.present(in: .inbox)
        model.title = title
        guard await model.save() else { return nil }
        return model.lastSaved
    }

    // MARK: - onSave

    @Test("onSave gets every saved task once, and nothing for a blank or failed save")
    func onSaveReportsSaves() async {
        let (model, _, run) = makeModel()
        defer { run.cancel() }
        let recorder = SaveRecorder()
        model.onSave = { recorder.saves.append($0) }

        model.present(in: .inbox)
        model.title = "   "
        #expect(await !model.save())
        #expect(recorder.saves.isEmpty)

        await repository.setFailure(.throwingOnce(.offline))
        model.title = "Buy milk"
        #expect(await !model.save())
        #expect(recorder.saves.isEmpty)

        #expect(await model.save())
        let saved = model.lastSaved
        #expect(saved != nil)
        #expect(recorder.saves == [saved].compactMap { $0 })
    }

    // MARK: - Handoff

    @Test("Saves wait for a window, oldest first, and only one window takes them")
    func takeOnce() async {
        let (model, _, run) = makeModel()
        defer { run.cancel() }
        let handoff = QuickAddUndoHandoff()
        handoff.collectSaves(of: model)
        #expect(handoff.pendingCount == 0)
        #expect(handoff.take().isEmpty)

        let milk = await save("Buy milk", with: model)
        #expect(handoff.pendingCount == 1)
        let bread = await save("Buy bread", with: model)
        #expect(handoff.pendingCount == 2)

        let taken = handoff.take()
        #expect(taken.map(\.saved) == [milk, bread].compactMap { $0 })
        #expect(handoff.pendingCount == 0)
        #expect(handoff.take().isEmpty, "A second window gets nothing")

        let eggs = await save("Buy eggs", with: model)
        #expect(handoff.pendingCount == 1)
        #expect(handoff.take().map(\.saved) == [eggs].compactMap { $0 })
    }

    @Test("Undo of a handed-off save removes the task; undoing the undo brings it back")
    func undoAndRedo() async {
        let (model, lists, run) = makeModel()
        defer { run.cancel() }
        let handoff = QuickAddUndoHandoff()
        handoff.collectSaves(of: model)
        let saved = await save("Buy milk", with: model)
        let entry = handoff.take().first
        #expect(entry?.saved == saved)
        guard let entry, let saved else { return }
        #expect(await eventually { lists.inbox.tasks.contains { $0.id == saved.task.id } })

        // Edit › Undo Add Task in the window.
        let inverse = await entry.undo(saved.id)
        #expect(inverse != nil)
        #expect(await repository.task(saved.task.id)?.isDeleted ?? true)
        #expect(await eventually { !lists.inbox.tasks.contains { $0.id == saved.task.id } })

        // Edit › Redo Add Task: undo the inverse.
        guard let inverse else { return }
        #expect(await entry.undo(inverse) != nil)
        #expect(await eventually { lists.inbox.tasks.contains { $0.id == saved.task.id } })
    }

    @Test("A failed undo of a handed-off save keeps the task")
    func failedUndo() async {
        let (model, _, run) = makeModel()
        defer { run.cancel() }
        let handoff = QuickAddUndoHandoff()
        handoff.collectSaves(of: model)
        let saved = await save("Buy milk", with: model)
        guard let entry = handoff.take().first, let saved else {
            Issue.record("Nothing was handed off")
            return
        }
        await repository.setFailure(.throwingOnce(.offline))
        #expect(await entry.undo(saved.id) == nil)
        #expect(model.undoFailure == .error(.offline))
        #expect(await repository.task(saved.task.id)?.isDeleted == false)
    }

    @Test("Discarded saves are not offered for undo, and the tasks stay")
    func discardPending() async {
        let (model, _, run) = makeModel()
        defer { run.cancel() }
        let handoff = QuickAddUndoHandoff()
        handoff.collectSaves(of: model)
        let saved = await save("Buy milk", with: model)
        #expect(handoff.pendingCount == 1)

        handoff.discardPending()
        #expect(handoff.pendingCount == 0)
        #expect(handoff.take().isEmpty)
        if let saved {
            #expect(await repository.task(saved.task.id)?.isDeleted == false)
        }
    }

    @Test("Each model's saves are undone through that model")
    func savesOfSeveralModels() async {
        let (first, _, firstRun) = makeModel()
        let (second, _, secondRun) = makeModel()
        defer {
            firstRun.cancel()
            secondRun.cancel()
        }
        let handoff = QuickAddUndoHandoff()
        handoff.collectSaves(of: first)
        handoff.collectSaves(of: second)
        let milk = await save("Buy milk", with: first)
        let bread = await save("Buy bread", with: second)
        let taken = handoff.take()
        #expect(taken.map(\.saved) == [milk, bread].compactMap { $0 })
        guard taken.count == 2, let milk, let bread else { return }

        #expect(await taken[1].undo(bread.id) != nil)
        #expect(second.lastSaved == nil, "The model that saved it knows it was undone")
        #expect(first.lastSaved == milk)
        #expect(await repository.task(bread.task.id)?.isDeleted ?? true)
        #expect(await repository.task(milk.task.id)?.isDeleted == false)
    }
}

@MainActor
private final class SaveRecorder {
    var saves: [QuickAddSavedTask] = []
}
