import Foundation
import OpenTodoFeatures
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoRepository
import Testing

/// The team sample (``Fixtures/teamSample(_:now:calendar:)``) in a fixture repository.
private func makeTeamRepository(team: Team? = nil) -> FixtureRepository {
    let sample = Fixtures.teamSample(.english)
    return FixtureRepository(
        projects: sample.data.projects, tasks: sample.data.tasks, sections: sample.data.sections,
        labels: sample.data.labels, calendar: Fixtures.referenceCalendar, now: { Fixtures.referenceDate },
        team: team ?? sample.team)
}

@MainActor
private func makeTeamLists(_ repository: FixtureRepository) -> (TaskLists, Task<Void, Never>) {
    let lists = TaskLists(
        repository: repository, toastDuration: .seconds(60), now: { Fixtures.referenceDate },
        calendar: Fixtures.referenceCalendar)
    let run = Task { await lists.run() }
    return (lists, run)
}

private let renovation = ProjectID("fixture-en-renovation")
private let familyCalendar = ProjectID("fixture-en-family-calendar")
private let orderPaint = TaskID("fixture-en-order-paint")
private let measureHallway = TaskID("fixture-en-measure-hallway")
private let pickTiles = TaskID("fixture-en-pick-tiles")
private let getQuotes = TaskID("fixture-en-get-quotes")
private let returnLadder = TaskID("fixture-en-return-ladder")
private let schoolConcert = TaskID("fixture-en-school-concert")
private let bookCottage = TaskID("fixture-en-book-cottage")

@Suite("Teams in the lists and the task detail (issue #159)")
@MainActor
struct TeamFeaturesTests {
    @Test("Today, Upcoming and the Today count hide others' tasks until the switch is on")
    func othersTasks() async {
        let repository = makeTeamRepository()
        let (lists, run) = makeTeamLists(repository)
        defer { run.cancel() }

        #expect(await eventually { lists.team.offersOthersTasksSwitch && lists.today.hasLoaded })
        #expect(await eventually { lists.today.tasks.contains { $0.id == orderPaint } })
        #expect(!lists.today.tasks.contains { $0.id == measureHallway })
        #expect(await eventually { lists.upcoming.hasLoaded && lists.upcoming.tasks.contains { $0.id == pickTiles } })
        #expect(!lists.upcoming.tasks.contains { $0.id == getQuotes })
        #expect(!lists.upcoming.tasks.contains { $0.id == schoolConcert })
        let badge = lists.counts.badge(for: .today)
        #expect(badge == lists.today.tasks.count)

        await lists.team.setShowsOthersTasks(true).value
        #expect(await repository.currentShowsOthersTasks(), "written as the account's choice")
        #expect(lists.today.tasks.contains { $0.id == measureHallway })
        #expect(lists.upcoming.tasks.contains { $0.id == getQuotes })
        #expect(lists.upcoming.tasks.contains { $0.id == schoolConcert })
        // The count follows the switch, as the app icon badge (owner decision, issue #334).
        #expect(lists.today.badgeCount == lists.today.tasks.count)
        #expect(lists.counts.badge(for: .today) == lists.today.tasks.count)
        #expect(lists.counts.badge(for: .today) > badge, "Measure the hallway counts now")
        await lists.team.setShowsOthersTasks(false).value
        #expect(lists.counts.badge(for: .today) == badge)
    }

    @Test("The switch is the account's: another window follows it, and so does a change from another device")
    func switchIsTheAccounts() async throws {
        let repository = makeTeamRepository()
        let (first, run1) = makeTeamLists(repository)
        let (second, run2) = makeTeamLists(repository)
        defer {
            run1.cancel()
            run2.cancel()
        }
        #expect(await eventually { first.today.hasLoaded && second.today.hasLoaded })
        #expect(!first.team.showsOthersTasks, "off by default")
        await first.team.setShowsOthersTasks(true).value
        #expect(await eventually { second.team.showsOthersTasks })
        #expect(await eventually { second.today.tasks.contains { $0.id == measureHallway } })

        // The web app turned it off, and sync brought the change.
        try await repository.setShowsOthersTasks(false)
        #expect(await eventually { !first.team.showsOthersTasks && !second.team.showsOthersTasks })
        #expect(await eventually { !first.today.tasks.contains { $0.id == measureHallway } })
    }

