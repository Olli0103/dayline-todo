import Foundation
import Testing
@testable import OpenTodo

@MainActor
struct RepositoryUndoScopeTests {
    #if os(macOS)
    @Test func windowQuickAddCannotRegisterLateOrRedoAfterSwitchingAccounts() async {
        let manager = UndoManager()
        let scope = RepositoryUndoScope()
        let target = QuickAddUndoTarget(
            undo: { _ in
                Issue.record("Quick Add reversed a command after the account changed")
                return nil
            }, undoManager: manager, scope: scope)
        target.register("save")
        #expect(manager.canUndo)
        manager.undo()
        #expect(manager.canRedo)
        scope.invalidate()
        target.register("late")
        #expect(!manager.canUndo)
        #expect(!manager.canRedo)
        await Task.yield()
    }
    #endif

    @Test func closingOneRepositoryLeavesOtherUndoStepsAlone() {
        let manager = UndoManager()
        let scope = RepositoryUndoScope()
        let first = NativeUndoRegistrar(scope: scope)
        let second = NativeUndoRegistrar()
        first.undoManager = manager
        second.undoManager = manager
        second.register("same", name: "B") { _, _ in nil }
        first.register("same", name: "A") { _, _ in nil }
        #expect(manager.undoActionName == "A")
        scope.invalidate()
        first.register("late", name: "Late") { _, _ in nil }
        #expect(manager.undoActionName == "B")
        #expect(!first.undo())
        #expect(manager.canUndo)
    }

    @Test func signOutRemovesRedoAndStopsQueuedReversal() async {
        let manager = UndoManager()
        let scope = RepositoryUndoScope()
        let registrar = NativeUndoRegistrar(scope: scope)
        registrar.undoManager = manager
        registrar.register("command", name: "Change") { _, _ in
            Issue.record("A queued reversal ran after the repository closed")
            return nil
        }
        manager.undo()
        #expect(manager.canRedo)
        scope.invalidate()
        #expect(!manager.canRedo)
        await Task.yield()
    }
}
