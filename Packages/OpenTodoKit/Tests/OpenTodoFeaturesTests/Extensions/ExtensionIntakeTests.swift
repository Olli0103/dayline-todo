import Foundation
import OpenTodoExtensionBridge
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoRepository
import OpenTodoWatchBridge
import Synchronization
import Testing
@testable import OpenTodoFeatures

private let now = Fixtures.referenceDate
private let account = "account-1"

/// A shared folder and a ledger file in a fresh temporary folder.
private struct Folders {
    let root: URL
    let container: SharedContainer
    let ledger: URL

    init() {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("ExtensionIntakeTests-\(UUID().uuidString)", isDirectory: true)
        container = SharedContainer(url: root.appendingPathComponent("Group", isDirectory: true))
        ledger = root.appendingPathComponent("Account/Extensions/intake-ledger.json")
    }

    func cleanUp() {
        try? FileManager.default.removeItem(at: root)
    }
}

private func makeIntakeRepository(extra: [TaskItem] = []) -> FixtureRepository {
    let data = Fixtures.sample(.english)
    return FixtureRepository(
        projects: data.projects, tasks: data.tasks + extra, calendar: Fixtures.referenceCalendar, now: { now })
}

private func intake(_ folders: Folders, _ repository: any Repository, accountID: String = account)
    -> ExtensionCommandIntake
{
    ExtensionCommandIntake(
        container: folders.container, accountID: accountID, repository: repository, ledgerFile: folders.ledger,
        now: { now })
}

private func complete(_ id: TaskID, account: String = account, at date: Date = now) -> ExtensionCommand {
    ExtensionCommand(accountID: account, action: .complete(id), issuedAt: date, source: .widget)
}

private func create(_ title: String, notes: String? = nil, at date: Date = now) -> ExtensionCommand {
    ExtensionCommand(
        accountID: account, action: .create(taskID: .generate(), title: title, notes: notes), issuedAt: date,
        source: .share)
}

