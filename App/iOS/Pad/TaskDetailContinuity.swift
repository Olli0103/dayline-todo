#if os(iOS)
import OpenTodoFeatures
import OpenTodoModel
import SwiftUI

/// Keeps the open task's detail in one piece while the layout around it changes.
///
/// A window that crosses the size-class boundary moves the detail from the inspector onto the
/// navigation stack, or back, and SwiftUI builds a new screen for it. The shell owns this, so
/// the new screen goes on with the same model, drafts included, and puts the keyboard back
/// into the field that was being edited.
///
/// The menu commands read the open task from here too (``PadTaskCommands``), because the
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
}

extension EnvironmentValues {
    /// Closes the task detail where `dismiss` can't: in the inspector, which has no screen
    /// under it, and in a window of its own. `nil` on a navigation stack.
    @Entry var closeTaskDetail: (@MainActor () -> Void)? = nil
}
#endif
