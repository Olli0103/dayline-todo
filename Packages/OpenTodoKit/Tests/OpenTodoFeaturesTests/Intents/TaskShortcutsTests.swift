import Foundation
import Testing
@testable import OpenTodoFeatures
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoRepository

private let now = Fixtures.referenceDate
private let encryptedTitle = "enc:v1:c2VhbGVk"

/// The sample plus a task with an encrypted title (due today, so Today lists it) and a
/// project with an encrypted name holding one task.
private func makeShortcutRepository() -> FixtureRepository {
    var data = Fixtures.sample(.english)
    let day = CalendarDay(now, in: Fixtures.referenceCalendar)
    data.projects.append(Project(id: "sealed-project", name: "enc:v1:bmFtZQ==", position: 99_000))
    data.tasks += [
        TaskItem(id: "sealed", title: encryptedTitle, due: .allDay(day), createdAt: now, position: 90_000),
        TaskItem(id: "in-sealed-project", title: "Plain title", projectID: "sealed-project", createdAt: now),
    ]
    return FixtureRepository(
        projects: data.projects, tasks: data.tasks, calendar: Fixtures.referenceCalendar, now: { now })
}

@Suite("Tasks for Siri, Shortcuts and Spotlight")
struct TaskSummaryTests {
    @Test("A task shows its title and its project's name, nothing else")
    func mapping() {
        let projects = Fixtures.sample(.english).projects
        let names = TaskSummary.projectNames(projects)
        var task = TaskItem(
            id: "t", title: "  Buy milk \n", notes: "Private note", projectID: P.home.en, createdAt: now)
        task.labelIDs = ["errands"]
        let summary = TaskSummary(task, projectNames: names)
        #expect(summary == TaskSummary(id: "t", title: "Buy milk", projectName: names[P.home.en]))
        #expect(summary?.projectName != nil)

        task.projectID = nil
        #expect(TaskSummary(task, projectNames: names)?.projectName == nil, "Inbox: no project name")
        task.projectID = "unknown-project"
        #expect(TaskSummary(task, projectNames: names)?.projectName == nil)
        task.completedAt = now
        #expect(TaskSummary(task, projectNames: names)?.isCompleted == true)
    }

    @Test("Deleted tasks, blank titles and encrypted titles are never shown")
    func leftOut() {
        var deleted = TaskItem(id: "d", title: "Gone", createdAt: now)
        deleted.deletedAt = now
        #expect(TaskSummary(deleted, projectNames: [:]) == nil)
        #expect(TaskSummary(TaskItem(id: "b", title: "  ", createdAt: now), projectNames: [:]) == nil)
        #expect(TaskSummary(TaskItem(id: "e", title: encryptedTitle, createdAt: now), projectNames: [:]) == nil)
    }

    @Test("An encrypted project name is not shown")
    func encryptedProject() {
        let names = TaskSummary.projectNames([
            Project(id: "a", name: "Home"), Project(id: "b", name: "enc:v2:eHl6"),
        ])
        #expect(names == ["a": "Home"])
    }
}

@Suite("Finding a task for Complete Task")
struct TaskShortcutQueryTests {
    @Test("Suggestions are Today (Overdue first) and then the Inbox, open tasks only, each once")
    func suggestions() async {
        let repository = makeShortcutRepository()
        let suggested = await TaskShortcutQuery.suggestedTasks(in: repository)
        let today = await repository.todaySnapshot().all.map(\.id).filter { $0 != "sealed" }
        let inbox = await repository.inboxSnapshot().map(\.id)
        #expect(suggested.map(\.id) == today + inbox.filter { !today.contains($0) })
        #expect(suggested.allSatisfy { !$0.isCompleted })
        #expect(!suggested.contains { $0.id == "sealed" }, "Encrypted titles are not offered")
        #expect(suggested.first?.id == T.electricityBill.en, "Overdue first")
    }

