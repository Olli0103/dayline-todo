import Foundation
import OpenTodoFeatures
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoRepository
import Testing

typealias L = Fixtures.SampleLabel

/// The English sample dataset with its sections and labels, at the reference date.
func makeRepositoryWithSections() -> FixtureRepository {
    let data = Fixtures.sample(.english)
    return FixtureRepository(
        projects: data.projects,
        tasks: data.tasks,
        sections: data.sections,
        labels: data.labels,
        calendar: Fixtures.referenceCalendar,
        now: { Fixtures.referenceDate }
    )
}

@Suite("Projects tab, project and label screen models")
@MainActor
struct ProjectsModelsTests {
    @Test("Projects tab: projects with their counts, then labels with their open tasks")
    func overview() async {
        let (lists, run) = makeLists(makeRepositoryWithSections())
        defer { run.cancel() }
        let model = lists.projectsOverviewModel()
        // Nothing has arrived before the model observes.
        #expect(!model.hasLoadedEverything)
        let observe = Task { await model.run() }
        defer { observe.cancel() }

        #expect(await eventually { model.phase == .content && lists.counts.counts.count(for: P.work.en) > 0 })
        #expect(model.items.map(\.id) == [P.home.en, P.work.en, P.garden.en])
        // Home's deferred shed counts (issue #152).
        #expect(model.items.map(\.openCount) == [6, 10, 0])
        #expect(model.items[0].children.map(\.id) == [P.longName.en])
        #expect(model.parentName(of: model.items[0].children[0].project) == "Home")
        #expect(model.parentName(of: model.items[0].project) == nil)

        #expect(await eventually { model.labelCount(for: L.errands.id(.english)) != nil })
        #expect(model.labels.map(\.id) == [L.errands, .phone, .waiting].map { $0.id(.english) })
        #expect(await eventually { model.labelCount(for: L.phone.id(.english)) != nil })
        #expect(model.labelCount(for: L.errands.id(.english)) == 1)
        #expect(model.labelCount(for: L.phone.id(.english)) == 0)
        // Projects, progress and every label's count: what a snapshot waits for.
        #expect(await eventually { model.hasLoadedEverything })
        #expect(model.items.allSatisfy { $0.progress != nil })
        #expect(model.labels.allSatisfy { model.labelCount(for: $0.id) != nil })

        let ids = [P.home, .longName, .work, .garden].map(\.en.rawValue) + model.labels.map(\.id.rawValue)
        #expect(model.rowIDs == ids)
    }

    @Test("Counts follow changes: completing a task lowers its project's and label's count")
    func countsFollowChanges() async {
        let (lists, run) = makeLists(makeRepositoryWithSections())
        defer { run.cancel() }
        let model = lists.projectsOverviewModel()
        let observe = Task { await model.run() }
        defer { observe.cancel() }
        let errands = L.errands.id(.english)
        #expect(await eventually { model.labelCount(for: errands) == 1 })
        #expect(await eventually { lists.inbox.tasks.contains { $0.id == T.buyMilk.en } })

        let milk = lists.inbox.tasks.first { $0.id == T.buyMilk.en }!
        await lists.inbox.toggleCompletion(of: milk)
        #expect(await eventually { model.labelCount(for: errands) == 0 })

        #expect(await eventually { model.items.first?.openCount == 6 })
        let project = lists.projectSectionsModel(P.home.en, calendar: Fixtures.referenceCalendar)
        let observeProject = Task { await project.run() }
        defer { observeProject.cancel() }
        #expect(await eventually { project.phase == .content })
        let passport = project.tasks.first { $0.id == T.renewPassport.en }!
        await project.toggleCompletion(of: passport)
        #expect(await eventually { model.items.first?.openCount == 5 })
    }

