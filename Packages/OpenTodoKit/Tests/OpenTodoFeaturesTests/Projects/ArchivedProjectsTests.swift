import Foundation
import OpenTodoFeatures
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoRepository
import Testing

/// Issue #418: archived projects are listed apart, read-only, and are never a place a
/// task can be put: not in Move to Project, not as a drop target, not in the project
/// pickers of Quick Add and the task detail, not as `#project` in a typed line.
@Suite("Archived projects")
@MainActor
struct ArchivedProjectsTests {
    static let home = Project(id: "home", name: "Home", position: 1)
    static let attic = Project(id: "attic", name: "Attic", position: 1, parentID: "home")
    static let trip = Project(id: "trip", name: "Trip 2026", position: 2, isArchived: true)
    /// Archived with its parent (archiving writes `archived` on every sub-project).
    static let bookings = Project(id: "bookings", name: "Bookings", position: 1, parentID: "trip", isArchived: true)
    /// A sub-project that was restored while its parent stays archived.
    static let photos = Project(id: "photos", name: "Photos", position: 2, parentID: "trip")
    static let work = Project(id: "work", name: "Work", position: 3)
    static let all = [home, attic, trip, bookings, photos, work]

    static let created = Fixtures.referenceDate
    /// Both are due on the reference day, 11 March 2026.
    static let ferry = TaskItem(
        id: "ferry", title: "Book the ferry", due: .allDay(year: 2026, month: 3, day: 11), projectID: "trip",
        createdAt: created)
    static let paint = TaskItem(
        id: "paint", title: "Paint the fence", due: .allDay(year: 2026, month: 3, day: 11), projectID: "home",
        createdAt: created)
    /// Due two days later.
    static let pack = TaskItem(
        id: "pack", title: "Pack", due: .allDay(year: 2026, month: 3, day: 13), projectID: "trip", createdAt: created)

    private func makeArchiveRepository() -> FixtureRepository {
        FixtureRepository(
            projects: Self.all, tasks: [Self.ferry, Self.paint, Self.pack], calendar: Fixtures.referenceCalendar,
            now: { Fixtures.referenceDate })
    }

    @Test("A task can be put into every project but an archived one")
    func destinations() {
        #expect(ProjectDestinations.projects(in: Self.all).map(\.id) == ["home", "attic", "photos", "work"])
        #expect(ProjectDestinations.accepts(nil, in: Self.all), "The Inbox")
        #expect(ProjectDestinations.accepts("home", in: Self.all))
        #expect(!ProjectDestinations.accepts("trip", in: Self.all))
        #expect(!ProjectDestinations.accepts("bookings", in: Self.all))
        #expect(!ProjectDestinations.accepts("gone", in: Self.all), "An unknown project is not offered")
    }

    @Test("The project list leaves archived projects out; they are listed apart, by name")
    func rows() {
        let rows = ProjectsModel.hierarchy(of: Self.all.active)
        // Photos, whose parent is archived, is a top-level project.
        #expect(rows.map(\.id) == ["home", "attic", "photos", "work"])
        #expect(rows.map(\.depth) == [0, 1, 0, 0])
        let archived = ProjectsModel.archived(of: Self.all)
        #expect(archived.map(\.id) == ["bookings", "trip"])
        #expect(archived.map(\.depth) == [0, 0])
    }

    @Test("The Projects list has the archived projects in a section of their own")
    func outline() {
        let counts = OpenTaskCounts(projects: ["trip": 1, "home": 1])
        let items = ProjectOutline.items(projects: Self.all, counts: counts)
        #expect(items.map(\.id) == ["home", "photos", "work"])
        #expect(items.first?.children.map(\.id) == ["attic"])
        let archived = ProjectOutline.archived(projects: Self.all, counts: counts)
        #expect(archived.map(\.id) == ["bookings", "trip"])
        #expect(archived.map(\.openCount) == [0, 1], "An archived project keeps its tasks")
        #expect(archived.allSatisfy { $0.children.isEmpty })
        // An archived project's screen lists no sub-projects: each is in the section itself.
        #expect(ProjectOutline.subprojects(of: "trip", projects: Self.all, counts: counts).isEmpty)
        #expect(ProjectOutline.subprojects(of: "home", projects: Self.all, counts: counts).map(\.id) == ["attic"])
    }