@Suite("Taking in what the extensions queued")
struct ExtensionIntakeTests {
    @Test("A widget completion completes the task with its open subtasks, under the queued command's ID")
    func completion() async throws {
        let folders = Folders()
        defer { folders.cleanUp() }
        let repository = makeIntakeRepository()
        let command = complete(T.longTitle.en, at: now.addingTimeInterval(-30))
        try folders.container.enqueue(command)

        let report = await intake(folders, repository).takeIn()
        #expect(report.stored == [command.id])
        #expect(report.hasChanges)
        let task = try #require(await currentValue(of: repository.task(T.longTitle.en)) ?? nil)
        #expect(task.completedAt == command.issuedAt, "Completed when the user tapped")
        #expect(await currentValue(of: repository.task(T.labelBoxes.en))??.completedAt == command.issuedAt)
        #expect(folders.container.queuedCommands().isEmpty)
        #expect(
            try await repository.commandSyncStateSnapshot(command.id) != .unknown,
            "The task's own completion carries the queued ID")
    }

    @Test("A shared text becomes an Inbox task with its notes")
    func creation() async throws {
        let folders = Folders()
        defer { folders.cleanUp() }
        let repository = makeIntakeRepository()
        let command = create("  Read later  ", notes: "https://example.com/article\n")
        try folders.container.enqueue(command)

        let report = await intake(folders, repository).takeIn()
        #expect(report.stored == [command.id])
        let task = try #require(await currentValue(of: repository.task(command.taskID)) ?? nil)
        #expect(task.title == "Read later")
        #expect(task.notes == "https://example.com/article")
        #expect(task.isInInbox)
        #expect(task.createdAt == now)
    }

    @Test("A page saved in the Share extension becomes one Inbox task, also when taken in twice")
    func sharedPage() async throws {
        let folders = Folders()
        defer { folders.cleanUp() }
        let repository = makeIntakeRepository()
        try folders.container.writeState(
            SharedTodayState(account: SharedAccount(id: account), today: TodaySnapshot(generatedAt: now, items: [])))
        let page = try #require(URL(string: "https://example.com/notes"))
        let items = SharedItems(texts: ["Release notes for 2.0"], urls: [page])
        let draft = try #require(SharedTaskDraft(items: items))
        guard case let .queued(command) = try folders.container.queueSharedTask(draft, at: now) else {
            Issue.record("Not queued")
            return
        }

        #expect(await intake(folders, repository).takeIn().stored == [command.id])
        // The app restarted before it removed the file, and without its ledger.
        try folders.container.enqueue(command)
        try? FileManager.default.removeItem(at: folders.ledger)
        #expect(await intake(folders, repository).takeIn().stored.isEmpty)

        let inbox = await currentValue(of: repository.inbox()) ?? []
        let saved = inbox.filter { $0.title == "Release notes for 2.0" }
        #expect(saved.count == 1)
        #expect(saved.first?.id == command.taskID)
        #expect(saved.first?.notes == "https://example.com/notes")
    }

    @Test("Taking in again, also after a restart, performs nothing twice")
    func exactlyOnce() async throws {
        let folders = Folders()
        defer { folders.cleanUp() }
        let repository = makeIntakeRepository()
        let done = complete(T.callPlumber.en)
        let new = create("Buy stamps", at: now.addingTimeInterval(1))
        try folders.container.enqueue(done)
        try folders.container.enqueue(new)
        #expect(await intake(folders, repository).takeIn().stored == [done.id, new.id])

        // The files come back (the app stopped before removing them) and a new intake runs,
        // as after a restart: the ledger on disk recognises both.
        try folders.container.enqueue(done)
        try folders.container.enqueue(new)
        let again = await intake(folders, repository).takeIn()
        #expect(again.stored.isEmpty)
        #expect(Set(again.alreadyTakenIn) == [done.id, new.id])
        #expect(folders.container.queuedCommands().isEmpty)
        let created = await currentValue(of: repository.search("Buy stamps")) ?? []
        #expect(created.count == 1)
    }

    @Test("Without the ledger, the task itself tells that the change is there already")
    func lostLedger() async throws {
        let folders = Folders()
        defer { folders.cleanUp() }
        let repository = makeIntakeRepository()
        let done = complete(T.callPlumber.en)
        let new = create("Buy stamps", at: now.addingTimeInterval(1))
        try folders.container.enqueue(done)
        try folders.container.enqueue(new)
        _ = await intake(folders, repository).takeIn()
        try FileManager.default.removeItem(at: folders.ledger)

        try folders.container.enqueue(done)
        try folders.container.enqueue(new)
        let again = await intake(folders, repository).takeIn()
        #expect(again.stored.isEmpty)
        #expect(Set(again.alreadyTakenIn) == [done.id, new.id])
        #expect((await currentValue(of: repository.search("Buy stamps")) ?? []).count == 1)
    }

    @Test("Commands of another account, unknown tasks, repeating tasks and empty titles are dropped")
    func dropped() async throws {
        let folders = Folders()
        defer { folders.cleanUp() }
        var series = TaskItem(
            id: "series", title: "Water plants", due: .allDay(CalendarDay(now, in: Fixtures.referenceCalendar)),
            createdAt: now)
        series.serverFacts.recurrence = "every day"
        #expect(series.canChangeCompletion)
        let repository = makeIntakeRepository(extra: [series])
        let commands = [
            complete(T.callPlumber.en, account: "someone-else"),
            complete("unknown-task"),
            complete("series"),
            create("   "),
        ]
        for command in commands { try folders.container.enqueue(command) }

        let report = await intake(folders, repository).takeIn()
        #expect(Set(report.dropped) == Set(commands.map(\.id)))
        #expect(report.stored.isEmpty)
        #expect(folders.container.queuedCommands().isEmpty)
        #expect(await currentValue(of: repository.task(T.callPlumber.en))??.isCompleted == false)
        #expect(await currentValue(of: repository.task("series"))??.isCompleted == false)
    }

    @Test("Two accounts with the same task ID: a completion queued for A is never performed on B, nor replayed")
    func identicalIDsAcrossAccounts() async throws {
        let folders = Folders()
        defer { folders.cleanUp() }
        let (a, b) = (makeIntakeRepository(), makeIntakeRepository())
        let ledgerB = folders.root.appendingPathComponent("AccountB/Extensions/intake-ledger.json")
        // Queued in the widget while A was open; the app has switched to B since.
        let forA = complete(T.callPlumber.en, account: "account-a")
        let forB = complete(T.buyMilk.en, account: "account-b", at: now.addingTimeInterval(1))
        try folders.container.enqueue(forA)
        try folders.container.enqueue(forB)

        let intakeB = ExtensionCommandIntake(
            container: folders.container, accountID: "account-b", repository: b, ledgerFile: ledgerB, now: { now })
        let report = await intakeB.takeIn()
        #expect(report.dropped == [forA.id])
        #expect(report.stored == [forB.id])
        #expect(await b.task(T.callPlumber.en)?.isCompleted == false, "B's task with A's task ID stays open")
        #expect(await b.task(T.buyMilk.en)?.isCompleted == true)
        #expect(await intakeB.takenInCommandIDs == [forB.id], "A's command is not in B's ledger")
        #expect(folders.container.queuedCommands().isEmpty)

        // Back on A: the stale completion is gone, not kept for A's return; B's is not A's.
        let back = await ExtensionCommandIntake(
            container: folders.container, accountID: "account-a", repository: a, ledgerFile: folders.ledger,
            now: { now }
        ).takeIn()
        #expect(back == ExtensionIntakeReport())
        #expect(await a.task(T.callPlumber.en)?.isCompleted == false)
        #expect(await a.task(T.buyMilk.en)?.isCompleted == false)
    }

    @Test("A queued file that was renamed, or carries another command than its name says, is removed unapplied")
    func queueIntegrity() async throws {
        let folders = Folders()
        defer { folders.cleanUp() }
        let repository = makeIntakeRepository()
        let genuine = complete(T.callPlumber.en)
        try folders.container.enqueue(genuine)
        let queue = folders.container.url.appendingPathComponent("queue", isDirectory: true)
        // The genuine command's content under another command's name, and a damaged file.
        let copied = queue.appendingPathComponent("\(CommandID.generate().rawValue).json")
        try FileManager.default.copyItem(
            at: queue.appendingPathComponent("\(genuine.id.rawValue).json"), to: copied)
        let damaged = queue.appendingPathComponent("\(CommandID.generate().rawValue).json")
        try Data("{\"version\":1,\"accountID\":\"account-1\"}".utf8).write(to: damaged)

        let report = await intake(folders, repository).takeIn()
        #expect(report.stored == [genuine.id], "Performed once, under its own ID")
        #expect(report.dropped.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: copied.path))
        #expect(!FileManager.default.fileExists(atPath: damaged.path))
        #expect(folders.container.queuedCommands().isEmpty)
    }

    @Test("A task completed elsewhere meanwhile needs nothing more")
    func completedMeanwhile() async throws {
        let folders = Folders()
        defer { folders.cleanUp() }
        let repository = makeIntakeRepository()
        let task = try #require(await currentValue(of: repository.task(T.callPlumber.en)) ?? nil)
        try await repository.perform(.complete(task, at: now.addingTimeInterval(-60)))
        let command = complete(T.callPlumber.en)
        try folders.container.enqueue(command)

        let report = await intake(folders, repository).takeIn()
        #expect(report.alreadyTakenIn == [command.id])
        #expect(await currentValue(of: repository.task(T.callPlumber.en))??.completedAt == now.addingTimeInterval(-60))
    }

    @Test("A command that cannot be stored stays queued with everything after it, in order")
    func notStored() async throws {
        let folders = Folders()
        defer { folders.cleanUp() }
        let failing = FailingCreateRepository(base: makeIntakeRepository())
        let first = create("First", at: now.addingTimeInterval(-2))
        let second = complete(T.callPlumber.en, at: now.addingTimeInterval(-1))
        try folders.container.enqueue(second)
        try folders.container.enqueue(first)

        let report = await intake(folders, failing).takeIn()
        #expect(report.stoppedEarly)
        #expect(report.stored.isEmpty)
        #expect(folders.container.queuedCommands().map(\.id) == [first.id, second.id])
        #expect(await currentValue(of: failing.task(T.callPlumber.en))??.isCompleted == false)
    }
}

