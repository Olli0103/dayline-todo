import AppIntents
import SwiftUI
import WidgetKit

/// "New Task" for the Watch's Control Center and Action Button (audit G-20): opens the Watch
/// app's dictation screen (``WatchNewTaskIntent``). The iPhone's control opens the iPhone app,
/// so watchOS does not offer it here.
struct NewTaskControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: WatchComplicationKind.newTaskControl) {
            ControlWidgetButton(action: WatchNewTaskIntent()) {
                Label {
                    Text("New Task", tableName: "WatchComplication")
                } icon: {
                    Image(systemName: "plus")
                }
            }
        }
        .displayName(LocalizedStringResource("New Task", table: "WatchComplication"))
        .description(LocalizedStringResource("Dictate a task for your Inbox.", table: "WatchComplication"))
    }
}
