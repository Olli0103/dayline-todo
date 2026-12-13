import Foundation
import Observation
import OpenTodoModel
import OpenTodoRepository

/// Hands tasks saved where there is no undo stack of their own to a window, so that
/// window's Edit › Undo Add Task removes them (issue #106).
///
/// The Mac's Quick Entry panel saves through its own ``QuickAddModel`` while the app's
/// windows may be in the background, or closed. The panel gives every save to this
/// handoff (``collectSaves(of:)``); a window takes what is waiting (``take()``) and
/// registers each task's creation with its `UndoManager`, exactly as a task saved from
/// that window's own Quick Add. Each step is undone through the model that saved it,
/// so it goes to the repository the task was saved in.
///
/// Only one window takes a save: ``take()`` empties the queue. Windows observe
/// ``pendingCount`` to know when to take.
@Observable
@MainActor
public final class QuickAddUndoHandoff {
    /// A saved task waiting for a window's undo stack.
    public struct Entry: Sendable {
        /// The task as saved, and the ID of its `create` command.
        public let saved: QuickAddSavedTask
        /// Reverts a command of this save through the model that saved it: the
        /// `create`, or, to redo, the inverse an earlier call returned. `nil` when the
        /// undo failed (``QuickAddModel/undo(_:)``).
        public let undo: @MainActor @Sendable (CommandID) async -> CommandID?

        public init(saved: QuickAddSavedTask, undo: @escaping @MainActor @Sendable (CommandID) async -> CommandID?) {
            self.saved = saved
            self.undo = undo
        }
    }

    /// How many saves are waiting for a window. Observe it to know when to ``take()``.
    public private(set) var pendingCount = 0
    @ObservationIgnored private var pending: [Entry] = []

    public init() {}

    /// Gives every task `model` saves from now on to this handoff, replacing any earlier
    /// ``QuickAddModel/onSave`` of the model.
    public func collectSaves(of model: QuickAddModel) {
        model.onSave = { [weak self, weak model] saved in
            guard let self, let model else { return }
            self.add(Entry(saved: saved) { [model] id in await model.undo(id) })
        }
    }

    /// Adds a saved task to the waiting ones.
    public func add(_ entry: Entry) {
        pending.append(entry)
        pendingCount = pending.count
    }

    /// Takes every waiting save, oldest first. A second call gets only what was saved
    /// since, so only one window registers each save.
    public func take() -> [Entry] {
        let taken = pending
        pending = []
        if pendingCount != 0 { pendingCount = 0 }
        return taken
    }

    /// Drops the waiting saves without registering them, for example when the account
    /// changes. The tasks stay.
    public func discardPending() {
        _ = take()
    }
}
