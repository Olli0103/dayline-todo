import Foundation
import Testing
import OpenTodoFixtures
import OpenTodoModel
@testable import OpenTodoRepository

typealias T = Fixtures.SampleTask

private func makeRepository(
    _ language: FixtureLanguage = .english,
    latency: Duration = .zero
) -> FixtureRepository {
    let data = Fixtures.sample(language)
    return FixtureRepository(
        projects: data.projects,
        tasks: data.tasks,
        places: data.places,
        reminders: data.reminders,
        latency: latency,
        calendar: Fixtures.referenceCalendar,
        now: { Fixtures.referenceDate }
    )
}

/// The first value from `stream` that satisfies `predicate`, or `nil` after `timeout`.
private func value<Element: Sendable>(
    from stream: AsyncStream<Element>,
    timeout: Duration = .seconds(5),
    where predicate: @escaping @Sendable (Element) -> Bool = { _ in true }
) async -> Element? {
    await withTaskGroup(of: Element?.self) { group in
        group.addTask {
            for await element in stream where predicate(element) { return element }
            return nil
        }
        group.addTask {
            try? await Task.sleep(for: timeout)
            return nil
        }
        let result = await group.next() ?? nil
        group.cancelAll()
        return result
    }
}

private func edited(_ task: TaskItem) -> TaskItem {
    var task = task
    task.title = "Buy oat milk"
    task.due = .allDay(year: 2026, month: 3, day: 20)
    return task
}

@Suite("FixtureRepository")
struct FixtureRepositoryTests {
    let now = Fixtures.referenceDate

