import Foundation
import OpenTodoFeatures
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoRepository
import Testing

@Suite("Quick Add: opening with a title")
@MainActor
struct QuickAddPrefillTests {
    let repository = makeRepository()

    private var today: CalendarDay { CalendarDay(Fixtures.referenceDate, in: Fixtures.referenceCalendar) }

    private func makeModel(store: InMemoryQuickAddDraftStore) -> QuickAddModel {
        let projects = ProjectsModel(repository: repository, status: StatusModel(repository: repository))
        return QuickAddModel(
            repository: repository, projects: projects, store: store,
            calendar: Fixtures.referenceCalendar, now: { Fixtures.referenceDate })
    }

    @Test("Without a draft, the title is set (trimmed) in the given context and stored")
    func emptyDraftGetsTitle() async {
        let store = InMemoryQuickAddDraftStore()
        let model = makeModel(store: store)
        let day = today.adding(days: 3)

        model.present(in: .day(day), title: "  Paint the fence \n", from: "upcoming-add")
        #expect(model.isPresented)
        #expect(model.sourceID == "upcoming-add")
        #expect(model.title == "Paint the fence")
        #expect(model.draft.context == .day(day))
        #expect(model.due == .allDay(day))
        #expect(model.isEdited, "A prefilled title counts as an edit, so closing asks first")
        #expect(store.draft?.title == "Paint the fence", "The prefilled draft survives termination")

        #expect(await model.save())
        #expect(model.lastSaved?.task.title == "Paint the fence")
        #expect(model.lastSaved?.task.due == .allDay(day))
    }

    @Test("An unsaved draft's title is kept and nothing else changes it")
    func unsavedDraftIsKept() {
        let draft = QuickAddDraft(context: .inbox, title: "Call the plumber")
        let store = InMemoryQuickAddDraftStore(draft: draft)
        let model = makeModel(store: store)
        let savesBefore = store.saveCount

        model.present(in: .inbox, title: "Paint the fence", from: "search-add-task")
        #expect(model.isPresented)
        #expect(model.sourceID == "search-add-task")
        #expect(model.title == "Call the plumber")
        #expect(store.draft?.title == "Call the plumber")
        #expect(store.saveCount == savesBefore, "The stored draft isn't rewritten")
    }

    @Test("A draft with options chosen but no title gets the title and keeps the options")
    func draftWithOptionsGetsTitle() {
        let store = InMemoryQuickAddDraftStore()
        let model = makeModel(store: store)
        model.present(in: .inbox)
        model.priority = 1
        model.isPresented = false

        model.present(in: .today, title: "Paint the fence")
        #expect(model.title == "Paint the fence")
        #expect(model.priority == 1, "A chosen priority is kept")
        #expect(model.due == nil, "A draft with chosen options keeps its context")
    }

    @Test("A blank title just opens capture")
    func blankTitleJustOpens() {
        let store = InMemoryQuickAddDraftStore()
        let model = makeModel(store: store)

        model.present(in: .inbox, title: " \n ")
        #expect(model.isPresented)
        #expect(model.title.isEmpty)
        #expect(!model.isEdited)
        #expect(store.draft == nil)
    }
}
