#if os(iOS)
import OpenTodoDesignSystem
import OpenTodoFeatures
import OpenTodoModel
import OpenTodoRepository
import SwiftUI

/// The IDs of the app's windows.
enum AppWindow {
    /// The shell (the same ID as on the Mac).
    static let main = "main"
    /// One task (``TaskWindow``).
    static let task = "task"
}

/// One task in a window of its own, on iPad. The system restores it after a relaunch, so it
/// opens its task only for the account that the window was opened for (issue #54).
struct TaskWindow: View {
    let ref: TaskRef?

    @Environment(\.repository) private var repository
    @Environment(\.routeOwner) private var owner
    @Environment(\.repositoryUndoScope) private var undoScope
    @Environment(\.taskEditDrafts) private var editDrafts

    var body: some View {
        if let ref, ref.owner == owner {
            TaskWindowContent(
                taskID: ref.value, repository: repository, owner: owner, undoScope: undoScope, editDrafts: editDrafts)
        } else {
            ContentUnavailableView {
                Label {
                    Text("Task not available")
                } icon: {
                    Image(systemName: "questionmark.circle")
                }
            }
            .modifier(PassesRequestsOn(owner: owner))
        }
    }
}

private struct TaskWindowContent: View {
    let taskID: TaskID
    let owner: RouteOwner
    @State private var lists: TaskLists
    @State private var nativeUndo: NativeUndoRegistrar
    @State private var continuity: TaskDetailContinuity
    @State private var actions: OpenTaskActions
    @State private var presentations = PresentationTracker()

    @Environment(\.undoManager) private var undoManager
    @Environment(\.dismissWindow) private var dismissWindow

    init(
        taskID: TaskID, repository: any Repository, owner: RouteOwner, undoScope: RepositoryUndoScope?,
        editDrafts: TaskEditDraftStore?
    ) {
        self.taskID = taskID
        self.owner = owner
        _lists = State(
            initialValue: TaskLists(
                repository: repository, owner: owner, editDrafts: editDrafts,
                toastDuration: TransientUIDuration.undoForLaunch))
        _nativeUndo = State(initialValue: NativeUndoRegistrar(scope: undoScope ?? RepositoryUndoScope()))
        let continuity = TaskDetailContinuity()
        _continuity = State(initialValue: continuity)
        _actions = State(initialValue: OpenTaskActions(continuity: continuity))
    }

    var body: some View {
        NavigationStack {
            TaskDetailScreen(lists: lists, taskID: taskID, initialTask: nil, continuity: continuity)
                .modifier(DetailUndo(undo: lists.undo))
        }
        .writeFailureBanners(lists.undo)
        .task { await lists.run() }
        .environment(\.accountFirstWeekday, lists.upcoming.firstWeekday)
        .environment(\.accountDayStartMinutes, lists.upcoming.dayStartMinutes)
        .environment(\.teamModel, lists.team)
        .ownAvatar(from: lists.team)
        .environment(\.phoneUndo, nativeUndo)
        .environment(\.closeTaskDetail, close)
        .background {
            if undoManager == nil {
                PhoneUndoWindow(registrar: nativeUndo)
                    .accessibilityHidden(true)
            }
        }
        .onChange(of: undoManager, initial: true) { _, manager in
            if let manager { nativeUndo.undoManager = manager }
        }
        .onAppear { lists.undo.registerSteps(with: nativeUndo) }
        .taskFeedback(lists)
        .openTaskSheets(actions, lists: lists)
        .taskDetailSheets(continuity, lists: lists)
        .focusedSceneValue(
            \.padWindow,
            PadWindowCommands(
                task: actions.isCovered || presentations.isCovered
                    ? nil : actions.commands(openInWindow: nil, close: close)))
        .modifier(PassesRequestsOn(owner: owner))
        .environment(\.presentationTracker, presentations)
    }

    private func close() {
        dismissWindow(id: AppWindow.task, value: TaskRef(taskID, owner: owner))
    }
}

/// What something outside the app asks a task window to show goes to another window: a task
/// to its own, a list and Quick Add to the shell.
private struct PassesRequestsOn: ViewModifier {
    let owner: RouteOwner
    @State private var quickAdd = QuickAddIntentBridge.shared
    @Environment(\.takesRequests) private var takesRequests
    @Environment(\.openWindow) private var openWindow
    @Environment(\.passRequestsOn) private var passRequestsOn

    func body(content: Content) -> some View {
        content
            .opensReminderTasks(open)
            .takesOpenRequests { request in
                if case let .task(id) = request {
                    open(id)
                } else {
                    AppIntentBridge.shared.request(request, owner: owner)
                    passOn()
                }
            }
            .onChange(of: quickAdd.openRequestCount, initial: true) { passQuickAddOn() }
            .onChange(of: takesRequests) { passQuickAddOn() }
    }

    /// Another window on screen takes the request; otherwise a new one does.
    private func passOn() {
        if !passRequestsOn() { openWindow(id: AppWindow.main) }
    }

    private func passQuickAddOn() {
        guard takesRequests, quickAdd.consumeOpenRequest() else { return }
        quickAdd.requestQuickAdd()
        passOn()
    }

    private func open(_ task: TaskID) {
        openWindow(id: AppWindow.task, value: TaskRef(task, owner: owner))
    }
}

/// "Open in New Window" in a task row's context menu. Only where the system has windows.
struct OpenTaskInWindowButton: View {
    let task: TaskID
    @Environment(\.supportsMultipleWindows) private var supportsMultipleWindows
    @Environment(\.openWindow) private var openWindow
    @Environment(\.routeOwner) private var owner

    var body: some View {
        if supportsMultipleWindows {
            Button {
                openWindow(id: AppWindow.task, value: TaskRef(task, owner: owner))
            } label: {
                Label {
                    Text("Open in New Window", tableName: "Pad")
                } icon: {
                    Image(systemName: "macwindow.badge.plus")
                }
            }
            .accessibilityIdentifier("row-action-open-window")
        }
    }
}
#endif
