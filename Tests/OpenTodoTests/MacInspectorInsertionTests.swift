#if os(macOS)
import AppKit
import OpenTodoFeatures
import OpenTodoModel
import OpenTodoRepository
import SwiftUI
import Testing
@testable import OpenTodo

/// Exercise the inspector, including focus changes, line wrapping and the date suggestion.
/// Each case has its own field editor. No shortcut or event goes to the user's key window.
@MainActor
@Suite("Editing inside an existing Mac task")
struct MacInspectorInsertionTests {
    private struct Editor: View {
        let lists: TaskLists
        let item: TaskItem
        @FocusState var focus: MacFocus?
        var body: some View {
            MacInspector(lists: lists, taskID: item.id, initialTask: item, focus: $focus)
                .frame(width: 320, height: 740)
        }
    }

    enum Field: Sendable { case title, notes }

    @Test("The insertion point follows each space and letter across layout passes", arguments: [Field.title, .notes])
    func typingInTheMiddle(_ field: Field) async throws {
        let prefix = "🌱 Anna anrufen und die Pflanzliste für den Garten mit ihr"
        let suffix = " und ihren Kindern in der Gärtnerei gemeinsam durchgehen"
        let value = prefix + suffix
        var item = TaskItem(id: .generate(), title: field == .title ? value : "Garden", createdAt: Date())
        if field == .notes { item.notes = value }
        let fixtures = FixtureRepository(projects: [], tasks: [item])
        let content = NSHostingController(rootView: Editor(lists: TaskLists(repository: fixtures), item: item))
        content.sceneBridgingOptions = []
        let window = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 320, height: 740),
            styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer {
            window.close()
            window.contentViewController = nil
        }
        window.contentViewController = content
        window.alphaValue = 0
        window.orderFrontRegardless()
        let deadline = ContinuousClock.now + .seconds(5)
        while (window.firstResponder as? NSTextView)?.string != value, ContinuousClock.now < deadline {
            if let input = input(containing: value, in: content.view) {
                window.makeFirstResponder(input)
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        let editor = try #require(window.firstResponder as? NSTextView)
        try #require(editor.string == value)
        editor.setSelectedRange(NSRange(location: prefix.utf16.count, length: 0))
        var typed = prefix
        for character in " morgen 8 Uhr" {
            editor.insertText(String(character), replacementRange: NSRange(location: NSNotFound, length: 0))
            typed.append(character)
            // Let SwiftUI feed the change back to AppKit before checking the selection.
            try await Task.sleep(for: .milliseconds(20))
            content.view.layoutSubtreeIfNeeded()
            #expect(window.firstResponder === editor)
            #expect(editor.selectedRange() == NSRange(location: typed.utf16.count, length: 0))
            #expect(editor.string == typed + suffix)
        }
    }

    private func input(containing text: String, in view: NSView) -> NSView? {
        if let field = view as? NSTextField, field.isEditable, field.stringValue == text { return field }
        if let field = view as? NSTextView, field.isEditable, field.string == text { return field }
        for child in view.subviews {
            if let field = input(containing: text, in: child) { return field }
        }
        return nil
    }
}
#endif