    @Test("A window offers no archived project as a place for a task, and shows it read-only")
    func window() async throws {
        let repository = makeArchiveRepository()
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }
        #expect(await eventually { lists.projects.hasLoaded })

        #expect(lists.projects.rows.map(\.id) == ["home", "attic", "photos", "work"])
        #expect(lists.projects.archivedRows.map(\.id) == ["bookings", "trip"])
        #expect(lists.projects.tree.map(\.id) == ["home", "photos", "work"])
        // Names still resolve, for the rows of an archived project's tasks.
        #expect(lists.projects.name(for: "trip") == "Trip 2026")

        // Move to Project, its sheet and the row actions; drag and drop.
        #expect(lists.moveTargets.map(\.id) == ["home", "attic", "photos", "work"])
        #expect(TaskRowProjectOption.options(current: "home", rows: lists.moveTargets).allSatisfy {
            $0.id != "trip" && $0.id != "bookings"
        })
        #expect(!lists.acceptsDrop(in: "trip"))
        #expect(lists.acceptsDrop(in: "home"))
        #expect(lists.acceptsDrop(in: nil))
        #expect(lists.team.moveRefusal(of: Self.paint, to: "trip") == .readOnlyProject)
        #expect(lists.team.moveRefusal(of: Self.paint, to: "work") == nil)

        // Read-only, with the archived note.
        #expect(lists.team.isArchived("trip"))
        #expect(lists.team.isReadOnly("trip"))
        #expect(lists.team.isReadOnly(Self.ferry))
        #expect(!lists.team.isReadOnly("home"))
        #expect(!lists.team.isArchived(nil))
        let project = lists.projectModel("trip")
        #expect(project.isArchived)
        #expect(project.isReadOnly)
        #expect(!lists.projectModel("home").isArchived)

        // Not renamed, given sections or deleted while archived.
        let rights = lists.structure.rights(of: "trip")
        #expect(!rights.canEditProject)
        #expect(!rights.canDeleteProject)
        #expect(!rights.canEditTasks)
        #expect(lists.structure.rights(of: "home") == .personal)

        // The task detail.
        let detail = lists.detailModel("ferry", initialTask: Self.ferry)
        let observing = Task { await detail.run() }
        defer { observing.cancel() }
        #expect(await eventually { detail.task != nil })
        #expect(detail.isInArchivedProject)
        #expect(detail.isReadOnly)
        #expect(detail.projectOptions.map(\.id) == ["home", "attic", "photos", "work"])
        let other = lists.detailModel("paint", initialTask: Self.paint)
        let observingOther = Task { await other.run() }
        defer { observingOther.cancel() }
        #expect(await eventually { other.task != nil })
        #expect(!other.isInArchivedProject)
        #expect(!other.isReadOnly)
        #expect(other.projectOptions.map(\.id) == ["home", "attic", "photos", "work"])
    }

    @Test("A project archived on another device leaves the lists; restored, it is back")
    func follows() async {
        let repository = makeArchiveRepository()
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }
        #expect(await eventually { lists.projects.hasLoaded })

        await repository.setArchived(true, of: "work")
        #expect(await eventually { lists.projects.archivedRows.map(\.id) == ["bookings", "trip", "work"] })
        #expect(!lists.moveTargets.contains { $0.id == "work" })
        #expect(lists.team.isReadOnly("work"))

        await repository.setArchived(false, of: "work")
        #expect(await eventually { lists.moveTargets.contains { $0.id == "work" } })
        #expect(!lists.team.isReadOnly("work"))
    }

    @Test("Archived here with its sub-projects, read-only, with Undo; restored one at a time")
    func archiveAndRestore() async {
        let repository = makeArchiveRepository()
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }
        #expect(await eventually { lists.today.hasLoaded && lists.projects.hasLoaded })
        #expect(await eventually { lists.today.tasks.map(\.id) == ["paint"] })
        #expect(lists.structure.canArchive("home") && !lists.structure.canRestore("home"))
        #expect(lists.structure.canRestore("trip") && !lists.structure.canArchive("trip"))
        #expect(lists.structure.archivesSubprojects(with: "home"))
        #expect(!lists.structure.archivesSubprojects(with: "work"))

        #expect(await lists.structure.archiveProject(Self.home) == nil)
        #expect(lists.undo.toast?.action == .projectArchived(name: "Home"))
        #expect(await eventually { lists.projects.archivedIDs == ["bookings", "trip", "home", "attic"] })
        #expect(await eventually { lists.today.tasks.isEmpty })
        #expect(lists.team.isReadOnly(Self.paint))
        #expect(!lists.structure.rights(of: "home").canDeleteProject)
        // The project and its task are kept, not in the Trash.
        #expect(await repository.projectSnapshot("home").map(\.id) == ["paint"])
        #expect(lists.structure.projectsDeletedHere.isEmpty)

        #expect(await lists.structure.restoreProject(Self.home) == nil)
        #expect(lists.undo.toast?.action == .projectRestored(name: "Home"))
        #expect(await eventually { lists.projects.archivedIDs == ["bookings", "trip", "attic"] })
        #expect(await eventually { lists.today.tasks.map(\.id) == ["paint"] })
        #expect(!lists.team.isReadOnly(Self.paint))

        await lists.undo.undo()
        #expect(await eventually { lists.projects.archivedIDs.contains("home") })
    }

    @Test("Undo restores exactly what was archived")
    func undoArchive() async {
        let repository = makeArchiveRepository()
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }
        #expect(await eventually { lists.projects.hasLoaded })
        await repository.setArchived(false, of: "trip")
        #expect(await eventually { lists.projects.archivedIDs == ["bookings"] })

        #expect(await lists.structure.archiveProject(Self.trip) == nil)
        #expect(await eventually { lists.projects.archivedIDs == ["bookings", "trip", "photos"] })
        await lists.undo.undo()
        #expect(await eventually { lists.projects.archivedIDs == ["bookings"] }, "Archived before, so it stays")
    }

    @Test("Archiving an archived project or restoring an active one offers no Undo")
    func nothingToDo() async {
        let (lists, run) = makeLists(makeArchiveRepository())
        defer { run.cancel() }
        #expect(await eventually { lists.projects.hasLoaded })
        #expect(await lists.structure.archiveProject(Self.trip) == nil)
        #expect(await lists.structure.restoreProject(Self.home) == nil)
        #expect(lists.undo.toast == nil)
        #expect(lists.projects.archivedIDs == ["bookings", "trip"])
    }

    @Test("In a shared project only the owner and admins are offered Archive and Restore")
    func roles() async {
        let repository = makeArchiveRepository()
        func share(_ role: String) async {
            let rights = ProjectRights(role: role, isShared: true)
            await repository.setProjectRights(["trip": rights, "work": rights])
        }
        await share("editor")
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }
        #expect(await eventually { lists.projects.hasLoaded })
        let structure = lists.structure
        #expect(await eventually { structure.rights["trip"]?.role == "editor" })
        #expect(!structure.canRestore("trip") && !structure.canArchive("work"))
        #expect(await structure.restoreProject(Self.trip) == .notAllowed)
        #expect(await structure.archiveProject(Self.work) == .notAllowed)
        #expect(lists.undo.toast == nil)

        await share("admin")
        #expect(await eventually { structure.canRestore("trip") && structure.canArchive("work") })
        #expect(await structure.restoreProject(Self.trip) == nil)
        #expect(await eventually { !lists.projects.archivedIDs.contains("trip") })
    }

    @Test("Today, Upcoming, the Today count and the badge leave out the tasks of archived projects")
    func dayLists() async {
        let repository = makeArchiveRepository()
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }
        #expect(await eventually { lists.today.hasLoaded && lists.upcoming.hasLoaded && lists.projects.hasLoaded })
        #expect(await eventually { lists.counts.counts.projects["trip"] == 2 })

        #expect(lists.today.tasks.map(\.id) == ["paint"])
        #expect(lists.today.badgeCount == 1, "The count follows the list")
        #expect(lists.counts.counts.today == 1)
        #expect(lists.upcoming.tasks.isEmpty)
        // The archived project's own list and its count keep them.
        #expect(await repository.projectSnapshot("trip").map(\.id).sorted() == ["ferry", "pack"])

        // Restored by another device: they are back.
        await repository.setArchived(false, of: "trip")
        #expect(await eventually { Set(lists.today.tasks.map(\.id)) == ["ferry", "paint"] })
        #expect(await eventually { lists.upcoming.tasks.map(\.id) == ["pack"] })
        #expect(await eventually { lists.counts.counts.today == 2 })
    }

    @Test("The Spotlight index has no task of an archived project; restored, they are back")
    func spotlight() async {
        let repository = makeArchiveRepository()
        var iterator = OpenTaskCatalog.snapshots(of: repository).makeAsyncIterator()
        let first = await iterator.next()
        #expect(first.map { Set(SpotlightTaskSet.items(of: $0).map(\.id)) } == ["paint"])

        await repository.setArchived(false, of: "trip")
        var ids: Set<TaskID> = []
        while ids != ["paint", "ferry", "pack"], let next = await iterator.next() {
            ids = Set(SpotlightTaskSet.items(of: next).map(\.id))
        }
        #expect(ids == ["paint", "ferry", "pack"])
    }

    @Test("The Shortcuts task pickers neither offer nor resolve a task of an archived project")
    func shortcutPickers() async {
        let repository = makeArchiveRepository()
        // Search itself still finds it; the picker does not.
        #expect(await repository.searchSnapshot("ferry").map(\.id) == ["ferry"])
        #expect(await TaskShortcutQuery.openTasks(matching: "ferry", in: repository).isEmpty)
        #expect(await TaskShortcutQuery.openTasks(matching: "fence", in: repository).map(\.id) == ["paint"])
        #expect(await TaskShortcutQuery.suggestedTasks(in: repository).map(\.id) == ["paint"])
        // A shortcut saved before the project was archived no longer finds its task.
        #expect(await TaskShortcutQuery.tasks(for: ["ferry", "paint"], in: repository).map(\.id) == ["paint"])

        await repository.setArchived(false, of: "trip")
        #expect(await TaskShortcutQuery.openTasks(matching: "ferry", in: repository).map(\.id) == ["ferry"])
        #expect(await TaskShortcutQuery.tasks(for: ["ferry", "paint"], in: repository).map(\.id) == ["ferry", "paint"])
        #expect(ProjectDestinations.isActive("gone", in: Self.all), "An unknown project is not an archived one")
    }

    @Test("Counting leaves the archived projects' tasks out of Today and Overdue only")
    func counting() {
        let counts = OpenTaskCounts.counting(
            [Self.ferry, Self.paint, Self.pack], now: Fixtures.referenceDate, calendar: Fixtures.referenceCalendar,
            archivedProjects: ["trip"])
        #expect(counts.today == 1)
        #expect(counts.projects == ["trip": 2, "home": 1])
        let all = OpenTaskCounts.counting(
            [Self.ferry, Self.paint, Self.pack], now: Fixtures.referenceDate, calendar: Fixtures.referenceCalendar)
        #expect(all.today == 2)
    }

    @Test("Search finds an archived project and marks it; Go to offers none")
    func search() async {
        let active = ProjectsModel.hierarchy(of: Self.all.active)
        let archived = ProjectsModel.archived(of: Self.all)
        let found = SearchMatching.projects(matching: "trip", in: active, archived: archived)
        #expect(found.map(\.id) == ["trip"])
        #expect(found.map(\.isArchived) == [true])
        // Active projects first, then the archived ones; a sub-project names its parent.
        let both = SearchMatching.projects(matching: "p", in: active, archived: archived)
        #expect(both.map(\.id) == ["photos"])
        let bookings = SearchMatching.projects(matching: "book", in: active, archived: archived)
        #expect(bookings.map(\.parentName) == ["Trip 2026"])
        #expect(SearchMatching.projects(matching: "home", in: active, archived: archived).map(\.isArchived) == [false])
        #expect(!SearchMatching.goToProjects(in: active, limit: 10).contains { $0.isArchived })

        let (lists, run) = makeLists(makeArchiveRepository())
        defer { run.cancel() }
        #expect(await eventually { lists.projects.hasLoaded })
        lists.search.query = "trip"
        #expect(await eventually { lists.search.groupedResults?.projects.map(\.id) == ["trip"] })
        #expect(lists.search.groupedResults?.projects.first?.isArchived == true)
        #expect(lists.search.goToProjects.map(\.id) == ["home", "photos", "work"])
    }

    @Test("Quick Add's project picker has no archived project")
    func quickAdd() async {
        let repository = makeArchiveRepository()
        let projects = ProjectsModel(repository: repository, status: StatusModel(repository: repository))
        let observing = Task { await projects.run() }
        defer { observing.cancel() }
        let model = QuickAddModel(
            repository: repository, projects: projects, store: InMemoryQuickAddDraftStore(),
            calendar: Fixtures.referenceCalendar, now: { Fixtures.referenceDate })
        #expect(await eventually { projects.hasLoaded })
        #expect(model.projectOptions.map(\.id) == ["home", "attic", "photos", "work"])

        // With the window's team, as the app sets it.
        let team = TeamModel(repository: repository)
        team.projects = projects
        model.team = team
        #expect(model.projectOptions.map(\.id) == ["home", "attic", "photos", "work"])
        #expect(!team.canWriteTasks(in: "trip"))
    }

    @Test("#project in a typed line never names an archived project")
    func typedProject() async throws {
        let parser = LocalQuickAddParser(
            repository: makeArchiveRepository(), calendar: Fixtures.referenceCalendar,
            now: { Fixtures.referenceDate })
        #expect(try await parser.parse("Pack #Home")?.tokens.map(\.value) == [.project("home")])
        for line in ["Pack #Trip2026", "Pack #Trip", "Pack #Bookings", "Pack #Trip2026/Bookings"] {
            let values = try await parser.parse(line)?.tokens.map(\.value) ?? []
            #expect(values.isEmpty, "\(line) names no project")
        }
        // A restored sub-project of an archived project is found by its own name.
        #expect(try await parser.parse("Pack #Photos")?.tokens.map(\.value) == [.project("photos")])
    }

    @Test("The team's archived projects are read-only, whatever the membership")
    func team() {
        let team = Team(me: "me", archivedProjects: ["trip"])
        #expect(team.isArchived("trip"))
        #expect(team.isReadOnly("trip"))
        #expect(!team.canWriteTasks(in: "trip"))
        #expect(team.canWriteTasks(in: "home"))
        #expect(team.canWriteTasks(in: nil))
        let move = Command.move(
            id: "c", taskID: "paint", from: Self.paint.placement, to: TaskPlacement(projectID: "trip"))
        #expect(team.refusal(for: move, current: Self.paint) == .readOnlyProject)
        // The repository's own team lists none: the server takes task writes in an
        // archived project, so nothing is refused there.
        #expect(Team(me: "me").refusal(for: move, current: Self.paint) == nil)
        #expect(Team.none.archivedProjects.isEmpty)
    }

    @Test("A project stored before archiving was read decodes as not archived")
    func decoding() throws {
        let old = Data(#"{"id":"p","name":"Website","position":3}"#.utf8)
        let project = try JSONDecoder().decode(Project.self, from: old)
        #expect(project == Project(id: "p", name: "Website", position: 3))
        #expect(!project.isArchived)
        let archived = Project(id: "p", name: "Website", position: 3, isArchived: true)
        #expect(try JSONDecoder().decode(Project.self, from: JSONEncoder().encode(archived)) == archived)
    }
}
