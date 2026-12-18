#if os(macOS)
import AppKit
import OpenTodoFeatures
import Testing
@testable import OpenTodo

/// Edit › Undo and Redo in windows that keep no task changes, and the Dock menu.
@MainActor
@Suite("Mac commands without a task window", .serialized)
struct MacCommandFallbackTests {
    /// Keeps its own undo stack, as a window's field editor does.
    private final class TypingView: NSTextView {
        let typing = UndoManager()
        override var undoManager: UndoManager? { typing }
    }

    /// What ``MacUndoMenu`` sent.
    private final class Sent {
        var selectors: [Selector] = []
    }

    @Test("They undo and redo the typing of the field with the keyboard")
    func undoesTyping() {
        let view = TypingView()
        let sent = Sent()
        let menu = MacUndoMenu(firstResponder: { view }, send: { sent.selectors.append($0) })
        menu.refresh()
        #expect(menu.state == .unavailable)

        view.typing.registerUndo(withTarget: view) { view in
            view.typing.registerUndo(withTarget: view) { _ in }
        }
        view.typing.setActionName("Typing")
        menu.refresh()
        #expect(menu.state.canUndo)
        #expect(menu.state.undoSource == .responder)
        #expect(menu.state.undoTitle == view.typing.undoMenuItemTitle)
        menu.perform(.undo)
        #expect(sent.selectors == [Selector(("undo:"))])

        // What the text view does with `undo:`.
        view.typing.undo()
        menu.refresh()
        #expect(!menu.state.canUndo)
        #expect(menu.state.redoSource == .responder)
        menu.perform(.redo)
        #expect(sent.selectors == [Selector(("undo:")), Selector(("redo:"))])
    }

    @Test("Without a field they are dimmed and do nothing")
    func nothingToUndo() {
        let sent = Sent()
        let menu = MacUndoMenu(firstResponder: { nil }, send: { sent.selectors.append($0) })
        menu.refresh()
        #expect(menu.state == .unavailable)
        menu.perform(.undo)
        menu.perform(.redo)
        #expect(sent.selectors.isEmpty)
    }

    @Test("The Dock menu adds a task and shows Today, Upcoming and the Inbox, as the iPhone's app icon does")
    func dockMenu() throws {
        var added = 0
        var opened: [OpenRequest] = []
        let dock = MacDockMenu(newTask: { added += 1 }, open: { opened.append($0) })
        let items = dock.makeMenu().items.filter { !$0.isSeparatorItem }
        #expect(items.count == 4)
        #expect(items.allSatisfy { !$0.title.isEmpty })
        for item in items {
            let target = try #require(item.target as? NSObject)
            _ = target.perform(item.action)
        }
        #expect(added == 1)
        #expect(opened == [.today, .upcoming, .inbox])
    }
}
#endif
