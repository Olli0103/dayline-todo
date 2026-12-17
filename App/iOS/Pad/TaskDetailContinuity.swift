#if os(iOS)
import OpenTodoFeatures
import OpenTodoModel
import SwiftUI

/// A sheet of the task detail (``TaskDetailScreen``).
enum TaskDetailSheet: Hashable, Identifiable {
    /// The When picker (WP-37b).
    case when
    case deadline
    /// The Repeat menu's Custom… editor (issue #312).
    case customRepeat
    /// Add to Note… under a note document (issue #321).
    case addToNote

    var id: Self { self }
}

/// Keeps the open task's detail in one piece while the layout around it changes.
///
/// A window that crosses the size-class boundary moves the detail from the inspector onto the
/// navigation stack, or back, and SwiftUI builds a new screen for it. The shell owns this, so
/// the new screen goes on with the same model, drafts included, and puts the keyboard back
/// into the field that was being edited. The detail's sheets are the shell's too
/// (``SwiftUI/View/taskDetailSheets(_:lists:)``): presented above the layout switch, a sheet
/// stays open while the screen under it is replaced (audit E-2).
///
/// The menu commands read the open task from here too (``OpenTaskActions/state``), because the
/// detail's model follows every task, whichever list it was opened from.
@Observable
@MainActor
final class TaskDetailContinuity {
    /// The open detail's model; `nil` without one.
    private(set) var model: TaskDetailModel?
    /// The field with the keyboard.
    private(set) var editedField: TaskDetailScreen.Field?
    /// The field the next screen of the task should edit: Edit Title, or the one that was
    /// edited before the layout changed.
    private(set) var requestedField: TaskDetailScreen.Field?
    /// The sheet over the detail. It belongs to the open task, not to the screen that asked
    /// for it.
    private(set) var sheet: TaskDetailSheet?
    /// Counts the times the title gave the keyboard back to the list beside it
    /// (``returnKeyboardToList()``).
    private(set) var keyboardReturns = 0
    /// The task as it was asked for; the model's own ID can move on to a copy.
    @ObservationIgnored private var openedID: TaskID?

    /// The model for the detail of `id`: the open one, or a new one. Called while a screen is
    /// being made, so it changes nothing observable.
    func model(for id: TaskID, make: () -> TaskDetailModel) -> TaskDetailModel {
        if let model, openedID == id { return model }
        return make()
    }

    /// The detail of `id` is on screen with `model`.
    func opened(_ id: TaskID, model: TaskDetailModel) {
        guard openedID != id || self.model !== model else { return }
        openedID = id
        self.model = model
    }

    /// The open task is now `id`, or none: what belonged to another one is dropped.
    func follow(_ id: TaskID?) {
        guard openedID != id else { return }
        openedID = nil
        model = nil
        editedField = nil
        requestedField = nil
        sheet = nil
    }

    func edited(_ field: TaskDetailScreen.Field?) {
        guard editedField != field else { return }
        editedField = field
    }

    /// The layout changes: the field in use is asked for again on the other side.
    func layoutWillChange() {
        requestedField = editedField
    }

    func edit(_ field: TaskDetailScreen.Field) {
        requestedField = field
    }

    /// The field to edit now, once.
    func takeRequestedField() -> TaskDetailScreen.Field? {
        defer { if requestedField != nil { requestedField = nil } }
        return requestedField
    }

    /// Editing the title ended with Return or Escape: the list beside the detail takes the
    /// keyboard again, so the arrow keys go on from the open task (audit E-4).
    func returnKeyboardToList() {
        keyboardReturns += 1
    }

    /// Opens `sheet` over the detail, or closes the open one with `nil`.
    func present(_ sheet: TaskDetailSheet?) {
        guard self.sheet != sheet else { return }
        self.sheet = sheet
    }
}

/// What closes a task detail where `dismiss` can't: the shell, for its inspector, which has
/// no screen under it (``ShellCommands``), and a task's own window (``TaskWindowCommands``).
@MainActor
protocol TaskDetailCloser: AnyObject, Sendable {
    func closeTaskDetail()
}

/// Closes the task detail where `dismiss` can't. It holds the closer, which lives as long as
/// the window, and compares it by identity: the detail no longer redraws on every update of
/// the window, as it did with a closure (audit VU-2).
struct CloseTaskDetailAction: Equatable {
    private let closer: any TaskDetailCloser

    init(_ closer: any TaskDetailCloser) {
        self.closer = closer
    }

    @MainActor
    func callAsFunction() {
        closer.closeTaskDetail()
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.closer === rhs.closer
    }
}

extension EnvironmentValues {
    /// Closes the task detail in the inspector and in a window of its own; `nil` on a
    /// navigation stack.
    @Entry var closeTaskDetail: CloseTaskDetailAction?
}
#endif
