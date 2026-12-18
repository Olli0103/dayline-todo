import Foundation
import Testing
@testable import OpenTodoDesignSystem

/// A parent's subtasks in a list's outline: "1/3" on screen, which VoiceOver reads as the
/// fraction "one third" (audit H-11), so it gets words of its own.
@Suite("Subtask progress")
struct SubtaskProgressTests {
    @Test("The count is shown as done/total and read in words, in English and German")
    func progress() {
        #expect(SubtaskProgress.text(done: 1, total: 3) == "1/3")
        #expect(SubtaskProgress.spokenText(done: 1, total: 3, locale: Locale(identifier: "en_US")) == "1 of 3 done")
        #expect(SubtaskProgress.spokenText(done: 0, total: 12, locale: Locale(identifier: "de_DE")) == "0 von 12 erledigt")
        #expect(!SubtaskProgress.spokenText(done: 1, total: 3, locale: Locale(identifier: "en_US")).contains("/"))
    }
}
