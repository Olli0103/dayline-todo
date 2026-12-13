import Foundation
import Testing
import OpenTodoFeatures
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoRepository

/// The iPhone row actions (WP-35, issue #64): their order, the Schedule submenu, the
/// project and priority options, and that each action is one undoable command. English
/// sample data at the reference date (Wednesday 11 March 2026).
@Suite("Task row actions")
@MainActor
struct TaskRowActionsTests {
    let repository = makeRepository()
    let calendar = Fixtures.referenceCalendar
    let today = CalendarDay(year: 2026, month: 3, day: 11)

    // MARK: Order

    @Test("A full swipe right completes; swiping left offers Schedule, then Move")
    func swipeOrder() {
        #expect(TaskRowAction.leadingSwipe == [.complete])
        #expect(TaskRowAction.trailingSwipe == [.schedule, .move])
    }

    @Test("The context menu lists the swipe actions first, in the same order, then Skip, Priority and Delete last")
    func contextMenuOrder() {
        let swipes = TaskRowAction.leadingSwipe + TaskRowAction.trailingSwipe
        #expect(Array(TaskRowAction.contextMenu.prefix(swipes.count)) == swipes)
        #expect(TaskRowAction.contextMenu == [.complete, .schedule, .move, .skip, .priority, .delete])
        #expect(Set(TaskRowAction.contextMenu) == Set(TaskRowAction.allCases))
    }

    @Test("VoiceOver gets the menu-only actions added; the swipe actions it offers already")
    func accessibilityOrder() {
        #expect(TaskRowAction.accessibilityActions == [.skip, .priority, .delete])
        let offered = TaskRowAction.leadingSwipe + TaskRowAction.trailingSwipe + TaskRowAction.accessibilityActions
        #expect(Set(offered) == Set(TaskRowAction.contextMenu))
    }

    @Test("Schedule is the When quick choices, Pick Date… and No Date (owner decision Q5)")
    func scheduleMenu() {
        #expect(
            TaskRowScheduleItem.menu == [
                .choice(.today), .choice(.thisEvening), .choice(.tomorrow), .choice(.nextWeek), .choice(.someday),
                .pickDate, .choice(.noDate),
            ])
        #expect(Set(TaskRowScheduleItem.menu.map(\.id)).count == TaskRowScheduleItem.menu.count)
        for case let .choice(choice) in TaskRowScheduleItem.menu {
            #expect(choice.titleKey != nil, "\(choice) has a name in the When catalog")
        }
    }

    // MARK: Options

    @Test("Priority options: 1 to 3, then none; the current one is marked")
    func priorityOptions() {
        let options = TaskRowPriorityOption.options(current: 2)
        #expect(options.map(\.level) == [1, 2, 3, 4])
        #expect(options.filter(\.isCurrent).map(\.level) == [2])
        #expect(options.last?.isNone == true)
        #expect(TaskRowPriorityOption.options(current: 0).filter(\.isCurrent).map(\.level) == [4])
        #expect(TaskRowPriorityOption.options(current: 9).filter(\.isCurrent).map(\.level) == [4])
    }

    @Test("Project options: No Project first, then the Projects list; the current one is marked")
    func projectOptions() async throws {
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }
        #expect(await eventually { lists.projects.hasLoaded && !lists.projects.rows.isEmpty })
        let standUp = try #require(await repository.task(T.standUpNotes.en))
        let options = lists.rowProjectOptions(for: standUp)
        #expect(options.first?.projectID == nil)
        #expect(options.first?.isCurrent == false)
        #expect(options.dropFirst().map(\.projectID) == lists.projects.rows.map(\.id))
        #expect(options.filter(\.isCurrent).map(\.projectID) == [P.work.en])
        #expect(Set(options.map(\.id)).count == options.count)

        let milk = try #require(await repository.task(T.buyMilk.en))
        #expect(lists.rowProjectOptions(for: milk).filter(\.isCurrent).map(\.id) == ["no-project"])
    }

    // MARK: Actions

    @Test("Completing from the row plays the list haptic; Undo reopens")
    func complete() async throws {
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }
        #expect(await eventually { lists.inbox.tasks.contains { $0.id == T.buyMilk.en } })
        let milk = try #require(lists.inbox.tasks.first { $0.id == T.buyMilk.en })
        let feedback = lists.undo.completionFeedbackCount

        #expect(await lists.toggleCompletionFromRow(milk))
        #expect(lists.undo.completionFeedbackCount == feedback + 1)
        #expect(lists.undo.toast?.action == .completed(title: milk.title))
        #expect(await eventually { !lists.inbox.tasks.contains { $0.id == T.buyMilk.en } })

        await lists.undo.undo()
        #expect(await eventually { lists.inbox.tasks.contains { $0.id == T.buyMilk.en } })
        #expect(await repository.task(T.buyMilk.en)?.isCompleted == false)
    }

    @Test("Schedule › This Evening and Someday save at once and are undoable")
    func schedule() async throws {
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }
        let milk = try #require(await repository.task(T.buyMilk.en))

        await lists.applyWhen(.thisEvening, to: [milk], calendar: calendar)
        let evening = try #require(await repository.task(T.buyMilk.en))
        #expect(evening.due == .allDay(today))
        #expect(evening.evening)
        #expect(lists.undo.toast?.action == .scheduled(.thisEvening))

        await lists.applyWhen(.someday, to: [evening], calendar: calendar)
        #expect(await repository.task(T.buyMilk.en)?.isSomeday == true)

        await lists.undo.undo()
        #expect(await repository.task(T.buyMilk.en)?.due == .allDay(today))
    }

    @Test("Move to a project is undoable and names the project")
    func move() async throws {
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }
        #expect(await eventually { lists.projects.hasLoaded })
        let milk = try #require(await repository.task(T.buyMilk.en))
        let work = try #require(lists.rowProjectOptions(for: milk).first { $0.projectID == P.work.en })

        await lists.move(milk, toProject: work.projectID)
        #expect(await repository.task(T.buyMilk.en)?.projectID == P.work.en)
        #expect(lists.undo.toast?.action == .moved(projectName: "Work"))

        await lists.undo.undo()
        #expect(await repository.task(T.buyMilk.en)?.projectID == nil)
    }

    @Test("Priority 1 from the menu, then Undo restores no priority")
    func priority() async throws {
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }
        let milk = try #require(await repository.task(T.buyMilk.en))
        #expect(milk.priority == TaskItem.defaultPriority)
        let first = try #require(TaskRowPriorityOption.options(current: milk.priority).first)

        await lists.setPriority([milk], first.level)
        #expect(await repository.task(T.buyMilk.en)?.priority == 1)
        #expect(lists.undo.toast?.action == .priorityChanged(priority: 1))

        await lists.undo.undo()
        #expect(await repository.task(T.buyMilk.en)?.priority == TaskItem.defaultPriority)
    }
}
