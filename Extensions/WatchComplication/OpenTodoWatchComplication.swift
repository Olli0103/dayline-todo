import SwiftUI
import WidgetKit

/// The Watch's widgets (docs/architecture.md, "Watch"):
/// - New Task (WP-51): opens dictation; shows no data.
/// - Today (audit G-20): the open count and the next tasks, from the Watch app's snapshot in the
///   Watch's App Group (``WatchAppGroup``).
/// - Due Soon (audit G-20): the Smart Stack's card of a task due at a time, around its time.
/// - The New Task control (audit G-20): opens dictation from the Control Center and the
///   Action Button.
@main
struct OpenTodoWatchComplication: WidgetBundle {
    var body: some Widget {
        NewTaskComplication()
        TodayComplication()
        DueTaskRelevanceWidget()
        NewTaskControl()
    }
}
