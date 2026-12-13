import AppIntents
import Foundation
import OpenTodoExtensionBridge
import OpenTodoModel

/// The completion circle of a Today widget row (WP-51). Runs in the widget extension: it
/// only queues the completion in the App Group folder for the signed-in account and tells
/// a running app; the app performs it like a list's completion (with the task's open
/// subtasks unless the account keeps them) and sends it. WidgetKit reloads the widget after
/// `perform()`, which then shows the row checked until the app has taken the change in.
///
/// Nothing is queued while no account is signed in, or for a task the widget does not
/// show as completable (a repeating series; the widget offers no button for it).
struct CompleteTaskWidgetIntent: AppIntent {
    static let title = LocalizedStringResource("Complete Task", table: "Widgets")
    static let isDiscoverable = false

    @Parameter(title: LocalizedStringResource("Task", table: "Widgets"))
    var taskID: String

    init() {}

    init(taskID: TaskID) {
        self.taskID = taskID.rawValue
    }

    func perform() async throws -> some IntentResult {
        let id = TaskID(taskID)
        guard id.isWellFormed, let container = AppGroup.container, let state = container.readState(),
            let account = state.account, !state.notCompletableTaskIDs.contains(id)
        else { return .result() }
        let command = ExtensionCommand(accountID: account.id, action: .complete(id), issuedAt: Date(), source: .widget)
        try container.enqueue(command)
        AppGroup.notifyApp()
        return .result()
    }
}
