import Foundation
import Testing
import OpenTodoFeatures
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoRepository

@Suite("List models")
@MainActor
struct ListModelTests {
    @Test("Today shows Overdue and Today from the repository")
    func today() async {
        let (lists, run) = makeLists(makeRepository())
        defer { run.cancel() }
        #expect(await eventually { lists.today.phase == .content })
        let overdue = [T.electricityBill, .renewPassport, .cancelMembership, .expenseReport].map(\.en)
        #expect(lists.today.buckets.overdue.map(\.id) == overdue)
        #expect(lists.today.tasks.first?.id == T.electricityBill.en)
        // Every group, This Evening last (WP-27b).
        #expect(lists.today.tasks.last?.id == T.callParents.en)
        #expect(lists.today.tasks.count == lists.today.buckets.count)
    }

    @Test("Today's sections: Overdue, the day, then This Evening below the day's tasks")
    func todaySections() async {
        let (lists, run) = makeLists(makeRepository())
        defer { run.cancel() }
        let today = lists.today
        #expect(await eventually { today.phase == .content })
        #expect(today.sections.map(\.group) == [.overdue, .today, .evening])
        #expect(today.sections.map(\.tasks) == [today.buckets.overdue, today.buckets.today, today.buckets.evening])
        #expect(today.sections.flatMap(\.tasks) == today.buckets.all)
        #expect(today.tasks(in: .evening).map(\.id) == [T.packGymBag.en, T.callParents.en])
        #expect(!today.tasks(in: .today).contains { $0.evening }, "Evening tasks are only in their own group")

        // A group without tasks is left out.
        for task in today.tasks(in: .evening) {
            await today.toggleCompletion(of: task)
        }
        #expect(await eventually { today.sections.map(\.group) == [.overdue, .today] })
    }

    @Test("Completing from a list's checkmark removes the row and offers undo; the haptic plays once it is stored")
    func completeAndUndo() async {
        let repository = makeRepository()
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }
        #expect(await eventually { lists.today.phase == .content })
        let plumber = lists.today.buckets.today.first { $0.id == T.callPlumber.en }!

