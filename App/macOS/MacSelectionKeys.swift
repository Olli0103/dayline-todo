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
    /// Runs `deleteSelection`, or deletes text when ⌘⌫ was pressed in a field with the
    /// insertion point, or does nothing under a sheet or a popover (``deleteRoute(isEditingText:isCovered:isKeyEquivalent:)``).
    static func delete(_ deleteSelection: () -> Void) {
        let keyWindow = NSApp.keyWindow
        let route = deleteRoute(
            isEditingText: keyWindow?.firstResponder is NSText, isCovered: isCovered,
            isKeyEquivalent: NSApp.currentEvent?.type == .keyDown)
        switch route {
        case .selection:
            deleteSelection()
        case .textField:
            NSApp.sendAction(#selector(NSResponder.deleteToBeginningOfLine(_:)), to: nil, from: nil)
        case .none:
            break
        }
    }

    /// Runs any other selection command, unless a sheet, a popover or Quick Entry is in
    /// front of the list (``SelectionCommandRoute/command(isCovered:)``).
    static func perform(_ command: () -> Void) {
        guard SelectionCommandRoute.command(isCovered: isCovered) == .selection else { return }
        command()
    }

    /// Where Delete goes. Only ⌘⌫ itself belongs to a text field with the insertion point:
    /// Task › Delete chosen with the pointer means the selected tasks (audit F-13).
    ///
    /// - Parameter isKeyEquivalent: The command came from its key (⌘⌫), not from a click
    ///   on the menu item.
    static func deleteRoute(isEditingText: Bool, isCovered: Bool, isKeyEquivalent: Bool) -> SelectionCommandRoute {
        SelectionCommandRoute.delete(isEditingText: isEditingText && isKeyEquivalent, isCovered: isCovered)
    }

    /// A sheet or a popover is the key window instead of the window it belongs to.
    private static var isCovered: Bool {
        NSApp.keyWindow == nil || NSApp.keyWindow !== NSApp.mainWindow
    }
}

extension MacSelectionCommands {
    /// These commands for the menu bar: each looks whether the list is in front at the
    /// moment it is chosen (``MacSelectionKeys/perform(_:)``). Delete has its own route.
    @MainActor
    var ifListIsInFront: MacSelectionCommands {
        func guarded(_ command: @escaping () -> Void) -> () -> Void {
            { MacSelectionKeys.perform(command) }
        }
        func guarded<Value>(_ command: @escaping (Value) -> Void) -> (Value) -> Void {
            { value in MacSelectionKeys.perform { command(value) } }
        }
        var commands = self
        commands.toggleCompletion = guarded(toggleCompletion)
        commands.skip = skip.map { guarded($0) }
        commands.editTitle = editTitle.map { guarded($0) }
        if let reorder {
            commands.reorder = TaskReorderActions(canMoveUp: reorder.canMoveUp, canMoveDown: reorder.canMoveDown) { step in
                MacSelectionKeys.perform { reorder.move(step) }
            }
        }
        commands.schedule = schedule.map { guarded($0) }
        commands.applyWhen = applyWhen.map { guarded($0) }
        commands.pickDate = pickDate.map { guarded($0) }
        commands.move = guarded(move)
        commands.pickProject = guarded(pickProject)
        commands.setPriority = guarded(setPriority)
        return commands
    }
}
#endif