    @Test("Without other members, or without the account's ID, nothing is hidden and no switch is offered")
    func noOthers() async {
        let (lists, run) = makeTeamLists(makeTeamRepository(team: Team(me: nil, memberships: [])))
        defer { run.cancel() }
        #expect(await eventually { lists.today.hasLoaded })
        #expect(await eventually { lists.today.tasks.contains { $0.id == measureHallway } })
        #expect(!lists.team.offersOthersTasksSwitch)
        #expect(!lists.team.offersAssignedToMe)
    }

    @Test("Assigned to me lists the user's open tasks by due date, then priority")
    func assignedToMe() async {
        let (lists, run) = makeTeamLists(makeTeamRepository())
        defer { run.cancel() }
        #expect(await eventually { lists.team.offersAssignedToMe })
        #expect(await eventually { lists.assigned.tasks.map(\.id) == [orderPaint, returnLadder] })
        #expect(lists.assigned.phase == .content)
        #expect(lists.assigned.projectName(for: lists.assigned.tasks[0]) == "Renovation")
    }

    @Test("A viewer's project is read-only and shared; an editor's is shared and editable")
    func projectRoles() async {
        let (lists, run) = makeTeamLists(makeTeamRepository())
        defer { run.cancel() }
        let viewed = lists.projectModel(familyCalendar)
        let edited = lists.projectModel(renovation)
        let own = lists.projectModel(Fixtures.SampleProject.home.id(.english))
        #expect(await eventually { lists.team.team.sharesProjects })
        #expect(viewed.isReadOnly && viewed.isShared)
        #expect(!edited.isReadOnly && edited.isShared)
        #expect(!own.isReadOnly && !own.isShared)
    }

    @Test("The Assignee row offers the members, assigns with undo, and is off for a viewer")
    func assignee() async throws {
        let repository = makeTeamRepository()
        let (lists, run) = makeTeamLists(repository)
        defer { run.cancel() }
        let detail = lists.detailModel(pickTiles)
        let detailRun = Task { await detail.run() }
        defer { detailRun.cancel() }
        #expect(await eventually { detail.phase == .loaded && detail.assignment != nil })
        let assignment = try #require(detail.assignment)
        #expect(assignment.assignee == .nobody)
        #expect(assignment.canAssignOthers && assignment.isEditable)
        #expect(assignment.members.map(\.name) == ["Robin", "Alex", "Sam"])
        #expect(detail.isInSharedProject && !detail.isReadOnly)

        await detail.assign(to: Fixtures.teamMemberAlex)
        #expect(await eventually { detail.task?.assigneeID == Fixtures.teamMemberAlex })
        #expect(lists.undo.toast?.action == .assigneeChanged)
        await detail.assign(to: nil)
        #expect(await eventually { detail.task?.assigneeID == nil })

        let viewed = lists.detailModel(bookCottage)
        let viewedRun = Task { await viewed.run() }
        defer { viewedRun.cancel() }
        #expect(await eventually { viewed.phase == .loaded && viewed.assignment != nil })
        #expect(viewed.isReadOnly)
        #expect(viewed.assignment?.isEditable == false)
    }

