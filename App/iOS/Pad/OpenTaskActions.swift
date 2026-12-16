#if os(iOS)
import OpenTodoDesignSystem
import OpenTodoFeatures
import OpenTodoModel
import SwiftUI
import UIKit

/// The Task menu's actions on the open task, in the shell and in a task's own window. They
/// go through the detail's model, so they take turns with what is being typed there.
@Observable
@MainActor
final class OpenTaskActions {
    let continuity: TaskDetailContinuity
    /// The task to open when the open one leaves the list beside it.
    let handOver = OpenTaskHandOver()
    /// The sheets of When… and Move to Project….
    fileprivate var scheduling: Target?
    fileprivate var moving: Target?

    /// The detail a sheet acts on. It stays the same when another task opens meanwhile.
    fileprivate struct Target: Identifiable {
        let model: TaskDetailModel
        var id: ObjectIdentifier { ObjectIdentifier(model) }
    }

    init(continuity: TaskDetailContinuity) {
        self.continuity = continuity
    }

    var isCovered: Bool { scheduling != nil || moving != nil }

    /// The menu's commands; `nil` without an open task.
    /// - Parameters:
    ///   - openInWindow: `nil` where the task has its window already.
    ///   - close: Closes the detail of a deleted task.
    func commands(openInWindow: ((TaskID) -> Void)?, close: @escaping () -> Void) -> PadTaskCommands? {
        guard let model = continuity.model, let task = model.task else { return nil }
        let canEdit = !model.isReadOnly
        let canComplete = task.isCompleted ? model.team?.reopenDecision(for: task).isAllowed ?? true : true
        let isTyping = continuity.editedField != nil
        return PadTaskCommands(
            isCompleted: task.isCompleted,
            isSkipped: task.isSkippedOccurrence,
            priority: task.priority,
            toggleCompletion: canEdit && canComplete ? { self.toggleCompletion(model) } : nil,
            skip: canEdit && task.canActOnOccurrence ? { Task { await model.skipOccurrence() } } : nil,
            when: canEdit ? { self.scheduling = Target(model: model) } : nil,
            move: canEdit ? { self.moving = Target(model: model) } : nil,
            setPriority: canEdit ? { level in Task { await model.setPriority(level) } } : nil,
            editTitle: canEdit && task.canEditTitle ? { self.continuity.edit(.title) } : nil,
            openInWindow: openInWindow.map { open in { open(model.taskID) } },
            // ⌘⌫ deletes text while the keyboard is in a field, as on the Mac (issue #422).
            delete: canEdit && task.canDelete && !isTyping ? { self.delete(model, close: close) } : nil)
    }

    func toggleCompletion(_ model: TaskDetailModel) {
        let wasCompleted = model.task?.isCompleted
        handOver.expectRemoval(of: model.taskID)
        Task {
            await model.toggleCompletion()
            // Nothing was stored: the row stays, and so does the open task. A repeating task
            // stays open too and moves to its next date, which can also take its row.
            if model.task?.isCompleted == wasCompleted, model.task?.isRecurring != true { handOver.cancel() }
        }
    }

    func delete(_ model: TaskDetailModel, close: @escaping () -> Void) {
        let route = SelectionCommandRoute.delete(
            isEditingText: FirstResponder.isEditingText, isCovered: isCovered || WindowCover.isPresented)
        guard route == .selection else { return }
        let handsOver = handOver.expectRemoval(of: model.taskID)
        Task {
            if await model.delete() {
                // Beside a list its next row opens instead (``OpenTaskHandOver``).
                if !handsOver { close() }
            } else {
                handOver.cancel()
            }
        }
    }

    fileprivate func move(_ model: TaskDetailModel, to project: ProjectID?) {
        moving = nil
        handOver.expectRemoval(of: model.taskID)
        Task { await model.moveToProject(project) }
    }
}

extension View {
    /// The sheets of When… and Move to Project… in the Task menu.
    func openTaskSheets(_ actions: OpenTaskActions, lists: TaskLists) -> some View {
        modifier(OpenTaskSheets(actions: actions, lists: lists))
    }
}

private struct OpenTaskSheets: ViewModifier {
    @Bindable var actions: OpenTaskActions
    let lists: TaskLists

    @Environment(\.calendar) private var calendar
    @AppStorage(WhenPreferences.weekendDayKey) private var weekend = WhenWeekendDay.default

    func body(content: Content) -> some View {
        content
            .background {
                Color.clear.sheet(item: $actions.scheduling) { target in
                    let model = target.model
                    if let task = model.task {
                        WhenPickerView(mode: .tasks([task]), style: .sheet) { choice, time in
                            actions.scheduling = nil
                            Task { await model.applyWhen(choice, time: time, calendar: calendar, weekend: weekend) }
                        } onCancel: {
                            actions.scheduling = nil
                        }
                        .whenSheetPresentation()
                    }
                }
            }
            .background {
                Color.clear.sheet(item: $actions.moving) { target in
                    let model = target.model
                    if let task = model.task {
                        TaskRowMoveSheet(options: lists.rowProjectOptions(for: task)) { project in
                            actions.move(model, to: project)
                        } onCancel: {
                            actions.moving = nil
                        }
                    }
                }
            }
    }
}

/// Whether a sheet, a popover or a menu covers the window in use: also one the shell doesn't
/// know, such as the detail's Deadline sheet.
@MainActor
enum WindowCover {
    static var isPresented: Bool {
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive && $0.keyWindow != nil }?
            .keyWindow?.rootViewController?.presentedViewController != nil
    }
}
#endif