    @Test("Suggestions stop at the limit")
    func limit() async {
        let suggested = await TaskShortcutQuery.suggestedTasks(in: makeShortcutRepository(), limit: 3)
        #expect(suggested.count == 3)
    }

    @Test("Typing finds open tasks in the local copy; blank text finds nothing")
    func matching() async throws {
        let repository = makeShortcutRepository()
        let milk = try #require(await repository.task(T.buyMilk.en))
        let found = await TaskShortcutQuery.openTasks(matching: String(milk.title.prefix(4)), in: repository)
        #expect(found.contains { $0.id == milk.id })
        #expect(await TaskShortcutQuery.openTasks(matching: "   ", in: repository).isEmpty)

        // A completed task matches Search but is not offered.
        let plants = try #require(await repository.task(T.waterPlants.en))
        let foundDone = await TaskShortcutQuery.openTasks(matching: plants.title, in: repository)
        #expect(!foundDone.contains { $0.id == plants.id })
    }

    @Test("Tasks by ID keep the order given, include completed ones and skip unknown ones")
    func byID() async throws {
        let repository = makeShortcutRepository()
        let tasks = await TaskShortcutQuery.tasks(
            for: [T.prepareSlides.en, "missing", T.waterPlants.en, "sealed", T.prepareSlides.en, "in-sealed-project"],
            in: repository)
        #expect(tasks.map(\.id) == [T.prepareSlides.en, T.waterPlants.en, "in-sealed-project"])
        #expect(tasks[1].isCompleted)
        #expect(tasks[0].projectName == Fixtures.sample(.english).projects.first { $0.id == P.work.en }?.name)
        #expect(tasks[2].projectName == nil)
    }
}

@Suite("Complete Task")
struct CompleteTaskActionTests {
    @Test("Completes the task through the repository, and Undo reopens it")
    func completeAndUndo() async throws {
        let repository = makeShortcutRepository()
        let outcome = await CompleteTaskAction.complete(T.callPlumber.en, in: repository, at: now)
        guard case let .completed(title, commands) = outcome else {
            Issue.record("Expected completed, got \(outcome)")
            return
        }
        #expect(title == (await repository.task(T.callPlumber.en))?.title)
        #expect(commands.count == 1)
        #expect(await repository.task(T.callPlumber.en)?.completedAt == now)

        #expect(await CompleteTaskAction.undo(commands, in: repository))
        #expect(await repository.task(T.callPlumber.en)?.isCompleted == false)
    }

    @Test("Completing a parent completes its open subtasks, and Undo reopens them all")
    func subtree() async throws {
        let repository = makeShortcutRepository()
        let outcome = await CompleteTaskAction.complete(T.longTitle.en, in: repository, at: now)
        guard case let .completed(_, commands) = outcome else {
            Issue.record("Expected completed, got \(outcome)")
            return
        }
        #expect(commands.count == 2)
        #expect(await repository.task(T.labelBoxes.en)?.completedAt == now)
        #expect(await CompleteTaskAction.undo(commands, in: repository))
        #expect(await repository.task(T.longTitle.en)?.isCompleted == false)
        #expect(await repository.task(T.labelBoxes.en)?.isCompleted == false)
    }

    @Test("An account that keeps open subtasks completes only the parent")
    func keepsSubtasks() async {
        let repository = makeShortcutRepository()
        await repository.setKeepsOpenSubtasks(true)
        let outcome = await CompleteTaskAction.complete(T.longTitle.en, in: repository, at: now)
        guard case let .completed(_, commands) = outcome else {
            Issue.record("Expected completed, got \(outcome)")
            return
        }
        #expect(commands.count == 1)
        #expect(await repository.task(T.labelBoxes.en)?.isCompleted == false)
    }

    @Test("A completed or unknown task, or a repeating one without a date, is not written")
    func notWritten() async throws {
        let repository = makeShortcutRepository()
        let plants = try #require(await repository.task(T.waterPlants.en))
        #expect(
            await CompleteTaskAction.complete(plants.id, in: repository, at: now)
                == .alreadyCompleted(title: plants.title))
        #expect(await CompleteTaskAction.complete("missing", in: repository, at: now) == .notFound)

