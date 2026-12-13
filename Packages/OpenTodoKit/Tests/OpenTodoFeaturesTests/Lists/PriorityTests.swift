import Foundation
import Testing
import OpenTodoFeatures
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoRepository

/// Setting a priority from the Mac's Task menu (⌥⌘1–⌥⌘4, issue #116): one undo step for
/// one or several tasks, undone by the toast or by command ID (Edit › Undo).
@Suite("Priority commands")
@MainActor
struct PriorityTests {
    @Test("Setting a priority is one undoable step; undo restores the old priority")
    func singleTask() async {
        let repository = makeRepository()
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }
        var performed: [UndoToast] = []
        lists.undo.onPerform = { performed.append($0) }
        let milk = await repository.task(T.buyMilk.en)!
        #expect(milk.priority == TaskItem.defaultPriority)

        #expect(await lists.setPriority([milk], 1))
        #expect(await repository.task(milk.id)?.priority == 1)
        #expect(performed.map(\.action) == [.priorityChanged(priority: 1)])
        #expect(lists.undo.toast?.action == .priorityChanged(priority: 1))

        // ⌘Z: revert by ID, as the Mac's UndoManager does.
        let undone = await lists.undo.revert(performed[0].id, action: performed[0].action)
        #expect(undone != nil)
        #expect(await repository.task(milk.id)?.priority == TaskItem.defaultPriority)
        #expect(lists.undo.toast == nil)

