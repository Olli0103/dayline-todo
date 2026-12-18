import Foundation
import OpenTodoAPI
import OpenTodoFeatures
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoPersistence
import Testing
@testable import OpenTodoRepository

/// Audit 5 (issue #59): another device deletes the project a new task goes to after Quick Add
/// checked it and before the task is written. The deleted project's tasks are hidden on every
/// list, so a task written there would be out of sight with its changes still queued. The
/// write itself refuses it, in the transaction that would have queued it.
@Suite("LiveRepository: creating a task in a deleted project")
struct LiveDeletedProjectCreateTests {
    /// What happens to the target on another device, learnt with the next sync.
    enum Loss: String, CaseIterable, Sendable, CustomTestStringConvertible {
        case projectDeleted, projectArchived, sectionDeleted
        var testDescription: String { rawValue }
    }

    /// Projects "work" (with section "doing") and "home", as the server has them.
    private func harness(_ kind: StoreKind) async throws -> Harness {
        let h = try await Harness(kind)
        for (index, id) in ["work", "home"].enumerated() {
            h.server.write("project", id, "name", .string(id.capitalized), ts: 1)
            h.server.write("project", id, "position", .number(Double(index + 1) * 1_000), ts: 1)
        }
        h.server.write("section", "doing", "name", .string("Doing"), ts: 1)
        h.server.write("section", "doing", "project_id", .string("work"), ts: 1)
        h.server.write("section", "doing", "position", .number(1_000), ts: 1)
        await h.repository.refresh()
        return h
    }

    private func apply(_ loss: Loss, _ h: Harness) async {
        switch loss {
        case .projectDeleted: h.server.write("project", "work", "deleted_at", .number(1_773_223_100_000), ts: 2)
        case .projectArchived: h.server.write("project", "work", "archived", .bool(true), ts: 2)
        case .sectionDeleted: h.server.write("section", "doing", "deleted_at", .number(1_773_223_100_000), ts: 2)
        }
        await h.repository.refresh()
    }

    private func task(_ id: TaskID, in project: ProjectID?, section: SectionID? = nil, _ h: Harness) -> TaskItem {
        TaskItem(id: id, title: "Plan the offsite", projectID: project, sectionID: section, createdAt: h.clock.now)
    }

    @Test(
        "A project deleted after the check takes no task and no outbox entry, with or without a section",
        arguments: StoreKind.allCases, [nil, SectionID("doing")])
    func deletedAfterCheck(kind: StoreKind, section: SectionID?) async throws {
        let h = try await harness(kind)
        // What Quick Add reads before it saves: the project is there.
        #expect(try await h.repository.currentProjects().contains { $0.id == "work" })
        await apply(.projectDeleted, h)
        #expect(try await h.store.write { tx in try tx.projectDeletedAt("work") } != nil)
        #expect(try await h.outbox().isEmpty)

        let commandID = CommandID.generate()
        await #expect(throws: CommandError.unsupported("new", .readOnlyProject)) {
            try await h.repository.perform(.create(id: commandID, task: task("new", in: "work", section: section, h)))
        }
        #expect(try await h.task("new") == nil, "No hidden row")
        #expect(try await h.outbox().isEmpty)
        #expect(await firstValue(from: h.repository.inbox())?.isEmpty == true)