@Suite("The widgets' Today state")
struct SharedTodayPublisherTests {
    @Test("The open Today list, with repeating tasks marked, for the signed-in account")
    func state() async throws {
        var series = TaskItem(
            id: "series", title: "Stretch", due: .allDay(CalendarDay(now, in: Fixtures.referenceCalendar)),
            createdAt: now)
        series.serverFacts.recurrence = "every day"
        let repository = makeIntakeRepository(extra: [series])
        let ahead = try #require(await currentValue(of: repository.todayAhead(days: TodayAhead.sharedDays)))
        let buckets = ahead.buckets(now: now, calendar: Fixtures.referenceCalendar)
        let state = SharedTodayPublisher.state(
            account: SharedAccount(id: account), ahead: ahead, now: now, calendar: Fixtures.referenceCalendar,
            dayStartMinutes: 240)
        #expect(state.account?.id == account)
        #expect(state.today.items.map(\.id) == Array(buckets.all.map(\.id).prefix(TodaySnapshot.maximumItemCount)))
        #expect(state.today.items.allSatisfy { !$0.isCompleted })
        #expect(state.notCompletableTaskIDs == ["series"])
        #expect(state.today.dayStartMinutes == 240)
    }

    @Test("Each change is written once and reloads the widgets; an unchanged list does not")
    func publishes() async throws {
        let folders = Folders()
        defer { folders.cleanUp() }
        let repository = makeIntakeRepository()
        let reloads = Counter()
        let publisher = SharedTodayPublisher(
            container: folders.container, account: SharedAccount(id: account), calendar: Fixtures.referenceCalendar, timing: .immediate, now: { now },
            onChange: { reloads.increment() })
        let ahead = try #require(await currentValue(of: repository.todayAhead(days: TodayAhead.sharedDays)))
        let buckets = ahead.buckets(now: now, calendar: Fixtures.referenceCalendar)
        await publisher.todayChanged(ahead)
        await publisher.todayChanged(ahead)
        #expect(reloads.value == 1)
        #expect(folders.container.readState()?.today.items.map(\.id) == buckets.all.map(\.id))

        let task = try #require(buckets.all.first)
        try await repository.perform(.complete(task, at: now))
        let after = try #require(await currentValue(of: repository.todayAhead(days: TodayAhead.sharedDays)))
        await publisher.todayChanged(after)
        #expect(reloads.value == 2)
        #expect(folders.container.readState()?.today.items.contains { $0.id == task.id } == false)
    }

