import Foundation
import OpenTodoFeatures
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoRepository
import Testing

@MainActor
@Suite("Project section capture")
struct SectionCaptureTests {
    let project = Fixtures.SampleProject.work.id(.english)
    let section = ProjectSection(
        id: Fixtures.SampleSection.planning.id(.english), name: "Planning",
        projectID: Fixtures.SampleProject.work.id(.english), position: 2)

    @Test("An empty project keeps its headings, and a new task lands in its section")
    func emptySection() async throws {
        let repository = FixtureRepository(projects: Fixtures.sample(.english).projects, tasks: [], sections: [section])
        let lists = TaskLists(repository: repository)
        let model = lists.projectSectionsModel(project)
        let run = Task { await model.run() }
        defer { run.cancel() }
        #expect(await eventually { model.phase == .content })
        let item = try #require(model.sections.first)
        let add = QuickAddModel(repository: repository, projects: lists.projects, store: InMemoryQuickAddDraftStore())
        add.presentInline(in: project, section: section)
        #expect(!add.showsModal && add.isPresented)
        add.title = "Review"
        #expect(await add.save())
        #expect(await eventually { model.sections.first?.tasks.first?.title == "Review" })
        #expect(model.sections.first?.tasks.first?.sectionID == section.id)
        model.toggle(item)
        #expect(model.visibleTasks(in: lists.tree).isEmpty)
        #expect(model.sections.first?.count == 1)
        model.toggle(item)
        #expect(model.visibleTasks(in: lists.tree).count == 1)
        #expect(await add.undoLastSave())
        #expect(await eventually { model.sections.first?.count == 0 })
        #expect(model.phase == .content)
        add.present(in: .project(project))
        #expect(add.showsModal && add.draft.section == nil)
    }

    @Test("Losing write access during capture keeps the text and prevents new inline edits")
    func viewerAccess() async {
        let repository = makeRepositoryWithSections()
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }
        let add = QuickAddModel(repository: repository, projects: lists.projects, store: InMemoryQuickAddDraftStore())
        add.team = lists.team
        add.presentInline(in: project, section: section)
        add.title = "Do not send"
        let viewer = ProjectMembership(projectID: project, role: .viewer)
        await repository.setTeam(Team(me: "viewer", memberships: [viewer]))
        #expect(await eventually { lists.team.isReadOnly(project) })
        #expect(await add.save() == false)
        #expect(add.failure == .sectionUnavailable)
        #expect(add.title == "Do not send")
        // The inline editor is gone with the right to write: the sheet has the draft at once.
        #expect(add.showsModal && add.title == "Do not send")
        add.leaveInlineEditor(in: project)
        #expect(add.showsModal, "Leaving the project's screen doesn't close the sheet")
        add.isPresented = false
        add.presentInline(in: project, section: section)
        #expect(!add.isPresented)
        #expect(add.presentRestoredDraft())
        #expect(add.showsModal && add.title == "Do not send")
    }

    @Test("A missing section keeps the draft until the user picks a valid destination")
    func staleSection() async {
        let repository = makeRepository()
        let lists = TaskLists(repository: repository)
        let add = QuickAddModel(repository: repository, projects: lists.projects, store: InMemoryQuickAddDraftStore())
        add.presentInline(in: project, section: section)
        add.title = "Offline draft"
        #expect(await add.save() == false)
        #expect(add.failure == .sectionUnavailable)
        #expect(add.title == "Offline draft" && add.isPresented)
        add.projectID = nil
        #expect(await add.save())
        #expect(add.lastSaved?.task.sectionID == nil)
    }

    @Test("An edited section draft survives navigation, relaunch and another add request")
    func restore() throws {
        let repository = makeRepositoryWithSections()
        let lists = TaskLists(repository: repository)
        let store = InMemoryQuickAddDraftStore()
        do {
            // The capture of a launch that ends.
            let add = QuickAddModel(repository: repository, projects: lists.projects, store: store)
            add.presentInline(in: project, section: section)
            add.title = "Keep this"
            add.leaveInlineEditor(in: project)
        }
        let data = try JSONEncoder().encode(try #require(store.load()))
        let draft = try JSONDecoder().decode(QuickAddDraft.self, from: data)
        #expect(draft.task(createdAt: Date()).sectionID == section.id)
        let restored = QuickAddModel(repository: repository, projects: lists.projects, store: store)
        restored.presentInline(in: project, section: nil)
        #expect(restored.showsModal && restored.title == "Keep this")
        #expect(restored.draft.section == section)
        restored.projectID = nil
        #expect(restored.draft.task(createdAt: Date()).sectionID == nil)
        restored.discard()
        restored.presentInline(in: Fixtures.SampleProject.home.id(.english), section: section)
        #expect(!restored.isPresented)
    }
}
