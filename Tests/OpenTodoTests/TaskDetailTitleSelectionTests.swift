import Foundation
import SwiftUI
import Testing
@testable import OpenTodo

#if os(iOS)
import UIKit
#endif

/// Issue #23: the insertion point stays where the user types in a task's title, also
/// while a new time is typed into the middle of it.
@MainActor
@Suite("Task detail title: the insertion point stays put")
struct TaskDetailTitleSelectionTests {
    struct Case: Sendable, CustomTestStringConvertible {
        var old: String
        var new: String
        var selection: NSRange
        var expected: NSRange
        var testDescription: String { "\(old) → \(new) at \(selection)" }
    }

    nonisolated static let cases: [Case] = [
        // Unchanged text: the selection stays.
        Case(
            old: "Anna anrufen", new: "Anna anrufen", selection: NSRange(location: 4, length: 0),
            expected: NSRange(location: 4, length: 0)),
        // A change after the caret: it keeps its offset.
        Case(
            old: "Anna anrufen", new: "Anna anrufen 8Uhr", selection: NSRange(location: 4, length: 0),
            expected: NSRange(location: 4, length: 0)),
        // A change before the caret: it keeps its distance from the end.
        Case(
            old: "Anna 9 Uhr anrufen", new: "Anna 8 Uhr anrufen", selection: NSRange(location: 11, length: 0),
            expected: NSRange(location: 11, length: 0)),
        Case(
            old: "Anna anrufen", new: "Morgen Anna anrufen", selection: NSRange(location: 5, length: 0),
            expected: NSRange(location: 12, length: 0)),
        // The caret inside replaced words: after the new words.
        Case(
            old: "Anna um 9 anrufen", new: "Anna um 10:30 anrufen", selection: NSRange(location: 9, length: 0),
            expected: NSRange(location: 13, length: 0)),
        // A selection around a change grows with it.
        Case(
            old: "Anna 9 Uhr anrufen", new: "Anna 10 Uhr anrufen", selection: NSRange(location: 5, length: 5),
            expected: NSRange(location: 5, length: 6)),
        // Emoji count as two UTF-16 units, as in NSRange.
        Case(
            old: "🌱 gießen", new: "🌱 morgen gießen", selection: NSRange(location: 3, length: 0),
            expected: NSRange(location: 3, length: 0)),
        // Shorter text: never past the end.
        Case(
            old: "Anna anrufen 8 Uhr", new: "Anna", selection: NSRange(location: 18, length: 0),
            expected: NSRange(location: 4, length: 0)),
        Case(
            old: "Anna", new: "", selection: NSRange(location: 2, length: 0),
            expected: NSRange(location: 0, length: 0)),
    ]

    @Test("A title replaced from elsewhere keeps the selection relative to the change", arguments: cases)
    func replaced(_ example: Case) {
        #expect(TitleSelection.range(example.selection, from: example.old, to: example.new) == example.expected)
    }

    #if os(iOS)
    @Observable
    final class Title {
        var text: String
        init(_ text: String) { self.text = text }
    }

    private struct Host: View {
        @Bindable var title: Title
        let savedTitle: String
        var body: some View {
            TaskDetailTitleField(
                text: $title.text, isFocused: true, onFocusChange: { _ in },
                onEscape: { title.text = savedTitle }
            )
            .frame(width: 320, alignment: .topLeading)
        }
    }

    private func textView(in view: UIView) -> UITextView? {
        if let found = view as? UITextView { return found }
        for subview in view.subviews {
            if let found = textView(in: subview) { return found }
        }
        return nil
    }

    /// Lets SwiftUI apply the binding's change to the text view.
    private func settle(_ window: UIWindow) async throws {
        for _ in 0..<3 {
            try await Task.sleep(for: .milliseconds(20))
            window.layoutIfNeeded()
        }
    }

    @Test("Typing a time into the middle of a title keeps the insertion point after each keystroke")
    func typingInTheMiddle() async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let title = Title("Anna anrufen")
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 320, height: 200)
        window.rootViewController = UIHostingController(rootView: Host(title: title, savedTitle: title.text))
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        try await settle(window)
        let field = try #require(textView(in: window), "The title field holds a text view")
        #expect(field.accessibilityIdentifier == "task-title-field")
        try #require(field.becomeFirstResponder(), "The field takes the keyboard")

        field.selectedRange = NSRange(location: 5, length: 0)
        for (index, character) in "8 Uhr ".enumerated() {
            field.insertText(String(character))
            try await settle(window)
            #expect(field.selectedRange == NSRange(location: 6 + index, length: 0), "after “\(character)”")
        }
        #expect(title.text == "Anna 8 Uhr anrufen")
        #expect(field.text == "Anna 8 Uhr anrufen")

        // A change from elsewhere, before the caret: the caret stays after the typed words.
        title.text = "Anna 9 Uhr anrufen"
        try await settle(window)
        #expect(field.text == "Anna 9 Uhr anrufen")
        #expect(field.selectedRange == NSRange(location: 11, length: 0))

        // The list checks for a text responder as soon as the draft is restored.
        // This must hold even before the next SwiftUI layout pass.
        let escape = try #require(field.keyCommands?.first { $0.input == UIKeyCommand.inputEscape })
        let action = try #require(escape.action)
        try #require(UIApplication.shared.sendAction(action, to: field, from: escape, for: nil))
        #expect(title.text == "Anna anrufen")
        #expect(!field.isFirstResponder)
    }
    #endif
}