        // The same command, sent to the Inbox once the user chose it, is written once.
        try await h.repository.perform(.create(id: commandID, task: task("new", in: nil, h)))
        #expect(try await h.task("new")?.projectID == nil)
        #expect(await firstValue(from: h.repository.inbox()) { $0.map(\.id) == ["new"] } != nil)
        #expect(Set(try await h.outbox().compactMap(\.commandID)) == [commandID])
    }

    @Test(
        "Archiving, a deleted section and a deleted project refuse alike; the other project still takes tasks",
        arguments: StoreKind.allCases, Loss.allCases)
    func losses(kind: StoreKind, loss: Loss) async throws {
        let h = try await harness(kind)
        await apply(loss, h)
        let section: SectionID? = loss == .sectionDeleted ? "doing" : nil
        await #expect(throws: CommandError.unsupported("new", .readOnlyProject)) {
            try await h.repository.perform(.create(id: .generate(), task: task("new", in: "work", section: section, h)))
        }
        #expect(try await h.task("new") == nil)
        #expect(try await h.outbox().isEmpty)

        try await h.repository.perform(.create(id: .generate(), task: task("elsewhere", in: "home", h)))
        #expect(try await h.task("elsewhere")?.projectID == "home")
        #expect(try await h.outbox().contains { $0.entity == .task("elsewhere") && $0.field == "project_id" })
    }

    @Test(
        "Offline, a project deleted on this device takes no task; a live one still does",
        arguments: StoreKind.allCases)
    func offline(kind: StoreKind) async throws {
        let h = try await harness(kind)
        h.server.update { $0.network = .offline }
        try await h.repository.perform(StructureCommand(.deleteProject("work")))
        let afterDelete = try await h.outbox()
        #expect(!afterDelete.isEmpty)

        await #expect(throws: CommandError.unsupported("new", .readOnlyProject)) {
            try await h.repository.perform(.create(id: .generate(), task: task("new", in: "work", h)))
        }
        #expect(try await h.task("new") == nil)
        #expect(try await h.outbox() == afterDelete)

        try await h.repository.perform(.create(id: .generate(), task: task("elsewhere", in: "home", h)))
        let stored = try #require(try await h.task("elsewhere"))
        #expect(stored.projectID == "home" && stored.syncState == .notSynced)
    }

    @Test("A project this device has not seen yet still takes the task", arguments: StoreKind.allCases)
    func unseenProject(kind: StoreKind) async throws {
        let h = try await harness(kind)
        // `#Garden` read by the server against its own list, ahead of this device's sync.
        try await h.repository.perform(.create(id: .generate(), task: task("new", in: "garden", h)))
        #expect(try await h.task("new")?.projectID == "garden")
        let projectOp = try #require(
            try await h.outbox().first { $0.entity == .task("new") && $0.field == "project_id" })
        #expect(jsonValue(projectOp.value) == .string("garden"))

        await h.repository.flush()
        #expect(h.server.entity("task", "new")?["project_id"] == .string("garden"))
        #expect(try await h.outbox().isEmpty)
    }

    @Test("A project restored on another device takes tasks again", arguments: StoreKind.allCases)
    func restored(kind: StoreKind) async throws {
        let h = try await harness(kind)
        await apply(.projectDeleted, h)
        h.server.write("project", "work", "deleted_at", .null, ts: 3)
        await h.repository.refresh()
        try await h.repository.perform(.create(id: .generate(), task: task("new", in: "work", h)))
        #expect(try await h.task("new")?.projectID == "work")
        #expect(await firstValue(from: h.repository.project("work")) { $0.map(\.id) == ["new"] } != nil)
    }

    // MARK: - Quick Add

    @Test(
        "Quick Add held right after its check: the project is deleted, nothing is saved, the draft stays for another target",
        arguments: StoreKind.allCases)
    @MainActor
    func quickAddHeldAfterCheck(kind: StoreKind) async throws {
        let h = try await harness(kind)
        let gate = PerformGate()
        let repository = GatedRepository(base: h.repository, gate: gate)
        let draftStore = InMemoryQuickAddDraftStore()
        let model = QuickAddModel(
            repository: repository,
            projects: ProjectsModel(repository: repository, status: StatusModel(repository: repository)),
            store: draftStore, calendar: Fixtures.referenceCalendar, now: { Fixtures.referenceDate })
        var announced: [QuickAddSavedTask] = []
        model.onSave = { announced.append($0) }
        model.present(in: .inbox)
        model.title = "Plan the offsite"
        model.projectID = "work"
        model.setDueDay(model.tomorrow)
        model.priority = 2
        let due = model.due
        #expect(due != nil)

        let save = Task { await model.save() }
        // Held at the write: the target check has passed.
        await gate.reached()
        await apply(.projectDeleted, h)
        await gate.open()

        #expect(await save.value == false)
        #expect(model.failure == .projectUnavailable)
        #expect(model.isPresented && model.showsModal)
        #expect(model.title == "Plan the offsite" && model.projectID == "work")
        #expect(model.due == due && model.priority == 2)
        #expect(model.lastSaved == nil && announced.isEmpty, "No success is announced")
        #expect(draftStore.load()?.title == "Plan the offsite")
        #expect(try await h.outbox().isEmpty)
        #expect(try await h.store.write { tx in try tx.projectsWithDeletionDates() }.count == 2)

        // Another target: saved once, with its date and options.
        model.projectID = "home"
        #expect(model.failure == nil)
        #expect(await model.save())
        let saved = try #require(model.lastSaved)
        #expect(announced.map(\.id) == [saved.id])
        let stored = try #require(try await h.task(saved.task.id))
        #expect(stored.title == "Plan the offsite" && stored.projectID == "home")
        #expect(stored.due == due && stored.priority == 2)
        #expect(await firstValue(from: h.repository.project("home")) { $0.map(\.id) == [saved.task.id] } != nil)
        #expect(Set(try await h.outbox().compactMap(\.commandID)).count == 1)
        #expect(!model.isPresented)
    }
}

