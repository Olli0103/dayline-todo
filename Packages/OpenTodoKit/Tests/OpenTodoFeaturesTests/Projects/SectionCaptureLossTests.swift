import Foundation
import OpenTodoFeatures
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoRepository
import Testing

/// Inline capture under a project's heading while the heading stops taking tasks: its
/// section is deleted, its project archived, or the user's right to write there taken away.
/// The draft always stays in sight with its text, nothing is saved anywhere the user did not
/// choose, and a heading that takes tasks still gets them.
@MainActor
@Suite("Project section capture when its heading is lost")
struct SectionCaptureLossTests {
    /// What happens to the heading on another device.
    enum Loss: String, CaseIterable, Sendable, CustomTestStringConvertible {
        case sectionDeleted, projectArchived, accessRevoked

        var testDescription: String { rawValue }
        /// The losses that also reach "No section".
        static let ofProject: [Loss] = [.projectArchived, .accessRevoked]
    }

    /// Reads nothing in a line, and answers only once ``open()`` was called: a save waits
    /// here, so a test can change the data while it runs.
    private actor Gate: QuickAddDeviceReading {
        private(set) var isWaiting = false
        private var waiting: CheckedContinuation<Void, Never>?

        func preview(_ line: String) async -> QuickAddParseResult? {
            isWaiting = true
            await withCheckedContinuation { waiting = $0 }
            return nil
        }

        func parse(_ line: String) async throws -> QuickAddParseResult? { nil }

        func open() {
            waiting?.resume()
            waiting = nil
        }
    }

    let project = P.work.en
    let section = ProjectSection(
        id: Fixtures.SampleSection.planning.id(.english), name: "Planning", projectID: P.work.en, position: 2)
    let repository = makeRepositoryWithSections()
    let store = InMemoryQuickAddDraftStore()

    private func makeModel(_ lists: TaskLists, parsing: (any QuickAddParsing)? = nil) -> QuickAddModel {
        let add = QuickAddModel(
            repository: repository, projects: lists.projects, store: store, parsing: parsing,
            // Typing never pauses long enough: only a save reads the line.
            parseDelay: .seconds(3_600), calendar: Fixtures.referenceCalendar, now: { Fixtures.referenceDate })
        add.team = lists.team
        return add
    }

    private func apply(_ loss: Loss) async throws {
        switch loss {
        case .sectionDeleted: try await repository.perform(StructureCommand(.deleteSection(section.id)))
        case .projectArchived: await repository.setArchived(true, of: project)
        case .accessRevoked:
            await repository.setTeam(
                Team(me: "me", memberships: [ProjectMembership(projectID: project, role: .viewer)]))
        }
    }

    private func savedTasks(titled title: String) async -> [TaskItem] {
        await repository.allTasks().filter { $0.title == title }
    }

    // MARK: - While typing

    @Test("The open draft moves to the sheet with its text and options; Inbox saves it once", arguments: Loss.allCases)
    func lostWhileTyping(loss: Loss) async throws {
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }
        #expect(await eventually { lists.projects.hasLoaded })
        let add = makeModel(lists)
        add.presentInline(in: project, section: section)
        add.title = "Plan the offsite"
        add.priority = 2
        #expect(add.isPresented && !add.showsModal)

        try await apply(loss)
        #expect(await eventually { add.showsModal })
        #expect(add.failure == .sectionUnavailable)
        #expect(add.title == "Plan the offsite" && add.priority == 2)
        #expect(add.projectID == project && add.draft.section == section, "Nothing is redirected")
        #expect(store.load()?.title == "Plan the offsite")

        // Add again without choosing: refused, and still there.
        #expect(await add.save() == false)
        #expect(add.showsModal && add.failure == .sectionUnavailable)
        #expect(await savedTasks(titled: "Plan the offsite").isEmpty)