        // ⇧⌘Z
        #expect(await lists.undo.revert(undone!, action: performed[0].action, isRedo: true) != nil)
        #expect(await repository.task(milk.id)?.priority == 1)
        #expect(performed.count == 1, "Undo and redo are not reported as new commands")
    }

    @Test("The toast's Undo restores the previous priority")
    func toastUndo() async {
        let repository = makeRepository()
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }
        let expense = await repository.task(T.expenseReport.en)!
        #expect(expense.priority == 1)

        #expect(await lists.setPriority([expense], TaskItem.defaultPriority))
        #expect(await repository.task(expense.id)?.priority == TaskItem.defaultPriority)
        #expect(lists.undo.toast?.action == .priorityChanged(priority: 4))

        await lists.undo.undo()
        #expect(await repository.task(expense.id)?.priority == 1)
        #expect(lists.undo.toast == nil)
        #expect(lists.undo.failure == nil)
    }

    @Test("Several tasks are one undo step: one toast, and undo and redo act on all")
    func severalTasks() async {
        let repository = makeRepository()
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }
        var performed: [UndoToast] = []
        lists.undo.onPerform = { performed.append($0) }
        let milk = await repository.task(T.buyMilk.en)!  // 4
        let expense = await repository.task(T.expenseReport.en)!  // 1
        let passport = await repository.task(T.renewPassport.en)!  // 2
        let tasks = [milk, expense, passport]

        #expect(await lists.setPriority(tasks, 3))
        for task in tasks {
            #expect(await repository.task(task.id)?.priority == 3)
        }
        #expect(performed.count == 1, "One step for the whole selection")
        #expect(performed.first?.action == .priorityChanged(priority: 3))
        #expect(lists.undo.toast?.id == performed.first?.id)

        let undone = await lists.undo.revert(performed[0].id, action: performed[0].action)
        #expect(undone != nil)
        #expect(await repository.task(milk.id)?.priority == 4)
        #expect(await repository.task(expense.id)?.priority == 1)
        #expect(await repository.task(passport.id)?.priority == 2)
        #expect(lists.undo.toast == nil)

        let redone = await lists.undo.revert(undone!, action: performed[0].action, isRedo: true)
        #expect(redone != nil)
        for task in tasks {
            #expect(await repository.task(task.id)?.priority == 3)
        }

        #expect(await lists.undo.revert(redone!, action: performed[0].action) != nil)
        #expect(await repository.task(milk.id)?.priority == 4)
        #expect(await repository.task(expense.id)?.priority == 1)
        #expect(await repository.task(passport.id)?.priority == 2)

        #expect(await lists.undo.revert(performed[0].id, action: performed[0].action) == nil, "Already undone")
        #expect(lists.undo.failure == nil)
    }

    @Test("The toast's Undo undoes the whole selection")
    func severalTasksToastUndo() async {
        let repository = makeRepository()
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }
        let milk = await repository.task(T.buyMilk.en)!
        let expense = await repository.task(T.expenseReport.en)!

        #expect(await lists.setPriority([milk, expense], 2))
        await lists.undo.undo()
        #expect(await repository.task(milk.id)?.priority == 4)
        #expect(await repository.task(expense.id)?.priority == 1)
        #expect(lists.undo.toast == nil)
    }

    @Test("Tasks that already have the priority are left alone; nothing to change is no step")
    func unchangedTasks() async {
        let repository = makeRepository()
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }
        var performed: [UndoToast] = []
        lists.undo.onPerform = { performed.append($0) }
        let milk = await repository.task(T.buyMilk.en)!  // 4
        let expense = await repository.task(T.expenseReport.en)!  // 1

        #expect(await lists.setPriority([expense], 1))
        #expect(await lists.setPriority([], 1))
        #expect(performed.isEmpty)
        #expect(lists.undo.toast == nil)

        // Only Buy milk changes, once, although it is listed twice. Offline, so the
        // commands stay in the outbox where they can be counted.
        await repository.setOffline(true)
        #expect(await lists.setPriority([milk, expense, milk], 1))
        #expect(performed.count == 1)
        #expect(await repository.pendingCommands().map(\.taskID) == [milk.id])
        await lists.undo.revert(performed[0].id, action: performed[0].action)
        #expect(await repository.task(milk.id)?.priority == 4)
        #expect(await repository.task(expense.id)?.priority == 1)
    }

    @Test("A priority outside 1...4 is refused")
    func outOfRange() async {
        let repository = makeRepository()
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }
        let milk = await repository.task(T.buyMilk.en)!
        #expect(await lists.setPriority([milk], 0) == false)
        #expect(await lists.setPriority([milk], 5) == false)
        #expect(await repository.task(milk.id)?.priority == 4)
        #expect(lists.undo.toast == nil)
    }

    @Test("A task that fails to store is kept for Retry; the others are one step")
    func partialPerform() async {
        let repository = makeRepository()
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }
        var performed: [UndoToast] = []
        lists.undo.onPerform = { performed.append($0) }
        let milk = await repository.task(T.buyMilk.en)!
        let expense = await repository.task(T.expenseReport.en)!
        let passport = await repository.task(T.renewPassport.en)!

        await repository.setFailure(.throwingOnce(.offline))
        #expect(await lists.setPriority([milk, expense, passport], 3) == false)
        #expect(await repository.task(milk.id)?.priority == 4, "The first write failed")
        #expect(await repository.task(expense.id)?.priority == 3)
        #expect(await repository.task(passport.id)?.priority == 3)
        #expect(lists.undo.failure?.canRetry == true)
        #expect(lists.undo.failure?.isUndo == false)
        #expect(performed.count == 1)

        // Undoing the stored step leaves the failed task alone.
        await lists.undo.revert(performed[0].id, action: performed[0].action)
        #expect(await repository.task(expense.id)?.priority == 1)
        #expect(await repository.task(passport.id)?.priority == 2)

        await lists.undo.retry()
        #expect(lists.undo.failure == nil)
        #expect(await repository.task(milk.id)?.priority == 3)
        #expect(performed.count == 2, "Retry is a step of its own")
    }

    @Test("A failed undo of several tasks undoes the rest on Retry")
    func partialUndo() async {
        let repository = makeRepository()
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }
        var performed: [UndoToast] = []
        lists.undo.onPerform = { performed.append($0) }
        let milk = await repository.task(T.buyMilk.en)!
        let expense = await repository.task(T.expenseReport.en)!
        #expect(await lists.setPriority([milk, expense], 2))

        // Undo goes last first: Expense report fails, Buy milk is undone.
        await repository.setFailure(.throwingOnce(.timeout()))
        #expect(await lists.undo.revert(performed[0].id, action: performed[0].action) == nil, "No redo")
        #expect(lists.undo.failure?.isUndo == true)
        #expect(lists.undo.failure?.canRetry == true)
        #expect(await repository.task(expense.id)?.priority == 2)
        #expect(await repository.task(milk.id)?.priority == 4)

        await lists.undo.retry()
        #expect(lists.undo.failure == nil)
        #expect(await repository.task(expense.id)?.priority == 1)
        #expect(await repository.task(milk.id)?.priority == 4)
    }
}
