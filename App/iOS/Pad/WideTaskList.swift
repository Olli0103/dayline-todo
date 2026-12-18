#if os(iOS)
import OpenTodoDesignSystem
import OpenTodoFeatures
import OpenTodoModel
import SwiftUI
import UIKit

/// What a task list does in the regular-width layout, where the open task stands beside it:
/// the open task is the list's selection, so the arrow keys move through the tasks, and its
/// rows open a task in the inspector instead of pushing it.
///
/// The shell keeps one for the window's life (``ShellCommands``). Every row reads it, and
/// redraws only when the open task changes; with a new value of closures on every update of
/// the shell, every row redrew each time (audit VU-2).
@MainActor
protocol WideTaskListActions: TaskDetailCloser, Observable {
    /// The task in the inspector.
    var openTask: TaskID? { get }
    /// Changes when the detail gives the keyboard back to the list
    /// (``TaskDetailContinuity/returnKeyboardToList()``).
    var keyboardReturns: Int { get }
    func open(_ task: TaskID)
    /// Space, Return and Delete on the selected row.
    func completeOpenTask()
    func editOpenTaskTitle()
    func deleteOpenTask()
    /// Esc on the selected row: Close Task (``PadWindowCommand/closeTask``), which does
    /// nothing while something covers the window.
    func closeOpenTaskFromList()
    /// Reports the rows of the list on screen, for the task that opens after one was
    /// completed or deleted (``OpenTaskHandOver``).
    func listAppeared(with rows: [TaskID])
    func rowsChanged(to rows: [TaskID])
}

extension EnvironmentValues {
    /// The regular-width layout's task list; `nil` in the tab bar's layout, whose rows push.
    @Entry var wideTaskList: (any WideTaskListActions)?
}

/// A `List` of tasks. At regular width its selection is the open task and it takes the
/// keyboard; in the tab bar's layout it is a plain list.
struct SelectableTaskList<Content: View>: View {
    /// The task rows in display order.
    let tasks: [TaskID]
    var isSelectable = true
    @ViewBuilder let content: () -> Content

    @Environment(\.wideTaskList) private var wide
    /// While several tasks are being selected, rows and keys open none.
    @Environment(\.phoneTaskSelection) private var batch
    @FocusState private var hasKeyboard: Bool
    @State private var isOnScreen = false

    var body: some View {
        if let wide, isSelectable {
            List(selection: selection(wide), content: content)
                .focused($hasKeyboard)
                .onKeyPress(keys: [.space, .return, .delete, .escape, ".", .upArrow, .downArrow], phases: .down) {
                    press in
                    handle(press, wide)
                }
                .onAppear {
                    isOnScreen = true
                    wide.listAppeared(with: tasks)
                }
                .onDisappear { isOnScreen = false }
                .onChange(of: tasks) { _, tasks in
                    if isOnScreen { wide.rowsChanged(to: tasks) }
                }
                // After a tap on a row the arrow keys go on from it, unless the user is typing.
                .onChange(of: wide.openTask) { _, task in
                    if isOnScreen, task != nil, !FirstResponder.isEditingText { hasKeyboard = true }
                }
                // And after the title, unless another field has taken the keyboard meanwhile.
                .onChange(of: wide.keyboardReturns) {
                    if isOnScreen, wide.openTask != nil, !FirstResponder.isEditingText { hasKeyboard = true }
                }
        } else {
            List(content: content)
        }
    }

    private func selection(_ wide: any WideTaskListActions) -> Binding<TaskID?> {
        Binding {
            wide.openTask
        } set: { task in
            // The list clears its selection when the row leaves it; the open task stays until
            // the user, or the hand-over to the next row, changes it.
            if let task, task != wide.openTask, batch?.isActive != true { wide.open(task) }
        }
    }

    private func handle(_ press: KeyPress, _ wide: any WideTaskListActions) -> KeyPress.Result {
        // ⌘. is Esc on a keyboard without an Esc key; the other keys are pressed alone.
        let isEscape =
            (press.key == .escape && press.modifiers.isEmpty) || (press.key == "." && press.modifiers == .command)
        // A field inside the list (a section's inline Add Task) keeps its keys.
        guard batch?.isActive != true, press.modifiers.isEmpty || isEscape, let task = wide.openTask,
            tasks.contains(task), !FirstResponder.isEditingText
        else { return .ignored }
        if isEscape {
            wide.closeOpenTaskFromList()
            return .handled
        }
        switch press.key {
        case .upArrow, .downArrow:
            // The first arrow can arrive while focus is returning from the title.
            // Once the list has focus, let its native keyboard navigation take over.
            guard !hasKeyboard, let index = tasks.firstIndex(of: task) else { return .ignored }
            let next = index + (press.key == .downArrow ? 1 : -1)
            guard tasks.indices.contains(next) else { return .ignored }
            wide.open(tasks[next])
        case .space: wide.completeOpenTask()
        case .return: wide.editOpenTaskTitle()
        case .delete: wide.deleteOpenTask()
        default: return .ignored
        }
        return .handled
    }
}

/// Opens a task from a list row: beside the list at regular width, pushed over it otherwise.
struct TaskRowLink<Label: View>: View {
    let task: TaskID
    @ViewBuilder let label: () -> Label

    @Environment(\.wideTaskList) private var wide

    var body: some View {
        if let wide {
            Button {
                wide.open(task)
            } label: {
                label()
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(wide.openTask == task ? .isSelected : [])
        } else {
            NavigationLink(value: ListRoute.task(task), label: label)
                .navigationLinkIndicatorVisibility(.hidden)
        }
    }
}

extension View {
    /// Highlights a row or a control under the pointer of a trackpad or mouse. Touch never
    /// shows it.
    func pointerHighlight(cornerRadius: CGFloat = 10) -> some View {
        contentShape(.hoverEffect, .rect(cornerRadius: cornerRadius))
            .hoverEffect(.highlight)
    }
}

/// Asks UIKit what SwiftUI doesn't say: whether any text field has the insertion point,
/// also one this view doesn't know, such as a new comment.
@MainActor
enum FirstResponder {
    static var isEditingText: Bool {
        found = nil
        UIApplication.shared.sendAction(#selector(UIResponder.reportFirstResponder), to: nil, from: nil, for: nil)
        defer { found = nil }
        return found is any UITextInput
    }

    fileprivate static weak var found: UIResponder?
}

extension UIResponder {
    @objc fileprivate func reportFirstResponder() { FirstResponder.found = self }
}
#endif
