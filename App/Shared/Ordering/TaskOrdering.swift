import OpenTodoDesignSystem
import OpenTodoFeatures
import OpenTodoModel
import SwiftUI

/// A place VoiceOver's **Move to…** offers for a row (issue #336): another heading of the
/// project, or another day of Upcoming. The sidebar's projects and the Inbox are the row's
/// Move to Project action.
struct TaskMoveTarget: Identifiable {
    let id: String
    let title: Text
    let move: @MainActor (TaskItem) async -> Void
}

/// **Move Up** and **Move Down** of a row in its context menu (issue #390): the same moves
/// as a drag and as VoiceOver's actions, for everyone who does not drag. The row's
/// ordering modifier puts them into the environment; the iPhone's row menu
/// (``TaskRowActions``) and the Mac's (``MacTaskList``) show them.
struct TaskReorderActions: Sendable {
    var canMoveUp: Bool
    var canMoveDown: Bool
    var move: @MainActor @Sendable (ManualOrder.Step) -> Void

    /// The moves of `task` among `list`, its heading's rows in manual order; `nil` when
    /// it cannot move at all.
    @MainActor
    static func list(_ task: TaskItem, in list: [TaskItem], lists: TaskLists) -> TaskReorderActions? {
        guard lists.canMove(task), list.contains(where: { $0.id == task.id }) else { return nil }
        let (up, down) = (list.first?.id != task.id, list.last?.id != task.id)
        guard up || down else { return nil }
        return TaskReorderActions(canMoveUp: up, canMoveDown: down) { step in
            Task { await lists.reorder(task, in: list, step) }
        }
    }

    /// The moves of `task` in Today's day order; `nil` when it cannot move (Overdue, or
    /// alone in its group).
    @MainActor
    static func day(_ task: TaskItem, lists: TaskLists) -> TaskReorderActions? {
        let (up, down) = (lists.canReorderInDay(task, .up), lists.canReorderInDay(task, .down))
        guard up || down else { return nil }
        return TaskReorderActions(canMoveUp: up, canMoveDown: down) { step in
            Task { await lists.reorderInDay(task, step) }
        }
    }
}

extension EnvironmentValues {
    /// Move Up and Move Down of the row, for its context menu; `nil` where the row has
    /// none.
    @Entry var taskReorderActions: TaskReorderActions? = nil
}

/// The Move Up and Move Down items of a row's context menu, those that apply.
struct TaskReorderMenuItems: View {
    let actions: TaskReorderActions

    var body: some View {
        if actions.canMoveUp {
            Button {
                actions.move(.up)
            } label: {
                Label {
                    Text("Move Up", tableName: "Ordering")
                } icon: {
                    Image(systemName: "arrow.up")
                }
            }
            .accessibilityIdentifier("row-action-move-up")
        }
        if actions.canMoveDown {
            Button {
                actions.move(.down)
            } label: {
                Label {
                    Text("Move Down", tableName: "Ordering")
                } icon: {
                    Image(systemName: "arrow.down")
                }
            }
            .accessibilityIdentifier("row-action-move-down")
        }
    }
}

extension View {
    /// Makes the row of `task` draggable and gives VoiceOver and the row's context menu
    /// the same moves (issues #336, #390): **Move Up** and **Move Down** in `list`, the
    /// heading's rows in manual order (`nil` where the list keeps its own sort: Upcoming,
    /// or a project sorted by date or priority), and VoiceOver's **Move to…** with
    /// `targets`. A task that cannot move (completed, or a viewer's task of a shared
    /// project) gets none of them.
    func taskOrdering(
        _ task: TaskItem, lists: TaskLists, list: [TaskItem]?, targets: [TaskMoveTarget] = []
    ) -> some View {
        modifier(TaskOrdering(task: task, lists: lists, list: list, targets: targets))
    }

    /// Makes a row of Today's day order draggable and gives VoiceOver and the row's
    /// context menu **Move Up** and **Move Down** (issue #390). The order is the user's
    /// own, so a task of a project they may only view moves too. A row of Overdue gets
    /// none of it: don't apply this there.
    func dayOrdering(_ task: TaskItem, lists: TaskLists) -> some View {
        modifier(DayOrdering(task: task, lists: lists))
    }
}

