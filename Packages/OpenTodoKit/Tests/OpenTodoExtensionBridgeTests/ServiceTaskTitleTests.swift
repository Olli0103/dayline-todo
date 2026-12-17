import Foundation
import Testing
@testable import OpenTodoExtensionBridge

/// Text another Mac app sends through Services › New Task in Dayline (audit F-20): it opens
/// Quick Entry with the text as the task's title, one line, as the Share extension makes one.
@Suite("Text from the Services menu as a Quick Add title")
struct ServiceTaskTitleTests {
    @Test("Every run of white space, new lines included, becomes one space")
    func oneLine() {
        #expect(SharedTaskDraft.serviceTitle("  Call Anna\nabout the offer\t tomorrow \n") == "Call Anna about the offer tomorrow")
        #expect(SharedTaskDraft.serviceTitle("Größe ändern") == "Größe ändern")
    }

    @Test("Blank text gives no title", arguments: ["", "   ", "\n\t\n"])
    func blank(text: String) {
        #expect(SharedTaskDraft.serviceTitle(text) == nil)
    }

    @Test("A long text is shortened at a word with an ellipsis, as the Share extension does")
    func long() throws {
        let words = Array(repeating: "word", count: 80).joined(separator: " ")
        let title = try #require(SharedTaskDraft.serviceTitle(words))
        #expect(title.count <= SharedTaskDraft.maximumTitleLength)
        #expect(title.hasSuffix("word…"))
    }
}