        var series = TaskItem(id: "series", title: "Water the herbs", createdAt: now)
        series.serverFacts.recurrence = "every day"
        let repeating = FixtureRepository(
            tasks: [series], calendar: Fixtures.referenceCalendar, now: { now })
        #expect(
            await CompleteTaskAction.complete("series", in: repeating, at: now) == .repeats(title: "Water the herbs"))
        #expect(await repeating.task("series")?.isCompleted == false)
        #expect(await repeating.pendingCommands().isEmpty)
    }

    @Test("A repeating task whose occurrence another completion took first counts as completed already (C-3)")
    func repeatingOccurrenceTaken() async {
        let (series, dates) = Fixtures.repeatingSeries(.english)
        let base = FixtureRepository(tasks: [series], calendar: Fixtures.referenceCalendar, now: { now })
        await base.setOccurrenceDates(dates, of: series.id)
        let repository = FailingWritesRepository(base: base, error: CommandError.occurrenceMoved(series.id)) { _ in
            true
        }
        #expect(
            await CompleteTaskAction.complete(series.id, in: repository, at: now)
                == .alreadyCompleted(title: series.title))
        #expect(await base.task(series.id)?.due == series.due)
    }

    @Test("A repeating task completes its occurrence through the server; offline it needs a connection (#221)")
    func repeatingTask() async throws {
        let (series, dates) = Fixtures.repeatingSeries(.english)
        let repository = FixtureRepository(tasks: [series], calendar: Fixtures.referenceCalendar, now: { now })
        await repository.setOccurrenceDates(dates, of: series.id)

        await repository.setOffline(true)
        #expect(
            await CompleteTaskAction.complete(series.id, in: repository, at: now)
                == .needsConnection(title: series.title))
        #expect(await repository.task(series.id)?.due == series.due)

        await repository.setOffline(false)
        let outcome = await CompleteTaskAction.complete(series.id, in: repository, at: now)
        guard case let .completed(title, commands) = outcome else {
            Issue.record("Expected completed, got \(outcome)")
            return
        }
        #expect(title == series.title)
        let today = try #require(series.due?.date)
        #expect(await repository.task(series.id)?.due == .allDay(today.adding(days: 7)))
        #expect(await CompleteTaskAction.undo(commands, in: repository))
        #expect(await repository.task(series.id)?.due == .allDay(today))
    }

    @Test("A write the device cannot store is reported, and nothing is completed")
    func notStored() async {
        let repository = makeShortcutRepository()
        await repository.setFailure(.throwing(.timeout()))
        let outcome = await CompleteTaskAction.complete(T.callPlumber.en, in: repository, at: now)
        #expect(outcome == .notStored)
        #expect(await repository.task(T.callPlumber.en)?.isCompleted == false)
    }

    @Test("A subtask that cannot be stored is a partial completion; Reopen takes back what was stored, and a new run completes all (#37)")
    func partialCompletion() async throws {
        var data = Fixtures.sample(.english)
        data.tasks += twoSubtasks(of: T.callPlumber.en, at: now)
        let base = FixtureRepository(
            projects: data.projects, tasks: data.tasks, calendar: Fixtures.referenceCalendar, now: { now })
        let blocked = FailingTasks(["child-b"])
        let repository = FailingWritesRepository(base: base) { blocked.contains($0.taskID) }

        let outcome = await CompleteTaskAction.complete(T.callPlumber.en, in: repository, at: now)
        guard case let .partiallyCompleted(_, commands, failedSubtasks) = outcome else {
            Issue.record("Expected a partial completion, got \(outcome)")
            return
        }
        #expect(failedSubtasks == 1)
        #expect(commands.count == 2, "The task's and the first subtask's completion, for Undo")
        #expect(await base.task("child-a")?.isCompleted == true)
        #expect(await base.task("child-b")?.isCompleted == false)
        let receipt = try #require(CompletionReceipt(outcome))
        #expect(receipt.commands == commands, "Reopen is offered for what was stored")

        #expect(await CompleteTaskAction.reopen(receipt.commands, in: repository) == .reopened)
        #expect(await base.task(T.callPlumber.en)?.isCompleted == false)
        #expect(await base.task("child-a")?.isCompleted == false)

        blocked.clear()
        let again = await CompleteTaskAction.complete(T.callPlumber.en, in: repository, at: now)
        guard case let .completed(_, all) = again else {
            Issue.record("Expected completed, got \(again)")
            return
        }
        #expect(all.count == 3)
        #expect(await base.task("child-b")?.isCompleted == true)
    }

    @Test("An account that keeps open subtasks is a full success, not a partial one (#37)")
    func keptSubtasksAreNoFailure() async {
        var data = Fixtures.sample(.english)
        data.tasks += twoSubtasks(of: T.callPlumber.en, at: now)
        let base = FixtureRepository(
            projects: data.projects, tasks: data.tasks, calendar: Fixtures.referenceCalendar, now: { now })
        await base.setKeepsOpenSubtasks(true)
        let repository = FailingWritesRepository(base: base) { $0.taskID == "child-b" }

        let outcome = await CompleteTaskAction.complete(T.callPlumber.en, in: repository, at: now)
        guard case let .completed(_, commands) = outcome else {
            Issue.record("Expected completed, got \(outcome)")
            return
        }
        #expect(commands.count == 1)
        #expect(await base.task("child-a")?.isCompleted == false)
    }
}

