import Testing
@testable import OpenTodo

@Suite("Whole words")
struct WholeWordsTests {
    @Test("Words are the runs between spaces; a compound splits after its hyphens")
    func words() {
        #expect(WholeWords.words(in: "kommen von deinem OpenTodo-Server.") == [
            "kommen", "von", "deinem", "OpenTodo-", "Server.",
        ])
        #expect(WholeWords.words(in: "sign-in, E-Mail") == ["sign-", "in,", "E-", "Mail"])
        // A hyphen at the start, at the end or before another hyphen stays with its word.
        #expect(WholeWords.words(in: "-5 a- b--c") == ["-5", "a-", "b--", "c"])
        #expect(WholeWords.words(in: "Wochenende Wochenende") == ["Wochenende"])
    }
}
