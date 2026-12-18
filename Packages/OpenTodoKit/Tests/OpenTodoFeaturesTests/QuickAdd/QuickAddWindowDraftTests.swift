import Foundation
import OpenTodoFeatures
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoRepository
import Testing

/// Quick Add in several windows (iPad and Mac) on the app's one draft store (audit E-8).
/// Invented data only.
@Suite("Quick Add: one draft per window")
@MainActor
struct QuickAddWindowDraftTests {
    let repository = makeRepository()

    /// A window's Quick Add on `store`, as `QuickAddModel.forApp(lists:)` builds it.
    private func window(_ store: any QuickAddDraftStore, lists: TaskLists) -> QuickAddModel {
        QuickAddModel(
            repository: repository, projects: lists.projects, store: store,
            calendar: Fixtures.referenceCalendar, now: { Fixtures.referenceDate })
    }

    @Test("Each window keeps its own draft; none takes, overwrites or removes another's")
    func ownDrafts() async throws {
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }
        let base = InMemoryQuickAddDraftStore()
        let store = CoalescingQuickAddDraftStore(base, delay: .seconds(60))
        let first = window(store, lists: lists)
        first.present(in: .inbox)
        first.title = "Buy milk"

        // A window opened meanwhile does not show the first window's text.
        let second = window(store, lists: lists)
        #expect(second.title.isEmpty)
        // Opening its Quick Add elsewhere removes nothing.
        second.present(in: .today)
        #expect(store.load()?.title == "Buy milk")
        second.title = "Call the plumber"
        #expect(first.title == "Buy milk")
        #expect(first.draft.commandID != second.draft.commandID)

        #expect(await second.save())
        let plumber = try #require(second.lastSaved)
        #expect(second.title.isEmpty, "The first window's draft stays there")
        // The first window's draft is on the device again, so it survives the app ending.
        store.flush()
        #expect(base.draft?.title == "Buy milk")

        #expect(await first.save())
        let milk = try #require(first.lastSaved)
        #expect(store.load() == nil)
        #expect(milk.id != plumber.id)
        #expect(await repository.taskSnapshot(milk.task.id)?.title == "Buy milk")
        #expect(await repository.taskSnapshot(plumber.task.id)?.title == "Call the plumber")
    }

    @Test("A closed window's draft opens in the next Quick Add that has nothing typed")
    func closedWindow() {
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }
        let store = InMemoryQuickAddDraftStore()
        var first: QuickAddModel? = window(store, lists: lists)
        first?.present(in: .inbox)
        first?.title = "Buy milk"
        let second = window(store, lists: lists)
        #expect(second.title.isEmpty)

        first = nil
        second.present(in: .inbox)
        #expect(second.title == "Buy milk")
    }
}
