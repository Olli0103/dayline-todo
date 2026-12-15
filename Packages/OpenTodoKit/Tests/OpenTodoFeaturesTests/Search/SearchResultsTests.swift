import Foundation
import OpenTodoFeatures
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoRepository
import Testing

@Suite("Search: groups, project matches, Go to and Add as task")
@MainActor
struct SearchResultsTests {
    // MARK: - Matching

    @Test("Project names match by word start, ignoring case and diacritics")
    func matching() {
        let terms = SearchMatching.terms("  GAR  ")
        #expect(terms == ["gar"])
        #expect(SearchMatching.matches("Garden", terms: terms))
        #expect(SearchMatching.matches("The old garden", terms: terms))
        #expect(!SearchMatching.matches("Vineyard", terms: terms), "Only word starts match")
        #expect(SearchMatching.matches("Bauernhausküche", terms: SearchMatching.terms("bauernhauskuche")))
        #expect(SearchMatching.matches("Café Plans", terms: SearchMatching.terms("cafe pl")))
        #expect(
            !SearchMatching.matches("Café Plans", terms: SearchMatching.terms("cafe work")), "Every word must match")
        #expect(!SearchMatching.matches("Garden", terms: SearchMatching.terms("   ")), "A blank query matches nothing")
    }

    @Test("Matching projects keep the Projects list's order and name a sub-project's parent")
    func projectMatches() {
        let home = Project(id: "home", name: "Home", position: 1)
        let kitchen = Project(id: "kitchen", name: "Kitchen garden", position: 1, parentID: "home")
        let garden = Project(id: "garden", name: "Garden", position: 2)
        let work = Project(id: "work", name: "Work", position: 3)
        let rows = ProjectsModel.hierarchy(of: [work, garden, kitchen, home])

        let found = SearchMatching.projects(matching: "garden", in: rows)
        #expect(found.map(\.id) == ["kitchen", "garden"])
        #expect(found.map(\.parentName) == ["Home", nil])
        #expect(SearchMatching.projects(matching: "", in: rows).isEmpty)
    }

    @Test("Go to offers the first top-level projects in list order")
    func goTo() {
        var projects = (1...8).map { Project(id: ProjectID("p\($0)"), name: "P\($0)", position: Double($0)) }
        projects.append(Project(id: "child", name: "Child", position: 0, parentID: "p1"))
        let rows = ProjectsModel.hierarchy(of: projects)
        let goTo = SearchMatching.goToProjects(in: rows, limit: 5)
        #expect(goTo.map(\.id) == ["p1", "p2", "p3", "p4", "p5"], "Sub-projects are left out")
        #expect(SearchMatching.goToProjects(in: rows, limit: 0).isEmpty)
        #expect(SearchMatching.goToProjects(in: [], limit: 5).isEmpty)
    }

    // MARK: - Groups

    @Test("Groups run tasks, projects, then Add as task; empty groups are left out")
    func groups() {
        let task = TaskItem(id: "t", title: "Paint the garden shed", createdAt: Fixtures.referenceDate)
        let project = SearchProjectResult(project: Project(id: "g", name: "Garden", position: 1))

        let both = SearchResults(query: "garden", tasks: [task], projects: [project])
        #expect(both.groups == [.tasks, .projects, .addTask])
        #expect(!both.isNothingFound)
        #expect(both.addTaskTitle == "garden")

        #expect(SearchResults(query: "garden", tasks: [], projects: [project]).groups == [.projects, .addTask])
        #expect(SearchResults(query: "garden", tasks: [task], projects: []).groups == [.tasks, .addTask])

        let none = SearchResults(query: "zzz", tasks: [], projects: [])
        #expect(none.groups == [.addTask], "A failed search still offers the capture")
        #expect(none.isNothingFound)
        #expect(!SearchResults(query: "zzz", tasks: [], projects: [], isSearching: true).isNothingFound)
    }

    @Test("The search model groups the fixture's tasks and projects for a query")
    func modelGroupsResults() async {
        let (lists, run) = makeLists(makeRepository())
        defer { run.cancel() }
        let search = lists.search
        #expect(await eventually { lists.projects.hasLoaded })
        #expect(search.groupedResults == nil, "A blank query shows Go to")
        #expect(search.goToProjects.map(\.id) == [P.home.en, P.work.en, P.garden.en])

        search.query = "  garden "
        #expect(await eventually { search.phase == .results })
        let results = search.groupedResults
        #expect(results?.query == "garden")
        #expect(results?.tasks.map(\.id) == [T.paintShed.en])
        #expect(results?.projects.map(\.id) == [P.garden.en])
        #expect(results?.groups == [.tasks, .projects, .addTask])
        #expect(results?.addTaskTitle == "garden")

        search.query = "zzz-nothing"
        #expect(await eventually { search.phase == .noResults })
        #expect(search.groupedResults?.isNothingFound == true)
        #expect(search.groupedResults?.groups == [.addTask])
    }

    // MARK: - Skipped occurrences (issue #417)

    @Test("Search finds a skipped occurrence as skipped; Undo Skip reopens it through the reopen path")
    func skippedOccurrence() async throws {
        let repository = makeRepository()
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }
        let search = lists.search
        let title = try #require(await repository.task(T.waterVegetables.en)?.title)

        search.query = title
        #expect(await eventually { search.phase == .results })
        let found = try #require(search.groupedResults?.tasks.first { $0.id == T.waterVegetables.en })
        // The status the server sends: `completed_at` and `skipped`. Nothing else decides it.
        #expect(found.isCompleted)
        #expect(found.serverFacts.isSkipped)
        #expect(found.isSkippedOccurrence)
        #expect(BulkSelection([found.id], in: [found]).isAllSkipped)
        #expect(ReopenDecision(for: found, in: .none).isAllowed, "Undo Skip is offered")

        // Undo Skip is the reopen every list has: `completed_at` cleared, `skipped` left.
        await search.toggleCompletion(of: found)
        #expect(await eventually {
            search.groupedResults?.tasks.first { $0.id == T.waterVegetables.en }?.isCompleted == false
        })
        let reopened = try #require(await repository.task(T.waterVegetables.en))
        #expect(!reopened.isCompleted)
        #expect(reopened.serverFacts.isSkipped)
        #expect(!reopened.isSkippedOccurrence, "An open occurrence again, not a skipped one")
        #expect(lists.undo.toast != nil, "The reopen can be undone like any other")
    }

    @Test("A done occurrence, a done task and an open task are not skipped")
    func notSkipped() async throws {
        let repository = makeRepository()
        let done = try #require(await repository.task(T.weeklyReview.en))
        #expect(done.isCompleted && done.isOccurrence && !done.isSkippedOccurrence)
        let plain = try #require(await repository.task(T.waterPlants.en))
        #expect(plain.isCompleted && !plain.isSkippedOccurrence)
        let open = try #require(await repository.task(T.callPlumber.en))
        #expect(!open.isSkippedOccurrence)
        #expect(!BulkSelection([done.id, plain.id], in: [done, plain]).isAllSkipped)
        #expect(!BulkSelection([], in: [done]).isAllSkipped)
    }

    // MARK: - Add as task

    @Test("Add as task opens Quick Add in the Inbox with the query as the title")
    func addAsTaskPrefillsQuickAdd() async {
        let repository = makeRepository()
        let quickAdd = makeQuickAdd(repository)

        quickAdd.present(in: .inbox, title: "  Paint the fence ", from: "search-add-task")
        #expect(quickAdd.isPresented)
        #expect(quickAdd.sourceID == "search-add-task")
        #expect(quickAdd.title == "Paint the fence")
        #expect(quickAdd.draft.context == .inbox)
        #expect(quickAdd.projectID == nil)
        #expect(quickAdd.due == nil)

        #expect(await quickAdd.save())
        let inbox = await repository.inboxSnapshot()
        #expect(inbox.contains { $0.title == "Paint the fence" })
    }

    @Test("Add as task keeps an unsaved draft's title")
    func addAsTaskKeepsDraft() {
        let draft = QuickAddDraft(context: .inbox, title: "Call the plumber")
        let quickAdd = makeQuickAdd(makeRepository(), store: InMemoryQuickAddDraftStore(draft: draft))

        quickAdd.present(in: .inbox, title: "garden")
        #expect(quickAdd.isPresented)
        #expect(quickAdd.title == "Call the plumber")
    }

    @Test("Add as task with a blank query just opens capture")
    func addAsTaskBlankQuery() {
        let quickAdd = makeQuickAdd(makeRepository())

        quickAdd.present(in: .inbox, title: "   ")
        #expect(quickAdd.isPresented)
        #expect(quickAdd.title.isEmpty)
        #expect(!quickAdd.isEdited)
    }

    private func makeQuickAdd(
        _ repository: FixtureRepository,
        store: InMemoryQuickAddDraftStore = InMemoryQuickAddDraftStore()
    ) -> QuickAddModel {
        let projects = ProjectsModel(repository: repository, status: StatusModel(repository: repository))
        return QuickAddModel(
            repository: repository, projects: projects, store: store,
            calendar: Fixtures.referenceCalendar, now: { Fixtures.referenceDate })
    }
}