    @Test("After a background sync the list is written at once, without waiting for its turn")
    func publishesNow() async throws {
        let folders = Folders()
        defer { folders.cleanUp() }
        let repository = makeIntakeRepository()
        let reloads = Counter()
        // A list waiting for its turn would be written only after an hour.
        let waiting = SharedTodayPublisher.Timing(interval: 3_600, sleep: { seconds in
            try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
        })
        let publisher = SharedTodayPublisher(
            container: folders.container, account: SharedAccount(id: account), calendar: Fixtures.referenceCalendar, timing: waiting, now: { now },
            onChange: { reloads.increment() })
        let ahead = try #require(await currentValue(of: repository.todayAhead(days: TodayAhead.sharedDays)))
        let buckets = ahead.buckets(now: now, calendar: Fixtures.referenceCalendar)
        await publisher.todayChanged(ahead)
        #expect(folders.container.readState()?.account == nil)
        #expect(await publisher.publishNow(ahead))
        #expect(reloads.value == 1)
        #expect(folders.container.readState()?.today.items.map(\.id) == buckets.all.map(\.id))
        // Unchanged (compared with the stored today state): nothing is written and the
        // widgets are not reloaded, which saves WidgetKit's reload budget.
        #expect(await publisher.publishNow(ahead) == false)
        #expect(reloads.value == 1)
        await publisher.stop()
        #expect(await publisher.publishNow(ahead) == false)
    }

    @Test("A stopped publisher writes nothing more, not even the list waiting for its turn")
    func stops() async throws {
        let folders = Folders()
        defer { folders.cleanUp() }
        let repository = makeIntakeRepository()
        let reloads = Counter()
        // The waiting list would be written only after an hour.
        let waiting = SharedTodayPublisher.Timing(interval: 3_600, sleep: { seconds in
            try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
        })
        let publisher = SharedTodayPublisher(
            container: folders.container, account: SharedAccount(id: account), calendar: Fixtures.referenceCalendar, timing: waiting, now: { now },
            onChange: { reloads.increment() })
        let ahead = try #require(await currentValue(of: repository.todayAhead(days: TodayAhead.sharedDays)))
        let buckets = ahead.buckets(now: now, calendar: Fixtures.referenceCalendar)
        await publisher.todayChanged(ahead)
        await publisher.stop()
        await publisher.todayChanged(ahead)
        try folders.container.reset()
        #expect(reloads.value == 0)
        #expect(folders.container.readState()?.account == nil)
    }

    @Test("Only the live app shares data with its extensions; fixtures and the fake sign-in never")
    func launchModes() {
        #expect(AppLaunchMode.live.sharesDataWithExtensions)
        #expect(!AppLaunchMode.fixtures.sharesDataWithExtensions)
        #expect(!AppLaunchMode.fakeSignIn.sharesDataWithExtensions)
    }
}

/// Counts calls from any thread.
private final class Counter: Sendable {
    private let count = Mutex(0)
    var value: Int { count.withLock { $0 } }
    func increment() { count.withLock { $0 += 1 } }
}

/// A repository whose creates fail as if the database could not be written.
private struct FailingCreateRepository: Repository {
    let base: FixtureRepository

    func perform(_ command: Command) async throws -> CommandID {
        if case .create = command { throw AppError.offline }
        return try await base.perform(command)
    }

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
