import Foundation
import OpenTodoFeatures
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoRepository
import Testing

/// Text typed into Quick Add while its task is being written (audit D-9). Invented data only.
@Suite("Quick Add: typing while the task is saved")
@MainActor
struct QuickAddTypingWhileSavingTests {
    /// Quick Add on the sample data, whose writes wait at `gate`.
    private func makeModel(
        _ gate: WriteGate, store: InMemoryQuickAddDraftStore
    ) -> (QuickAddModel, FixtureRepository, Task<Void, Never>) {
        let base = makeRepository()
        let repository = FailingWritesRepository(
            base: base, beforeWrite: { _ in await gate.pass() }, fails: { _ in false })
        let (lists, run) = makeLists(base)
        let model = QuickAddModel(
            repository: repository, projects: lists.projects, store: store,
            calendar: Fixtures.referenceCalendar, now: { Fixtures.referenceDate })
        return (model, base, run)
    }

    @Test("What is typed after the saved line is the next draft")
    func typedAfterTheLine() async {
        let gate = WriteGate()
        let store = InMemoryQuickAddDraftStore()
        let (model, repository, run) = makeModel(gate, store: store)
        defer { run.cancel() }
        model.present(in: .inbox)
        model.title = "Buy milk"
        let saving = Task { await model.save() }
        await gate.reached()
        // Return saved the line; the user goes on typing the next one into the same field.
        model.title = "Buy milk Call the plumber"
        await gate.open()
        #expect(await saving.value)
        #expect(await repository.allTasks().contains { $0.title == "Buy milk" })
        #expect(model.title == "Call the plumber")
        #expect(store.draft?.title == "Call the plumber")
    }

    @Test("A line changed while it is saved stays whole")
    func changedLine() async {
        let gate = WriteGate()
        let store = InMemoryQuickAddDraftStore()
        let (model, repository, run) = makeModel(gate, store: store)
        defer { run.cancel() }
        model.present(in: .inbox)
        model.title = "Buy milk"
        let saving = Task { await model.save() }
        await gate.reached()
        model.title = "Buy oat milk"
        await gate.open()
        #expect(await saving.value)
        #expect(await repository.allTasks().contains { $0.title == "Buy milk" })
        #expect(model.title == "Buy oat milk")
        #expect(store.draft?.title == "Buy oat milk")
    }

    @Test("Nothing typed meanwhile: an empty draft, as before")
    func nothingTyped() async {
        let gate = WriteGate()
        await gate.open()
        let store = InMemoryQuickAddDraftStore()
        let (model, _, run) = makeModel(gate, store: store)
        defer { run.cancel() }
        model.present(in: .inbox)
        model.title = "Buy milk"
        #expect(await model.save())
        #expect(model.title.isEmpty)
        #expect(store.draft == nil)
    }
}
