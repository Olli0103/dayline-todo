import Foundation
import OpenTodoModel

/// One lifetime per open repository across all of its windows. Track both undo
/// and redo targets weakly so a window can release individual steps at any time.
@MainActor
final class RepositoryUndoScope {
    private let targets = NSMapTable<AnyObject, UndoManager>.weakToWeakObjects()
    private(set) var isActive = true

    func track(_ target: AnyObject, in manager: UndoManager) {
        targets.setObject(manager, forKey: target)
    }

    func invalidate() {
        isActive = false
        for target in targets.keyEnumerator().allObjects {
            let handle = target as AnyObject
            targets.object(forKey: handle)?.removeAllActions(withTarget: handle)
        }
        targets.removeAllObjects()
    }
}

/// Registers asynchronous repository changes with the window's native UndoManager.
/// The opposite step is registered synchronously, while the manager is undoing or
/// redoing. That step waits for the inverse command ID before it can run.
@MainActor
final class NativeUndoRegistrar {
    typealias Reversal = @MainActor (CommandID, _ isRedo: Bool) async -> CommandID?

    private let scope: RepositoryUndoScope

    init(scope: RepositoryUndoScope = RepositoryUndoScope()) {
        self.scope = scope
    }

    weak var undoManager: UndoManager?
    var onFailedReversal: (() -> Void)?
    private var pendingReversal: Handle?
    /// The steps registered last, oldest first (at most `stepLimit`), to take one off the
    /// stack when the next one replaces it or it is withdrawn.
    private var steps: [(id: CommandID, handle: Handle)] = []
    private static let stepLimit = 100

    /// - Parameter replacesPrevious: The step takes in the one registered just before it
    ///   under the same `id` (completions in a row, `UndoToast.mergesPrevious`, issue
    ///   #410): that one leaves the stack, so one Undo reverts them all.
    func register(_ id: CommandID, name: String, replacesPrevious: Bool = false, revert: @escaping Reversal) {
        guard scope.isActive, let undoManager else { return }
        if replacesPrevious, let latest = steps.last, latest.id == id {
            undoManager.removeAllActions(withTarget: latest.handle)
            steps.removeLast()
        }
        let handle = Handle(id)
        steps.append((id, handle))
        if steps.count > Self.stepLimit { steps.removeFirst(steps.count - Self.stepLimit) }
        register(handle, name: name, isRedo: false, in: undoManager, revert: revert)
    }

    /// Takes the step with `id` off the undo stack without undoing it
    /// (`UndoCoordinator.withdrawUndo(where:)`): a deletion whose item was restored from
    /// the Trash is no longer offered by Edit › Undo, ⌘Z or Shake to Undo. Does nothing
    /// for a step that was undone already or is not among the last `stepLimit`.
    func withdraw(_ id: CommandID) {
        for step in steps where step.id == id {
            undoManager?.removeAllActions(withTarget: step.handle)
        }
        steps.removeAll { $0.id == id }
    }

    /// The visible iPhone button and platform gestures use the same undo stack.
    func undo() -> Bool {
        guard scope.isActive else { return false }
        if pendingReversal != nil { return true }
        guard let undoManager, undoManager.canUndo else { return false }
        undoManager.undo()
        return true
    }

    private func register(
        _ handle: Handle, name: String, isRedo: Bool, in undoManager: UndoManager, revert: @escaping Reversal
    ) {
        scope.track(handle, in: undoManager)
        let needsGroup = undoManager.groupingLevel == 0
        let groupsByEvent = undoManager.groupsByEvent
        if needsGroup {
            undoManager.groupsByEvent = false
            undoManager.beginUndoGrouping()
        }
        // The handler retains the target until the manager consumes or removes the step.
        undoManager.registerUndo(withTarget: handle) { [weak self, weak undoManager, handle] _ in
            MainActor.assumeIsolated {
                guard let self, self.scope.isActive, let undoManager else { return }
                let preceding = self.pendingReversal
                let next = Handle { [scope = self.scope] in
                    _ = await preceding?.commandID
                    guard let id = await handle.commandID, scope.isActive else { return nil }
                    return await revert(id, isRedo)
                }
                self.pendingReversal = next
                self.register(next, name: name, isRedo: !isRedo, in: undoManager, revert: revert)
                Task { [weak self, weak undoManager] in
                    if await next.commandID == nil {
                        undoManager?.removeAllActions(withTarget: next)
                        self?.onFailedReversal?()
                    }
                    if self?.pendingReversal === next { self?.pendingReversal = nil }
                }
            }
        }
        undoManager.setActionName(name)
        if needsGroup {
            undoManager.endUndoGrouping()
            undoManager.groupsByEvent = groupsByEvent
        }
    }

    private final class Handle: Sendable {
        private let task: Task<CommandID?, Never>

        init(_ id: CommandID) {
            task = Task { id }
        }

        init(_ operation: @escaping @MainActor @Sendable () async -> CommandID?) {
            task = Task { await operation() }
        }

        var commandID: CommandID? {
            get async { await task.value }
        }
    }
}
