#if os(iOS)
import OpenTodoFeatures
import OpenTodoModel
import SwiftUI

/// The Where editor pushed from the task detail's Where row (issue #93): a choice saves
/// the location and goes back to the detail.
struct TaskDetailWhereScreen: View {
    let model: TaskDetailModel

    @Environment(\.dismiss) private var dismiss
    @Environment(\.calendar) private var calendar
    @Environment(\.locale) private var locale

    var body: some View {
        WhereEditor(
            current: model.rows(calendar: calendar)?.location ?? TaskDetailWhere.none,
            actions: WhereActions(model: model),
            language: WhereEditor.searchLanguage(locale),
            onFinish: { dismiss() }
        )
    }
}

/// The task's reminders, pushed from the Reminder row (issue #93): its location reminders
/// with Edit…, Arm Again and Delete, and When I arrive and When I leave to add one. They
/// fire on this iPhone (``LocationReminderSections``). **Add a Location…** pushes the
/// Where editor when the task needs a location with a point first.
///
/// The screen follows the task itself (issue #396): the detail's own `.task` ends while
/// this screen covers it, so without it a reminder changed on another device kept its old
/// trigger and radius here until the user went back.
struct TaskDetailRemindersScreen: View {
    let model: TaskDetailModel

    @State private var isShowingWhere = false
    @State private var reminderForm: LocationReminderFormRequest?
    @Environment(\.calendar) private var calendar

    var body: some View {
        let rows = model.rows(calendar: calendar)
        Form {
            if let task = model.task, let rows {
                LocationReminderSections(
                    reminders: rows.reminders,
                    actions: WhereActions(model: model),
                    form: $reminderForm,
                    onAddLocation: task.canEditLocation ? { isShowingWhere = true } : nil,
                    // The screen's title says Location Reminders (design review R-2).
                    showsHeading: false
                )
            }
        }
        .locationReminderForm(
            $reminderForm, placeName: rows?.reminders.placeName, actions: WhereActions(model: model))
        .navigationTitle(Text("Location Reminders", tableName: "TaskDetail"))
        .navigationBarTitleDisplayMode(.inline)
        .navigationDestination(isPresented: $isShowingWhere) {
            TaskDetailWhereScreen(model: model)
        }
        .task { await model.run() }
        .accessibilityIdentifier("task-detail-reminders")
    }
}
#endif