    @Test("Queries return the fixture buckets, Inbox, projects and search results")
    func queries() async {
        let repository = makeRepository()
        let today = await value(from: repository.today())
        #expect(
            today?.overdue.map(\.id)
                == [T.electricityBill, .renewPassport, .cancelMembership, .expenseReport].map { $0.id(.english) })
        #expect(
            today?.today.map(\.id)
                == [T.callPlumber, .standUpNotes, .longTitle, .tokyoCall, .returnContract, .summerParty].map {
                    $0.id(.english)
                })
        #expect(today?.evening.map(\.id) == [T.packGymBag, .callParents].map { $0.id(.english) })

        // Inbox = no project and no plan: undated tasks without a project and without a
        // start; a deadline alone (print photos) does not take a task out.
        let inbox = await value(from: repository.inbox())
        #expect(inbox?.map(\.id) == [T.buyMilk, .weekendIdeas, .printPhotos].map { $0.id(.english) })

        let projects = await value(from: repository.projects())
        #expect(projects?.count == 4)

        let garden = await value(from: repository.project(Fixtures.SampleProject.garden.id(.english)))
        #expect(garden == [])
        let home = await value(from: repository.project(Fixtures.SampleProject.home.id(.english)))
        // Water the plants is completed and not listed; the deferred shed is (WP-27b).
        #expect(
            home?.map(\.id)
                == [T.longTitle, .labelBoxes, .renewPassport, .packGymBag, .cancelMembership, .paintShed].map {
                    $0.id(.english)
                })

        let status = await value(from: repository.status())
        #expect(status == RepositoryStatus(lastSyncedAt: now))
    }

    @Test("Search ignores case and diacritics, matches notes, lists open tasks first")
    func search() async {
        let repository = makeRepository(.german)
        #expect(await repository.searchSnapshot("KÜCHE").map(\.id) == [T.callPlumber.id(.german)])
        #expect(await repository.searchSnapshot("kuche").map(\.id) == [T.callPlumber.id(.german)])
        #expect(await repository.searchSnapshot("flohmarkt").map(\.id) == [T.weekendIdeas.id(.german)])
        #expect(await repository.searchSnapshot("   ").isEmpty)
        let results = await value(from: repository.search("en"))
        #expect(results?.last?.isCompleted == true)
    }

    @Test("Completing a task updates Today and can be undone")
    func completeAndUndo() async throws {
        let repository = makeRepository()
        let taskID = T.callPlumber.id(.english)
        let today = repository.today()

        let commandID = try await repository.perform(.complete(id: "c1", taskID: taskID, completedAt: now))
        #expect(commandID == "c1")
        let afterComplete = await value(from: today) { !$0.today.contains { $0.id == taskID } }
        #expect(afterComplete != nil)
        #expect(await repository.task(taskID)?.isCompleted == true)

        let undoID = try await repository.undo("c1")
        #expect(undoID != "c1")
        let afterUndo = await value(from: today) { $0.today.contains { $0.id == taskID } }
        #expect(afterUndo?.today.first?.id == taskID)
        #expect(await repository.task(taskID)?.isCompleted == false)

        await #expect(throws: CommandError.alreadyUndone("c1")) { try await repository.undo("c1") }
        await #expect(throws: CommandError.unknownCommand("nope")) { try await repository.undo("nope") }

        // Undoing the undo redoes the completion.
        try await repository.undo(undoID)
        #expect(await repository.task(taskID)?.isCompleted == true)
    }

    @Test("Every command kind can be performed and undone", arguments: Command.Kind.allCases)
    func performAndUndoEveryKind(kind: Command.Kind) async throws {
        let repository = makeRepository()
        let existing = try #require(await repository.task(T.buyMilk.id(.english)))
        let completed = try #require(await repository.task(T.waterPlants.id(.english)))
        let gymTask = T.cancelMembership.id(.english)
        let gymReminder = try #require(await repository.reminder(Fixtures.SampleReminder.gymArrive.id(.english)))
        // A comment to delete (issue #159).
        let seed = try #require(Command.addComment(to: existing, text: "Seed", authorID: "account-a", at: now, id: "seed"))
        try await repository.perform(seed)
        let seededComment = try #require(await repository.commentsSnapshot(of: existing.id).first)
        func state() async -> [String] {
            await repository.allTasks().map { "\($0)" } + repository.remindersSnapshot(of: gymTask).map { "\($0)" }
                + repository.commentsSnapshot(of: existing.id).filter { !$0.isDeleted }.map { "\($0)" }
        }
        let before = await state()
        let command: Command = switch kind {
        case .create:
            .create(id: "c", task: TaskItem(draft: TaskDraft(title: "New"), id: "new", createdAt: now))
        case .complete:
            .complete(id: "c", taskID: existing.id, completedAt: now)
        case .uncomplete:
            try #require(Command.uncomplete(completed, id: "c"))
        case .update:
            try #require(Command.update(existing, to: edited(existing), id: "c"))
        case .move:
            try #require(Command.move(existing, toProject: Fixtures.SampleProject.garden.id(.english), id: "c"))
        case .delete:
            .delete(id: "c", task: existing)
        case .addReminder:
            .addLocationReminder(
                to: try #require(await repository.task(gymTask)), kind: .leave, reminderID: "new-reminder", at: now,
                id: "c")
        case .updateReminder:
            try #require(Command.changeLocationReminder(gymReminder, radiusMeters: 500, id: "c"))
        case .deleteReminder:
            .removeReminder(gymReminder, id: "c")
        case .addComment:
            try #require(Command.addComment(to: existing, text: "Agreed", authorID: "account-a", at: now, id: "c"))
        case .deleteComment:
            .deleteComment(seededComment, id: "c")
        }
        try await repository.perform(command)
        #expect(await state() != before)
        try await repository.undo("c")
        #expect(await state() == before)
    }

    @Test("Performing the same command ID twice applies it once")
    func duplicateDelivery() async throws {
        let repository = makeRepository()
        let draft = TaskDraft(title: "  Milch kaufen  ")
        let first = try await repository.create(draft, taskID: "dictated", commandID: "watch-1", at: now)
        let second = try await repository.create(draft, taskID: "dictated", commandID: "watch-1", at: now)
        #expect(first == second)
        let inbox = await repository.inboxSnapshot()
        #expect(inbox.filter { $0.id == "dictated" }.count == 1)
        #expect(inbox.first { $0.id == "dictated" }?.title == "Milch kaufen")
    }

    @Test("Offline: writes stay local and pending, undo cancels them, going online syncs")
    func offline() async throws {
        let repository = makeRepository()
        let taskID = T.buyMilk.id(.english)
        await repository.setOffline(true)

        try await repository.perform(.complete(id: "c1", taskID: taskID, completedAt: now))
        try await repository.perform(.move(
            id: "c2", taskID: T.weekendIdeas.id(.english),
            from: .none, to: TaskPlacement(projectID: Fixtures.SampleProject.home.id(.english))
        ))
        #expect(await repository.task(taskID)?.syncState == .notSynced)
        #expect(await repository.statusSnapshot().pendingChangeCount == 2)
        #expect(await repository.statusSnapshot().isOffline)

        // Undo of a change that was never sent cancels it instead of queueing the inverse.
        try await repository.undo("c1")
        #expect(await repository.pendingCommands().map(\.id) == ["c2"])
        #expect(await repository.task(taskID)?.syncState == .synced)
        #expect(await repository.task(taskID)?.isCompleted == false)

        await repository.setOffline(false)
        let status = await value(from: repository.status()) { $0.pendingChangeCount == 0 }
        #expect(status?.isOffline == false)
        #expect(await repository.task(T.weekendIdeas.id(.english))?.syncState == .synced)
    }

    @Test("Undo of a synced change queues the inverse while offline")
    func undoSyncedWhileOffline() async throws {
        let repository = makeRepository()
        try await repository.perform(.complete(id: "c1", taskID: T.buyMilk.id(.english), completedAt: now))
        #expect(await repository.pendingCommands().isEmpty)
        await repository.setOffline(true)
        let undoID = try await repository.undo("c1")
        let pending = await repository.pendingCommands()
        #expect(pending.map(\.id) == [undoID])
        #expect(pending.first?.kind == .uncomplete)
    }

    @Test("Injected failures throw AppError and change nothing")
    func throwingFailure() async throws {
        let repository = makeRepository()
        let taskID = T.buyMilk.id(.english)
        await repository.setFailure(.throwing(.accessExpired))
        await #expect(throws: AppError.accessExpired) {
            try await repository.perform(.complete(id: "c1", taskID: taskID, completedAt: now))
        }
        #expect(await repository.task(taskID)?.isCompleted == false)

        await repository.setFailure(.throwingOnce(.offline))
        await #expect(throws: AppError.offline) {
            try await repository.perform(.complete(id: "c1", taskID: taskID, completedAt: now))
        }
        // The one-shot failure has cleared; the same command ID now succeeds.
        try await repository.perform(.complete(id: "c1", taskID: taskID, completedAt: now))
        #expect(await repository.task(taskID)?.isCompleted == true)
    }

    @Test("A failed sync keeps the change, marks it failed and can be retried")
    func failingSync() async throws {
        let repository = makeRepository()
        let taskID = T.buyMilk.id(.english)
        await repository.setFailure(.failingSync(.server(statusCode: 500)))
        try await repository.perform(.update(
            id: "c1", taskID: taskID,
            changes: TaskChanges(title: FieldChange(old: "Buy milk", new: "Buy oat milk"))
        ))
        let task = await repository.task(taskID)
        #expect(task?.title == "Buy oat milk")
        #expect(task?.syncState == .failed(.server(statusCode: 500)))
        let status = await repository.statusSnapshot()
        #expect(status.failedChangeCount == 1)
        #expect(status.lastError == .server(statusCode: 500))

        await repository.retryFailed()
        #expect(await repository.task(taskID)?.syncState == .failed(.server(statusCode: 500)))

        await repository.setFailure(nil)
        await repository.retryFailed()
        #expect(await repository.task(taskID)?.syncState == .synced)
        #expect(await repository.statusSnapshot() == RepositoryStatus(lastSyncedAt: now))
    }

    @Test("Deletes are tombstones hidden from every query; undo restores")
    func deleteIsTombstone() async throws {
        let repository = makeRepository()
        let task = try #require(await repository.task(T.callPlumber.id(.english)))
        try await repository.perform(.delete(task, id: "d1"))
        #expect(await repository.task(task.id)?.isDeleted == true)
        #expect(!(await repository.todaySnapshot().today.contains { $0.id == task.id }))
        #expect(await repository.searchSnapshot("plumber").isEmpty)
        #expect(!(await repository.allTasks().contains { $0.id == task.id }))
        try await repository.undo("d1")
        #expect(await repository.task(task.id) == task)
        #expect(await repository.searchSnapshot("plumber").map(\.id) == [task.id])
    }

    @Test("A refused reminder command keeps the reminder and records the refusal")
    func rejectedReminder() async throws {
        let repository = makeRepository()
        let reminder = try #require(await repository.reminder(Fixtures.SampleReminder.gymArrive.id(.english)))
        await repository.setFailure(.rejecting(reason: "forbidden"))
        let dismiss = try #require(Command.dismissReminder(reminder, at: now, id: "r1"))
        try await repository.perform(dismiss)
        #expect(await repository.reminder(reminder.id) == reminder)
        #expect(await repository.commandSyncStateSnapshot("r1") == .rejected(reason: "forbidden"))
        #expect(await repository.task(reminder.taskID)?.syncState == .rejected(reason: "forbidden"))
        #expect(await repository.pendingCommands().isEmpty)
    }

    @Test("A refused write keeps the server's value and is marked rejected")
    func rejected() async throws {
        let repository = makeRepository()
        let task = try #require(await repository.task(T.buyMilk.id(.english)))
        await repository.setFailure(.rejecting(reason: "forbidden"))
        try await repository.perform(.complete(task, at: now, id: "c1"))
        let after = try #require(await repository.task(task.id))
        #expect(!after.isCompleted)
        #expect(after.syncState == .rejected(reason: "forbidden"))
        #expect(await repository.pendingCommands().isEmpty)

        await repository.setFailure(nil)
        try await repository.perform(.complete(task, at: now, id: "c2"))
        #expect(await repository.task(task.id)?.syncState == .synced)
        #expect(await repository.task(task.id)?.isCompleted == true)
    }

    @Test("Writes wait for the simulated latency")
    func latency() async throws {
        let repository = makeRepository(latency: .milliseconds(150))
        let clock = ContinuousClock()
        let start = clock.now
        try await repository.perform(.complete(id: "c1", taskID: T.buyMilk.id(.english), completedAt: now))
        #expect(clock.now - start >= .milliseconds(150))
    }

    @Test("Works with the 2,000-task fixture")
    func largeList() async throws {
        let data = Fixtures.largeTaskList()
        let repository = FixtureRepository(
            projects: data.projects, tasks: data.tasks,
            calendar: Fixtures.referenceCalendar, now: { Fixtures.referenceDate }
        )
        #expect(await repository.allTasks().count == 2_000)
        let today = await value(from: repository.today())
        let expected = TodayBucketing.buckets(for: data.tasks, now: now, calendar: Fixtures.referenceCalendar)
        #expect(today == expected)
    }
}
