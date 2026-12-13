#if os(iOS)
import AppIntents
import SwiftUI
import WidgetKit

/// "New Task" for Control Center, the Lock Screen and the Action Button (WP-51): opens
/// OpenTodo with Quick Add ready to type (``QuickAddControlIntent``).
struct QuickAddControl: ControlWidget {
    static let kind = "QuickAddControl"

    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: Self.kind) {
            ControlWidgetButton(action: QuickAddControlIntent()) {
                Label {
                    Text("New Task", tableName: "Widgets")
                } icon: {
                    Image(systemName: "square.and.pencil")
                }
            }
        }
        .displayName(LocalizedStringResource("New Task", table: "Widgets"))
        .description(LocalizedStringResource("Opens OpenTodo with a new task ready to type.", table: "Widgets"))
    }
}
#endif