        await lists.today.toggleCompletion(of: plumber)
        #expect(lists.undo.toast?.action == .completed(title: plumber.title))
        #expect(
            lists.undo.completionFeedbackCount == 1,
            "The list plays the haptic once the completion is stored; the row's circle plays none (#36)")
        #expect(await eventually { !lists.today.tasks.contains { $0.id == plumber.id } })
        #expect(await repository.task(plumber.id)?.isCompleted == true)

        await lists.undo.undo()
        #expect(lists.undo.toast == nil)
        #expect(await eventually { lists.today.tasks.contains { $0.id == plumber.id } })
        #expect(await repository.task(plumber.id)?.isCompleted == false)
        #expect(lists.undo.completionFeedbackCount == 1, "Undo plays no completion haptic")
    }

    @Test(
        "A completion that cannot be stored plays no success haptic, keeps the task open and explains why (#36)",
        arguments: [FixtureRepository.Failure.throwing(.offline), .storageFailingOnce])
    func failedCompletionPlaysNoHaptic(failure: FixtureRepository.Failure) async throws {
        let repository = makeRepository()
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }
        #expect(await eventually { lists.today.phase == .content })
        let plumber = try #require(lists.today.buckets.today.first { $0.id == T.callPlumber.en })
        await repository.setFailure(failure)

        await lists.today.toggleCompletion(of: plumber)
        #expect(lists.undo.completionFeedbackCount == 0)
        #expect(lists.undo.toast == nil)
        #expect(lists.undo.failure != nil, "The banner explains the failure, with Retry")
        #expect(await repository.task(plumber.id)?.isCompleted == false)
        #expect(lists.today.tasks.contains { $0.id == plumber.id }, "The task stays in the list, actionable")

        // A second try once the database can be written again is a full success.
        await repository.setFailure(nil)
        await lists.today.toggleCompletion(of: plumber)
        #expect(lists.undo.completionFeedbackCount == 1)
        #expect(await repository.task(plumber.id)?.isCompleted == true)
    }

    @Test("Empty lists are empty, not loading, once the fixture copy is synced")
    func emptyStates() async {
        let (lists, run) = makeLists(makeRepository(empty: true))
        defer { run.cancel() }
        #expect(await eventually { lists.inbox.phase == .empty })
        // Today observes the day parts setting next to its list (issue #166), so its first
        // snapshot can land a moment after the Inbox's.
        #expect(await eventually { lists.today.phase == .empty })
        #expect(lists.projects.phase == .empty)
    }

    @Test("Offline keeps the content and shows last sync and pending changes")
    func offlineWithCache() async {
        let repository = makeRepository()
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }
        #expect(await eventually { lists.inbox.phase == .content })
        await repository.setOffline(true)
        let milk = lists.inbox.tasks.first { $0.id == T.buyMilk.en }!
        await lists.inbox.toggleCompletion(of: milk)

        #expect(
            await eventually {
                lists.status.banner == .offline(lastSyncedAt: Fixtures.referenceDate, pendingChanges: 1)
            })
        #expect(lists.inbox.phase == .content)
        #expect(lists.search.isOffline)

        await repository.setOffline(false)
        #expect(await eventually { lists.status.banner == nil })
    }

    @Test("A failed sync marks the row Not synced; Retry clears it")
    func failedSync() async {
        let repository = makeRepository()
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }
        #expect(await eventually { lists.inbox.phase == .content })
        await repository.setFailure(.failingSync(.server(statusCode: 503)))
        let ideas = lists.inbox.tasks.first { $0.id == T.weekendIdeas.en }!
        let detail = lists.detailModel(ideas.id, initialTask: ideas)
        let detailRun = Task { await detail.run() }
        defer { detailRun.cancel() }
        detail.titleDraft = "Ideas for the long weekend"
        await detail.commitTitle()

        #expect(
            await eventually {
                lists.status.banner == .notSynced(failedChanges: 1, error: .server(statusCode: 503))
            })
        #expect(
            await eventually {
                lists.inbox.tasks.first { $0.id == ideas.id }?.syncState == .failed(.server(statusCode: 503))
            })

        await repository.setFailure(nil)
        await lists.status.retryFailedChanges()
        #expect(await eventually { lists.status.banner == nil })
        #expect(await eventually { lists.inbox.tasks.first { $0.id == ideas.id }?.syncState == .synced })
    }

    @Test("A write that can't be stored keeps the row and offers Retry with the same command")
    func failedWrite() async {
        let repository = makeRepository()
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }
        #expect(await eventually { lists.today.phase == .content })
        await repository.setFailure(.throwing(.offline))
        let plumber = lists.today.tasks.first { $0.id == T.callPlumber.en }!

        await lists.today.toggleCompletion(of: plumber)
        #expect(lists.undo.failure?.reason == .needsConnection(.offline))
        #expect(lists.undo.failure?.canRetry == true)
        #expect(lists.undo.toast == nil)
        #expect(await staysTrue { lists.today.tasks.contains { $0.id == plumber.id } })

        await repository.setFailure(nil)
        await lists.undo.retry()
        #expect(lists.undo.failure == nil)
        #expect(lists.undo.toast?.action == .completed(title: plumber.title))
        #expect(await eventually { !lists.today.tasks.contains { $0.id == plumber.id } })
    }

    @Test("A change the device can't store says so and offers Retry, and Retry stores it once")
    func storageFailure() async {
        let repository = makeRepository()
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }
        #expect(await eventually { lists.today.phase == .content })
        await repository.setFailure(.storageFailingOnce)
        let plumber = lists.today.tasks.first { $0.id == T.callPlumber.en }!

        await lists.today.toggleCompletion(of: plumber)
        #expect(lists.undo.failure?.reason == .storage)
        #expect(lists.undo.failure?.canRetry == true)
        #expect(lists.undo.toast == nil)

        await lists.undo.retry()
        #expect(lists.undo.failure == nil)
        #expect(lists.undo.toast?.action == .completed(title: plumber.title))
        #expect(await repository.task(plumber.id)?.isCompleted == true)

        // Undo fails the same way and keeps its own Retry.
        await repository.setFailure(.storageFailingOnce)
        await lists.undo.undo()
        #expect(lists.undo.failure?.reason == .storage)
        #expect(lists.undo.failure?.isUndo == true)
        await lists.undo.retry()
        #expect(lists.undo.failure == nil)
        #expect(await repository.task(plumber.id)?.isCompleted == false)
    }

    @Test("Starting Retry from an alert clears the failure at once, then stores the change")
    func startRetry() async {
        let repository = makeRepository()
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }
        #expect(await eventually { lists.today.phase == .content })
        await repository.setFailure(.throwing(.offline))
        let plumber = lists.today.tasks.first { $0.id == T.callPlumber.en }!
        await lists.today.toggleCompletion(of: plumber)
        #expect(lists.undo.failure != nil)

        await repository.setFailure(nil)
        lists.undo.startRetry()
        #expect(lists.undo.failure == nil, "Cleared before the command runs, so the alert stays closed")
        #expect(await eventually { lists.undo.toast?.action == .completed(title: plumber.title) })
        #expect(await eventually { !lists.today.tasks.contains { $0.id == plumber.id } })
    }

    @Test("A failed undo is kept for Retry")
    func failedUndo() async {
        let repository = makeRepository()
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }
        var reversals: [UndoAction] = []
        lists.undo.onRevert = { action, _ in reversals.append(action) }
        #expect(await eventually { lists.inbox.phase == .content })
        let milk = lists.inbox.tasks.first { $0.id == T.buyMilk.en }!
        await lists.inbox.toggleCompletion(of: milk)
        await repository.setFailure(.throwingOnce(.timeout()))

        await lists.undo.undo()
        #expect(lists.undo.failure?.isUndo == true)
        #expect(reversals.isEmpty)
        #expect(await repository.task(milk.id)?.isCompleted == true)

        await lists.undo.retry()
        #expect(lists.undo.failure == nil)
        #expect(reversals == [.completed(title: milk.title)])
        #expect(await repository.task(milk.id)?.isCompleted == false)
    }

    @Test("A command that no longer fits is a conflict without Retry")
    func conflict() async {
        let repository = makeRepository()
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }
        let ghost = TaskItem(id: "missing-task", title: "Ghost", createdAt: Fixtures.referenceDate)
        await lists.today.toggleCompletion(of: ghost)
        #expect(lists.undo.failure?.reason == .conflict)
        #expect(lists.undo.failure?.canRetry == false)
        lists.undo.dismissFailure()
        #expect(lists.undo.failure == nil)
    }

    @Test("VoiceOver can keep the toast visible, and Undo survives its timeout")
    func toastTimeout() async {
        let repository = makeRepository()
        let (lists, run) = makeLists(repository, toastDuration: .milliseconds(20))
        defer { run.cancel() }
        #expect(await eventually { lists.inbox.phase == .content })
        lists.undo.autoDismissesToast = false
        let task = lists.inbox.tasks[0]
        await lists.inbox.toggleCompletion(of: task)
        #expect(await staysTrue(for: .milliseconds(120)) { lists.undo.toast != nil })
        lists.undo.autoDismissesToast = true
        #expect(await eventually { lists.undo.toast == nil })
        #expect(lists.undo.latestUndo?.action == .completed(title: task.title))
        await lists.undo.undo()
        #expect(await repository.task(task.id)?.isCompleted == false)
        #expect(lists.undo.latestUndo == nil)
    }

    @Test("Projects are listed with sub-projects below their parent")
    func projects() async {
        let (lists, run) = makeLists(makeRepository())
        defer { run.cancel() }
        #expect(await eventually { lists.projects.phase == .content })
        #expect(lists.projects.rows.map(\.id) == [P.home.en, P.longName.en, P.work.en, P.garden.en])
        #expect(lists.projects.rows.map(\.depth) == [0, 1, 0, 0])
        #expect(lists.projects.name(for: P.work.en) == "Work")
        #expect(lists.projects.name(for: nil) == nil)
    }

    @Test("Orphans and cycles still show every project")
    func hierarchyEdgeCases() {
        let projects = [
            Project(id: "a", name: "A", position: 1, parentID: "b"),
            Project(id: "b", name: "B", position: 2, parentID: "a"),
            Project(id: "c", name: "C", position: 3, parentID: "unknown"),
            Project(id: "d", name: "D", position: 4, parentID: "c"),
        ]
        let rows = ProjectsModel.hierarchy(of: projects)
        #expect(Set(rows.map(\.id)) == ["a", "b", "c", "d"])
        #expect(rows.first { $0.id == "d" }?.depth == 1)
    }

    @Test("A project shows its open tasks; an unknown project is missing")
    func project() async {
        let (lists, run) = makeLists(makeRepository())
        defer { run.cancel() }
        let work = lists.projectModel(P.work.en)
        let workRun = Task { await work.run() }
        defer { workRun.cancel() }
        #expect(await eventually { work.phase == .content && work.project != nil })
        #expect(work.tasks.map(\.id).contains(T.expenseReport.en))
        #expect(work.isMissing == false)

        let garden = lists.projectModel(P.garden.en)
        let gardenRun = Task { await garden.run() }
        defer { gardenRun.cancel() }
        #expect(await eventually { garden.phase == .empty })

        let gone = lists.projectModel("deleted-project")
        #expect(await eventually { gone.isMissing })
    }

    @Test("Search follows the query, keeps completed tasks and says when nothing matches")
    func search() async {
        let (lists, run) = makeLists(makeRepository())
        defer { run.cancel() }
        let search = lists.search
        #expect(search.phase == .idle)

        search.query = "MILK"
        #expect(await eventually { search.phase == .results })
        #expect(search.results.map(\.id) == [T.buyMilk.en])

        search.query = "plants"
        #expect(await eventually { search.resultsQuery == "plants" })
        #expect(search.results.first?.isCompleted == true)

        search.query = "zzz-nothing"
        #expect(await eventually { search.phase == .noResults })

        search.query = "   "
        #expect(search.phase == .idle)
    }
}