    @Test("Empty: no projects and no labels")
    func empty() async {
        let (lists, run) = makeLists(makeRepository(empty: true))
        defer { run.cancel() }
        let model = lists.projectsOverviewModel()
        let observe = Task { await model.run() }
        defer { observe.cancel() }
        #expect(await eventually { model.phase == .empty && model.hasLoadedLabels })
        #expect(model.items.isEmpty && model.labels.isEmpty && model.rowIDs.isEmpty)
    }

    @Test("Project screen: No section first, then the sections with counts; sorting reorders inside them")
    func projectScreen() async {
        let (lists, run) = makeLists(makeRepositoryWithSections())
        defer { run.cancel() }
        let model = lists.projectSectionsModel(P.work.en, calendar: Fixtures.referenceCalendar)
        let observe = Task { await model.run() }
        defer { observe.cancel() }

        #expect(await eventually { model.phase == .content && model.project != nil })
        #expect(model.sections.map(\.section?.name) == [nil, "Meetings", "Planning"])
        #expect(model.sections.map(\.count) == [7, 3, 0])
        #expect(model.sections.allSatisfy { $0.showsHeading })
        #expect(model.tasks.count == 10)
        #expect(model.subprojects.isEmpty)
        #expect(!model.isMissing)

        let manual = model.sections[0].tasks.map(\.id)
        model.sort = .priority
        #expect(model.sections[0].tasks.first?.id == T.expenseReport.en)
        #expect(Set(model.sections[0].tasks.map(\.id)) == Set(manual))
        model.sort = .manual
        #expect(model.sections[0].tasks.map(\.id) == manual)

        // Completing a task in a section lowers that heading's count.
        let standUp = model.sections[1].tasks.first { $0.id == T.standUpNotes.en }!
        await model.toggleCompletion(of: standUp)
        #expect(await eventually { model.sections.map(\.count) == [7, 2, 0] })
        #expect(lists.undo.toast != nil)
    }

    @Test("Project screen lists sub-projects; an unknown project is missing")
    func subprojectsAndMissing() async {
        let (lists, run) = makeLists(makeRepositoryWithSections())
        defer { run.cancel() }
        let home = lists.projectSectionsModel(P.home.en)
        let gone = lists.projectSectionsModel("deleted-elsewhere")
        let observe = Task {
            async let a: Void = home.run()
            async let b: Void = gone.run()
            _ = await (a, b)
        }
        defer { observe.cancel() }

        #expect(await eventually { home.phase == .content && lists.projects.hasLoaded })
        #expect(home.subprojects.map(\.id) == [P.longName.en])
        #expect(home.subprojects.map(\.depth) == [0])
        // Home has an empty section, so its tasks get a "No section" heading.
        #expect(home.sections.map(\.section?.id) == [nil, Fixtures.SampleSection.longName.id(.english)])
        #expect(home.sections[0].showsHeading)

        #expect(await eventually { gone.isMissing })
        #expect(gone.sections.isEmpty)
    }

    @Test("Label screen: the open tasks with the label; a deleted label is missing")
    func labelScreen() async {
        let repository = makeRepositoryWithSections()
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }
        let errands = lists.labelTasksModel(L.errands.id(.english))
        let phone = lists.labelTasksModel(L.phone.id(.english))
        let unknown = lists.labelTasksModel("no-such-label")
        let observe = Task {
            async let a: Void = errands.run()
            async let b: Void = phone.run()
            async let c: Void = unknown.run()
            _ = await (a, b, c)
        }
        defer { observe.cancel() }

        #expect(await eventually { errands.phase == .content && errands.label != nil })
        #expect(errands.tasks.map(\.id) == [T.buyMilk.en])
        #expect(errands.label?.name == "Errands")
        #expect(!errands.isMissing)

        #expect(await eventually { phone.phase == .empty && phone.hasLoadedLabels })
        #expect(!phone.isMissing)

        #expect(await eventually { unknown.isMissing })

        await errands.toggleCompletion(of: errands.tasks[0])
        #expect(await eventually { errands.tasks.isEmpty })
        await lists.undo.undo()
        #expect(await eventually { errands.tasks.map(\.id) == [T.buyMilk.en] })
    }
}
