#if os(macOS)
import AppKit
import OpenTodoFeatures

/// Where a selection command's key goes at the moment it is pressed (issue #422).
///
/// The Task menu's Delete (⌘⌫) acts on the selected tasks wherever the keyboard focus is in
/// the window. A menu shortcut is handled before the focused view sees the key, so a text
/// field would lose its own ⌘⌫ (delete to the beginning of the line). The window dims the
/// item for the fields it knows (``MacShell``); for every other field with the insertion
/// point, such as a new comment, the command asks here and hands the key on.
@MainActor
enum MacSelectionKeys {
    /// Runs `deleteSelection`, or deletes text when a field has the insertion point, or
    /// does nothing under a sheet or a popover (``SelectionCommandRoute``).
    static func delete(_ deleteSelection: () -> Void) {
        let keyWindow = NSApp.keyWindow
        let route = SelectionCommandRoute.delete(
            isEditingText: keyWindow?.firstResponder is NSText,
            // A sheet or a popover is the key window instead of the window it belongs to.
            isCovered: keyWindow == nil || keyWindow !== NSApp.mainWindow)
        switch route {
        case .selection:
            deleteSelection()
        case .textField:
            NSApp.sendAction(#selector(NSResponder.deleteToBeginningOfLine(_:)), to: nil, from: nil)
        case .none:
            break
        }
    }
}
#endif