        add.projectID = nil
        #expect(add.failure == nil, "Another target was chosen")
        #expect(await add.save())
        let saved = await savedTasks(titled: "Plan the offsite")
        #expect(saved.count == 1)
        #expect(saved.first?.projectID == nil && saved.first?.sectionID == nil && saved.first?.priority == 2)
        #expect(!add.isPresented && store.load() == nil)
    }

    @Test("“No section” is followed too", arguments: Loss.ofProject)
    func noSectionLost(loss: Loss) async throws {
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }
        #expect(await eventually { lists.projects.hasLoaded })
        let add = makeModel(lists)
        add.presentInline(in: project, section: nil)
        add.title = "Plan the offsite"
        try await apply(loss)
        #expect(await eventually { add.showsModal })
        #expect(add.failure == .projectUnavailable)
        #expect(await add.save() == false)
        #expect(add.title == "Plan the offsite" && add.failure == .projectUnavailable)
        #expect(await savedTasks(titled: "Plan the offsite").isEmpty)
    }

    @Test("An editor without text closes, and other projects' headings open again", arguments: Loss.allCases)
    func uneditedCloses(loss: Loss) async throws {
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }
        #expect(await eventually { lists.projects.hasLoaded })
        let add = makeModel(lists)
        add.presentInline(in: project, section: section)
        try await apply(loss)
        #expect(await eventually { !add.isPresented })
        #expect(add.failure == nil && add.inlineHeading == nil)

        add.presentInline(in: P.home.en, section: nil)
        #expect(add.inlineHeading == .section(P.home.en, nil))
        add.title = "Elsewhere"
        #expect(await add.save())
        #expect(add.lastSaved?.task.projectID == P.home.en && add.lastSaved?.task.sectionID == nil)
    }

    @Test("A draft whose target was changed keeps that target when its heading goes")
    func otherTarget() async throws {
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }
        #expect(await eventually { lists.projects.hasLoaded })
        let add = makeModel(lists)
        add.presentInline(in: project, section: section)
        add.title = "Paint the fence"
        add.projectID = P.home.en
        try await apply(.sectionDeleted)
        #expect(await eventually { add.showsModal })
        #expect(add.failure == nil)
        #expect(await add.save())
        #expect(add.lastSaved?.task.projectID == P.home.en)
    }

    @Test("Choosing the same project again saves without the deleted section")
    func sameProjectWithoutSection() async throws {
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }
        let add = makeModel(lists)
        add.presentInline(in: project, section: section)
        add.title = "Plan the offsite"
        try await apply(.sectionDeleted)
        #expect(await eventually { add.failure == .sectionUnavailable })
        add.projectID = project
        #expect(add.failure == nil && add.draft.section == nil)
        #expect(await add.save())
        let saved = await savedTasks(titled: "Plan the offsite")
        #expect(saved.map(\.projectID) == [project] && saved.map(\.sectionID) == [nil])
    }

    // MARK: - While saving

    @Test("Lost while the save runs: nothing is written and the draft is in the sheet", arguments: Loss.allCases)
    func lostWhileSaving(loss: Loss) async throws {
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }
        #expect(await eventually { lists.projects.hasLoaded })
        let gate = Gate()
        let add = makeModel(lists, parsing: gate)
        add.presentInline(in: project, section: section)
        add.title = "Plan the offsite"
        let save = Task { await add.save() }
        while await !gate.isWaiting { await Task.yield() }
        try await apply(loss)
        await gate.open()

        #expect(await save.value == false)
        #expect(add.showsModal && add.failure == .sectionUnavailable)
        #expect(add.title == "Plan the offsite")
        #expect(await savedTasks(titled: "Plan the offsite").isEmpty)
    }

    @Test("The screen left while a save runs: the save that fails opens the draft, one that works closes it")
    func leftWhileSaving() async throws {
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }
        let gate = Gate()
        let add = makeModel(lists, parsing: gate)
        add.presentInline(in: project, section: section)
        add.title = "Plan the offsite"
        await repository.setFailure(.throwingOnce(.timeout()))
        let failing = Task { await add.save() }
        while await !gate.isWaiting { await Task.yield() }
        add.leaveInlineEditor(in: project)
        #expect(add.isPresented, "The running save decides")
        await gate.open()
        #expect(await failing.value == false)
        #expect(add.showsModal && add.failure == .error(.timeout()) && add.title == "Plan the offsite")

        // The line was read: the next save doesn't wait at the gate.
        #expect(await add.save())
        #expect(!add.isPresented)
        #expect(await savedTasks(titled: "Plan the offsite").map(\.sectionID) == [section.id])
    }

    // MARK: - What is checked at the save

    @Test("The stored data decides, also before the window's lists know", arguments: Loss.allCases, [true, false])
    func staleWindow(loss: Loss, inSection: Bool) async throws {
        guard inSection || loss != .sectionDeleted else { return }
        // Nothing observes: the window's projects and team stay as they were.
        let lists = TaskLists(repository: repository)
        let add = makeModel(lists)
        add.present(in: .project(project))
        add.isPresented = false
        add.presentInline(in: project, section: inSection ? section : nil)
        add.title = "Plan the offsite"
        try await apply(loss)
        #expect(await add.save() == false)
        #expect(add.failure == (inSection ? .sectionUnavailable : .projectUnavailable))
        #expect(add.showsModal && add.title == "Plan the offsite")
        #expect(await savedTasks(titled: "Plan the offsite").isEmpty)
    }

    @Test("A project that is gone from the device is refused; the Inbox is not taken silently")
    func projectGone() async {
        let lists = TaskLists(repository: repository)
        let add = makeModel(lists)
        add.presentInline(in: "gone", section: nil)
        add.title = "Plan the offsite"
        #expect(await add.save() == false)
        #expect(add.failure == .projectUnavailable && add.showsModal && add.projectID == "gone")
        #expect(await savedTasks(titled: "Plan the offsite").isEmpty)
    }

    @Test("A heading that takes tasks gets them", arguments: [true, false])
    func writable(inSection: Bool) async throws {
        // An editor of a shared project, with the window's lists observing.
        await repository.setTeam(Team(me: "me", memberships: [ProjectMembership(projectID: project, role: .editor)]))
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }
        #expect(await eventually { lists.projects.hasLoaded && lists.team.isShared(project) })
        let add = makeModel(lists)
        add.presentInline(in: project, section: inSection ? section : nil)
        add.title = "Plan the offsite"
        #expect(await staysTrue { add.isPresented && !add.showsModal && add.failure == nil })
        #expect(await add.save())
        let saved = await savedTasks(titled: "Plan the offsite")
        #expect(saved.map(\.projectID) == [project])
        #expect(saved.map(\.sectionID) == [inSection ? section.id : nil])
        #expect(!add.isPresented && add.phase == .editing)
    }

    @Test("Restored from the archive, the kept draft is saved in its section")
    func restored() async throws {
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }
        #expect(await eventually { lists.projects.hasLoaded })
        let add = makeModel(lists)
        add.presentInline(in: project, section: section)
        add.title = "Plan the offsite"
        try await apply(.projectArchived)
        #expect(await eventually { add.showsModal })
        add.isPresented = false
        add.presentInline(in: project, section: section)
        #expect(!add.isPresented, "Still archived")

        await repository.setArchived(false, of: project)
        #expect(await eventually { !lists.team.isArchived(project) })
        add.presentInline(in: project, section: section)
        #expect(add.isPresented && !add.showsModal && add.failure == nil && add.title == "Plan the offsite")
        #expect(await add.save())
        #expect(await savedTasks(titled: "Plan the offsite").map(\.sectionID) == [section.id])
    }
}