/// Holds every task write until the test opens it, and tells the test when one is there.
private actor PerformGate {
    private var isOpen = false
    private var hasArrival = false
    private var held: [CheckedContinuation<Void, Never>] = []
    private var watchers: [CheckedContinuation<Void, Never>] = []

    func pass() async {
        hasArrival = true
        for watcher in watchers { watcher.resume() }
        watchers.removeAll()
        guard !isOpen else { return }
        await withCheckedContinuation { held.append($0) }
    }

    func reached() async {
        guard !hasArrival else { return }
        await withCheckedContinuation { watchers.append($0) }
    }

    func open() {
        isOpen = true
        for write in held { write.resume() }
        held.removeAll()
    }
}

/// A repository whose task writes wait at `gate` first; everything else is `base`'s.
private struct GatedRepository: Repository {
    let base: any Repository
    let gate: PerformGate

    func perform(_ command: Command) async throws -> CommandID {
        await gate.pass()
        return try await base.perform(command)
    }

    func currentProjects() async throws -> [Project] { try await base.currentProjects() }
    func currentSections(_ projectID: ProjectID) async throws -> [ProjectSection] {
        try await base.currentSections(projectID)
    }
    func currentTask(_ id: TaskID) async throws -> TaskItem? { try await base.currentTask(id) }
    var dayStartMinutes: Int { base.dayStartMinutes }

    func today() -> AsyncStream<TodayBuckets> { base.today() }
    func upcoming() -> AsyncStream<[UpcomingDay]> { base.upcoming() }
    func planned() -> AsyncStream<[TaskItem]> { base.planned() }
    func openTaskCounts() -> AsyncStream<OpenTaskCounts> { base.openTaskCounts() }
    func inbox() -> AsyncStream<[TaskItem]> { base.inbox() }
    func projects() -> AsyncStream<[Project]> { base.projects() }
    func project(_ id: ProjectID) -> AsyncStream<[TaskItem]> { base.project(id) }
    func sections(_ projectID: ProjectID) -> AsyncStream<[ProjectSection]> { base.sections(projectID) }
    func groupedProject(_ id: ProjectID) -> AsyncStream<[SectionGroup]> { base.groupedProject(id) }
    func labels() -> AsyncStream<[TaskLabel]> { base.labels() }
    func labelTasks(_ id: LabelID) -> AsyncStream<[TaskItem]> { base.labelTasks(id) }
    func places() -> AsyncStream<[Place]> { base.places() }
    func reminders(of taskID: TaskID) -> AsyncStream<[Reminder]> { base.reminders(of: taskID) }
    func subtasks(of taskID: TaskID) -> AsyncStream<[TaskItem]> { base.subtasks(of: taskID) }
    func task(_ id: TaskID) -> AsyncStream<TaskItem?> { base.task(id) }
    func keepsOpenSubtasks() -> AsyncStream<Bool> { base.keepsOpenSubtasks() }
    func setKeepsOpenSubtasks(_ keeps: Bool) async throws { try await base.setKeepsOpenSubtasks(keeps) }
    func groupsTodayByDayPart() -> AsyncStream<Bool> { base.groupsTodayByDayPart() }
    func offersTimeSectors() -> AsyncStream<Bool> { base.offersTimeSectors() }
    func weekStart() -> AsyncStream<WeekStart> { base.weekStart() }
    func search(_ text: String) -> AsyncStream<[TaskItem]> { base.search(text) }
    func status() -> AsyncStream<RepositoryStatus> { base.status() }
    func completedToday() -> AsyncStream<[TaskItem]> { base.completedToday() }
    func completed(_ scope: CompletedScope, limit: Int) -> AsyncStream<CompletedPage> {
        base.completed(scope, limit: limit)
    }
    func commandSyncState(_ id: CommandID) -> AsyncStream<CommandSyncState> { base.commandSyncState(id) }
    func commandSyncStateSnapshot(_ id: CommandID) async throws -> CommandSyncState {
        try await base.commandSyncStateSnapshot(id)
    }
    func undo(_ commandID: CommandID) async throws -> CommandID { try await base.undo(commandID) }
    func retryFailed() async { await base.retryFailed() }
}
