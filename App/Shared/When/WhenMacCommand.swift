#if os(macOS)
import OpenTodoFeatures
import SwiftUI

/// Opens the When popover for the key window's selected task.
struct WhenCommand {
    let open: () -> Void
}

extension FocusedValues {
    /// Published by ``WhenPickerHost`` while a task is selected.
    @Entry var whenCommand: WhenCommand?
}

/// Task › When… ⌘S (docs/ux-concept.md §3.3): opens the When popover for the selected
/// task. In the popover ↓ moves from Today to Tomorrow and Return applies it, so
/// ⌘S ↓ ↩ reschedules to tomorrow. Disabled without a selection.
struct WhenMenuButton: View {
    @FocusedValue(\.whenCommand) private var command

    var body: some View {
        Button {
            command?.open()
        } label: {
            Text("When…", tableName: "When")
        }
        .keyboardShortcut("s")
        .disabled(command == nil)
    }
}
#endif