/// Issue #420: Complete Task's result names the task and offers Reopen, which takes back
/// exactly what that run completed, as the app's Undo would.
@Suite("Complete Task's result and Reopen")
struct CompleteTaskReopenTests {
    @Test("The result names the task; an encrypted or blank title gets the text without it")
    func resultTitle() {
        let commands: [CommandID] = ["c1"]
        #expect(CompletionReceipt(.completed(title: "  Call the plumber ", commands: commands))?.title == "Call the plumber")
        #expect(CompletionReceipt(.completed(title: encryptedTitle, commands: commands))?.title == nil)
        #expect(CompletionReceipt(.completed(title: "   ", commands: commands))?.title == nil)
        #expect(CompletionReceipt(.completed(title: encryptedTitle, commands: commands))?.commands == commands)
        #expect(CompletionReceipt.visibleTitle(encryptedTitle) == nil)
        #expect(CompletionReceipt.visibleTitle("Buy milk") == "Buy milk")
    }

    @Test("Only a completion has a receipt, so only a completion offers Reopen")
    func onlyCompletions() {
        #expect(CompletionReceipt(.alreadyCompleted(title: "Buy milk")) == nil)
        #expect(CompletionReceipt(.repeats(title: "Buy milk")) == nil)
        #expect(CompletionReceipt(.needsConnection(title: "Buy milk")) == nil)
        #expect(CompletionReceipt(.notFound) == nil)
        #expect(CompletionReceipt(.notStored) == nil)
        #expect(CompletionReceipt(.completed(title: "Buy milk", commands: [])) == nil)
    }

    @Test("The command IDs survive the trip through the Reopen button's parameters")
    func parameters() {
        let receipt = CompletionReceipt(title: "Buy milk", commands: ["first", "second"])
        #expect(receipt.commandValues == ["first", "second"])
        #expect(CompletionReceipt.commands(from: receipt.commandValues) == receipt.commands)
        #expect(CompletionReceipt.commands(from: ["ok", "", "not an id"]) == ["ok"])
    }

