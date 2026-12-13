import SwiftUI
import WidgetKit

/// The widget extension (WP-51; docs/architecture.md, "Widgets and extensions"): the Today
/// widget on iPhone and Mac and, on iPhone, the Quick Add control for Control Center, the
/// Lock Screen and the Action Button.
///
/// The extension reads the Today state the app writes into the App Group folder and queues
/// completions there; the app performs and sends them. It holds no credentials, links no
/// database or network code, and never talks to the server.
@main
struct OpenTodoWidgets: WidgetBundle {
    var body: some Widget {
        TodayWidget()
        #if os(iOS)
        QuickAddControl()
        #endif
    }
}
