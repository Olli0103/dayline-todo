import Foundation

/// Which undo stack the Mac's Edit › Undo (or Redo) acts on, when a window has two: its
/// own, with the task changes, and the one of the text field that has the keyboard, with
/// its typing (issue #403).
///
/// The menu item names one stack's top entry and then acts on that same stack. Before,
/// the title came from the window's stack ("Undo Skip") while the action went along the
/// responder chain to the text field's, which undid the typing in Search and left the
/// occurrence skipped.
///
/// The stack whose top entry is the newer one is chosen: a task skipped after a search
/// was typed is undone first, and text typed after a task change is undone first. The
/// order is by ``Stack/latest``, a counter the app raises for a stack whenever something
/// new is registered on it (for Undo) or something on it is undone (for Redo).
public enum UndoStackChoice {
    public struct Stack: Hashable, Sendable {
        /// The stack has something to undo (for Redo: to redo).
        public var canAct: Bool
        /// When its top entry was put there, as a count that only grows; 0 for never.
        public var latest: Int

        public init(canAct: Bool, latest: Int) {
            self.canAct = canAct
            self.latest = latest
        }
    }

    /// The index of the stack to act on: of those that can, the one with the newest top
    /// entry, the earlier one in `stacks` when they are equally new. `nil` when none can.
    public static func index(in stacks: [Stack]) -> Int? {
        var chosen: Int?
        for (index, stack) in stacks.enumerated() where stack.canAct {
            if let current = chosen, stacks[current].latest >= stack.latest { continue }
            chosen = index
        }
        return chosen
    }
}