#if os(macOS)
extension View {
    /// A row of the Mac's task list: ``dayOrdering(_:lists:)`` in Today's day order, else
    /// ``taskOrdering(_:lists:list:targets:)``.
    @ViewBuilder
    func macOrdering(
        _ task: TaskItem, lists: TaskLists, isDayOrder: Bool, list: [TaskItem]?, targets: [TaskMoveTarget]
    ) -> some View {
        if isDayOrder {
            dayOrdering(task, lists: lists)
        } else {
            taskOrdering(task, lists: lists, list: list, targets: targets)
        }
    }
}
#endif

extension DynamicViewContent {
    /// The iPhone list's own way to reorder (issue #390): press a row, then drag it up or
    /// down among `rows`, the rows of this `ForEach`. `move` gets the dragged task and
    /// where it goes in `rows` as shown (which still hold it), as a drop does.
    ///
    /// A row's `draggable` alone starts no drag in an iPhone list (the tester's report in
    /// issue #390: sorting by hand did nothing); a list with a move action does. Drops
    /// from another list still arrive through ``taskInsertDestination(lists:_:)``. The
    /// Mac's list drags without it, so this adds nothing there.
    func taskMove(
        _ rows: [TaskItem], isEnabled: Bool = true, _ move: @escaping @MainActor (TaskItem, Int) async -> Void
    ) -> some DynamicViewContent {
        #if os(iOS)
        let action: ((IndexSet, Int) -> Void)? =
            isEnabled
            ? { source, destination in
                guard let from = source.first, rows.indices.contains(from) else { return }
                let task = rows[from]
                Task { @MainActor in await move(task, destination) }
            } : nil
        return onMove(perform: action)
        #else
        return self
        #endif
    }
}

private struct DayOrdering: ViewModifier {
    let task: TaskItem
    let lists: TaskLists

    #if os(iOS)
    @Environment(\.phoneTaskSelection) private var selection
    #endif

    private var allowsOrdering: Bool {
        #if os(iOS)
        if selection?.isActive == true { return false }
        #endif
        return !task.isCompleted && !task.isDeleted
    }

    @ViewBuilder
    func body(content: Content) -> some View {
        if allowsOrdering {
            let actions = TaskReorderActions.day(task, lists: lists)
            content
                .draggable(TaskDragItem(task))
                .accessibilityActions {
                    if let actions {
                        TaskReorderMenuItems(actions: actions)
                    }
                }
                .environment(\.taskReorderActions, actions)
        } else {
            content
                .moveDisabled(true)
        }
    }
}

private struct TaskOrdering: ViewModifier {
    let task: TaskItem
    let lists: TaskLists
    let list: [TaskItem]?
    let targets: [TaskMoveTarget]

    @State private var choosesTarget = false
    #if os(iOS)
    @Environment(\.phoneTaskSelection) private var selection
    #endif

    private var allowsOrdering: Bool {
        #if os(iOS)
        if selection?.isActive == true { return false }
        #endif
        return lists.canMove(task)
    }

    /// Move Up and Move Down for the row's context menu, in manual order only.
    private var reorderActions: TaskReorderActions? {
        list.flatMap { TaskReorderActions.list(task, in: $0, lists: lists) }
    }

    @ViewBuilder
    func body(content: Content) -> some View {
        if allowsOrdering {
            content
                .draggable(TaskDragItem(task))
                // The list's own reorder (``taskMove(_:isEnabled:_:)``) only in manual order.
                .moveDisabled(list == nil)
                .environment(\.taskReorderActions, reorderActions)
                .accessibilityActions {
                    if let list, lists.canReorder(task, in: list, .up) {
                        Button {
                            Task { await lists.reorder(task, in: list, .up) }
                        } label: {
                            Text("Move Up", tableName: "Ordering")
                        }
                    }
                    if let list, lists.canReorder(task, in: list, .down) {
                        Button {
                            Task { await lists.reorder(task, in: list, .down) }
                        } label: {
                            Text("Move Down", tableName: "Ordering")
                        }
                    }
                    if !targets.isEmpty {
                        Button {
                            choosesTarget = true
                        } label: {
                            Text("Move to…", tableName: "Ordering")
                        }
                    }
                }
                .confirmationDialog(
                    Text("Move “\(TaskTitlePresentation.text(task.title))” to", tableName: "Ordering"),
                    isPresented: $choosesTarget,
                    titleVisibility: .visible
                ) {
                    ForEach(targets) { target in
                        Button {
                            Task { await target.move(task) }
                        } label: {
                            target.title
                        }
                    }
                    Button(role: .cancel) {
                    } label: {
                        Text("Cancel", tableName: "Ordering")
                    }
                }
        } else {
            content
                .moveDisabled(true)
        }
    }
}