    @Test("The detail's chips: the assignee chip, Assignee on +, and a viewer's chips (issue #159, #318)")
    func chips() async throws {
        let calendar = Fixtures.referenceCalendar
        let (lists, run) = makeTeamLists(makeTeamRepository())
        defer { run.cancel() }
        let detail = lists.detailModel(pickTiles)
        let detailRun = Task { await detail.run() }
        defer { detailRun.cancel() }
        #expect(await eventually { detail.phase == .loaded && detail.assignment != nil })
        // Unassigned: no chip; + offers Assignee.
        var chips = try #require(detail.chips(calendar: calendar))
        #expect(!chips.chips.contains { $0.property == .assignee })
        #expect(chips.addable.contains(.assignee))
        #expect(!chips.isReadOnly)

        await detail.assign(to: Fixtures.teamMemberAlex)
        #expect(await eventually { detail.chips(calendar: calendar)?.chips.contains { $0.property == .assignee } == true })
        chips = try #require(detail.chips(calendar: calendar))
        let chip = try #require(chips.chips.first { $0.property == .assignee })
        guard case let .assignee(assignment) = chip else { throw CancellationError() }
        guard case let .member(member) = assignment.assignee else { throw CancellationError() }
        #expect(member.id == Fixtures.teamMemberAlex)
        #expect(!chips.addable.contains(.assignee))
        #expect(chips.canClear(chip) && chips.isEditable(chip))
        // Its × unassigns the task.
        await detail.clear(chip, calendar: calendar)
        #expect(await eventually { detail.task?.assigneeID == nil })

        // A viewer: the values show, nothing but a reminder can be added, changed or removed.
        let viewed = lists.detailModel(schoolConcert)
        let viewedRun = Task { await viewed.run() }
        defer { viewedRun.cancel() }
        #expect(await eventually { viewed.phase == .loaded && viewed.assignment != nil })
        let viewerChips = try #require(viewed.chips(calendar: calendar))
        #expect(viewerChips.isReadOnly)
        #expect(viewerChips.chips.contains { $0.property == .assignee }, "Sam is shown")
        #expect(viewerChips.chips.contains { $0.property == .when })
        #expect(viewerChips.addable.allSatisfy { $0 == .reminder })
        for chip in viewerChips.chips where chip.property != .reminder {
            #expect(!viewerChips.isEditable(chip) && !viewerChips.canClear(chip))
        }
    }

    @Test("A move into a shared project is a copy there with the same undo step; a viewer's is not offered")
    func moveAcrossScopes() async throws {
        let repository = makeTeamRepository()
        let (lists, run) = makeTeamLists(repository)
        defer { run.cancel() }
        let milk = Fixtures.SampleTask.buyMilk.id(.english)
        let detail = lists.detailModel(milk)
        let detailRun = Task { await detail.run() }
        defer { detailRun.cancel() }
        #expect(await eventually { detail.phase == .loaded && lists.team.team.sharesProjects })
        // Issue #334: into or out of a shared project is possible; a viewer's project is not.
        #expect(detail.moveRefusal(to: renovation) == nil)
        #expect(detail.moveRefusal(to: familyCalendar) == .readOnlyProject)
        #expect(detail.moveRefusal(to: Fixtures.SampleProject.home.id(.english)) == nil)
        #expect(!detail.projectOptions.contains { $0.id == familyCalendar })
        #expect(detail.projectOptions.contains { $0.id == renovation })
        #expect(!lists.moveTargets.contains { $0.id == familyCalendar })
        // In a personal project only the user can be assigned.
        #expect(detail.assignment?.canAssignOthers == false)
        #expect(detail.assignment?.members.map(\.id) == [Fixtures.teamUser])

        await detail.moveToProject(renovation)
        #expect(lists.undo.failure == nil)
        #expect(await repository.taskSnapshot(milk) == nil, "the original is tombstoned")
        let copied = await repository.projectSnapshot(renovation).filter { $0.title == "Buy milk" }
        #expect(copied.count == 1)
        #expect(copied.first?.id != milk)
        #expect(lists.undo.toast != nil)
        // The open detail follows the copy instead of showing the task as gone.
        let copyID = try #require(copied.first?.id)
        #expect(await eventually { detail.taskID == copyID && detail.task?.id == copyID })
        #expect(detail.task?.projectID == renovation)

        await lists.undo.undo()
        #expect(await repository.taskSnapshot(milk)?.projectID == nil)
        #expect(await repository.projectSnapshot(renovation).allSatisfy { $0.title != "Buy milk" })
        // Undone: back to the original.
        #expect(await eventually { detail.taskID == milk && detail.task?.id == milk })
        #expect(detail.task?.projectID == nil)
    }
}