    @Test("Reopen reopens exactly the task that was completed; a second Reopen writes nothing")
    func reopen() async throws {
        let repository = makeShortcutRepository()
        let outcome = await CompleteTaskAction.complete(T.callPlumber.en, in: repository, at: now)
        let receipt = try #require(CompletionReceipt(outcome))
        #expect(receipt.title == (await repository.task(T.callPlumber.en))?.title)
        #expect(await repository.task(T.callPlumber.en)?.isCompleted == true)

        let commands = CompletionReceipt.commands(from: receipt.commandValues)
        #expect(await CompleteTaskAction.reopen(commands, in: repository) == .reopened)
        #expect(await repository.task(T.callPlumber.en)?.isCompleted == false)

        #expect(await CompleteTaskAction.reopen(commands, in: repository) == .alreadyReopened)
        #expect(await repository.task(T.callPlumber.en)?.isCompleted == false)
    }

    @Test("Reopen also reopens the subtasks the completion completed, and no other task")
    func reopenSubtree() async throws {
        let repository = makeShortcutRepository()
        // Completed before, by itself: Reopen must leave it completed.
        _ = await CompleteTaskAction.complete(T.callPlumber.en, in: repository, at: now)
        let receipt = try #require(
            CompletionReceipt(await CompleteTaskAction.complete(T.longTitle.en, in: repository, at: now)))
        #expect(receipt.commands.count == 2)

        #expect(await CompleteTaskAction.reopen(receipt.commands, in: repository) == .reopened)
        #expect(await repository.task(T.longTitle.en)?.isCompleted == false)
        #expect(await repository.task(T.labelBoxes.en)?.isCompleted == false)
        #expect(await repository.task(T.callPlumber.en)?.isCompleted == true)
    }

    @Test("A repeating task goes back to the occurrence that was completed, not to the current one")
    func reopenRepeating() async throws {
        let (series, dates) = Fixtures.repeatingSeries(.english)
        let repository = FixtureRepository(tasks: [series], calendar: Fixtures.referenceCalendar, now: { now })
        await repository.setOccurrenceDates(dates, of: series.id)
        let today = try #require(series.due?.date)

        let first = try #require(
            CompletionReceipt(await CompleteTaskAction.complete(series.id, in: repository, at: now)))
        #expect(first.title == series.title)
        #expect(await repository.task(series.id)?.due == .allDay(today.adding(days: 7)))

        #expect(await CompleteTaskAction.reopen(first.commands, in: repository) == .reopened)
        let reopened = try #require(await repository.task(series.id))
        #expect(reopened.due == .allDay(today))
        #expect(!reopened.isCompleted)
        #expect(reopened.currentOccurrence == today)
        #expect(await CompleteTaskAction.reopen(first.commands, in: repository) == .alreadyReopened)
        #expect(await repository.task(series.id)?.due == .allDay(today))
    }

    @Test("Reopen of an unknown completion, of none, or one that cannot be stored fails and writes nothing")
    func reopenFails() async throws {
        let repository = makeShortcutRepository()
        #expect(await CompleteTaskAction.reopen([], in: repository) == .failed)
        #expect(await CompleteTaskAction.reopen(["from-another-account"], in: repository) == .failed)

        let receipt = try #require(
            CompletionReceipt(await CompleteTaskAction.complete(T.callPlumber.en, in: repository, at: now)))
        await repository.setFailure(.throwing(.timeout()))
        #expect(await CompleteTaskAction.reopen(receipt.commands, in: repository) == .failed)
        #expect(await repository.task(T.callPlumber.en)?.isCompleted == true)
    }
}

/// Issue #400: fixture and demo data never reach the system's search index.
@Suite("What may be indexed in Spotlight")
struct SpotlightLaunchModeTests {
    @Test("Only the live account is indexed; fixtures and the fake sign-in never are")
    func modes() {
        #expect(AppLaunchMode.live.indexesSpotlight)
        #expect(!AppLaunchMode.fixtures.indexesSpotlight)
        #expect(!AppLaunchMode.fakeSignIn.indexesSpotlight)
        #expect(
            !AppLaunchMode.resolve(arguments: ["Dayline", "--fixtures"], fixtureScenario: nil, allowsTestModes: true)
                .indexesSpotlight)
    }
}
