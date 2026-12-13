import Testing
@testable import OpenTodoDesignSystem

@Suite("Word breaks")
struct WordBreaksTests {
    @Test("Words are the runs between spaces; a compound splits after its hyphens")
    func words() {
        #expect(WordBreaks.words(in: "kommen von deinem OpenTodo-Server.") == [
            "kommen", "von", "deinem", "OpenTodo-", "Server.",
        ])
        #expect(WordBreaks.words(in: "sign-in, E-Mail") == ["sign-", "in,", "E-", "Mail"])
        // A hyphen at the start, at the end or before another hyphen stays with its word.
        #expect(WordBreaks.words(in: "-5 a- b--c") == ["-5", "a-", "b--", "c"])
        #expect(WordBreaks.words(in: "Wochenende Wochenende") == ["Wochenende"])
    }

    @Test("A chip's words: a date, a time and a name")
    func chipTitles() {
        #expect(WordBreaks.words(in: "Überschritten, Gestern") == ["Überschritten,", "Gestern"])
        #expect(WordBreaks.words(in: "Beim Verlassen: Bibliothek") == ["Beim", "Verlassen:", "Bibliothek"])
        #expect(WordBreaks.words(in: "") == [])
    }

    @Test("Pieces keep every word in order, with the space before it")
    func pieces() {
        #expect(WordBreaks.pieces(in: "Zum  Eingang\nhinzufügen").map(\.text) == ["Zum", "Eingang", "hinzufügen"])
        #expect(WordBreaks.pieces(in: "Zum Eingang").map(\.followsSpace) == [false, true])
        #expect(WordBreaks.pieces(in: "von OpenTodo-Server von") == [
            .init(text: "von", followsSpace: false), .init(text: "OpenTodo-", followsSpace: true),
            .init(text: "Server", followsSpace: false), .init(text: "von", followsSpace: true),
        ])
        #expect(WordBreaks.pieces(in: "  ") == [])
    }

    /// Issue #421, the Watch's Add to Inbox button at 41 mm and AX3: the line is 93 pt,
    /// "Eingang" 78 pt and "hinzufügen" wider than the line.
    @Test("Only a word wider than the line is marked for breaking")
    func linesKeepFittingWordsWhole() {
        let lines = WordBreaks.lines(
            widths: [40, 78, 114], followsSpace: [false, true, true], space: 6, lineWidth: 93)
        #expect(lines == [
            .init(pieces: 0..<1, isTooWide: false),
            .init(pieces: 1..<2, isTooWide: false),
            .init(pieces: 2..<3, isTooWide: true),
        ])
    }

    @Test("Lines fill up to the width, spaces included, and break after a hyphen without one")
    func linesFill() {
        // 30 + 6 + 30 fits 70; the third word does not.
        #expect(WordBreaks.lines(widths: [30, 30, 30], followsSpace: [false, true, true], space: 6, lineWidth: 70) == [
            .init(pieces: 0..<2, isTooWide: false), .init(pieces: 2..<3, isTooWide: false),
        ])
        // The parts of a compound sit together without a space: 35 + 35 fits 70 exactly.
        #expect(WordBreaks.lines(widths: [35, 35], followsSpace: [false, false], space: 6, lineWidth: 70) == [
            .init(pieces: 0..<2, isTooWide: false)
        ])
        // A too-wide word in the middle has its own line; the text goes on after it.
        #expect(WordBreaks.lines(widths: [20, 90, 20, 20], followsSpace: [false, true, true, true], space: 5, lineWidth: 50) == [
            .init(pieces: 0..<1, isTooWide: false), .init(pieces: 1..<2, isTooWide: true),
            .init(pieces: 2..<4, isTooWide: false),
        ])
        #expect(WordBreaks.lines(widths: [], followsSpace: [], space: 5, lineWidth: 50) == [])
        // No width at all (a stack asking for the smallest size): every word on its own line.
        #expect(WordBreaks.lines(widths: [20, 20], followsSpace: [false, true], space: 5, lineWidth: 0).count == 2)
    }
}
