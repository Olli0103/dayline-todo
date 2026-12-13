import Testing
@testable import OpenTodoDesignSystem

/// The hyphenation of a chip's value follows the measurement of that very value
/// (issue #399).
@Suite("Chip words fit")
struct ChipWordsFitTests {
    static let long = "Beim Verlassen: Halle Radverkehrskoordinationstreffen"
    static let short = "Beim Verlassen: Bibliothek"

    @Test("A value that was not measured yet is set without hyphenation")
    func unmeasured() {
        #expect(ChipWordsFit.wordsFit(nil, for: Self.short))
    }

    @Test("A measurement counts for its own value only")
    func ownValue() {
        let tooWide = ChipWordsFit(value: Self.long, fits: false)
        #expect(!ChipWordsFit.wordsFit(tooWide, for: Self.long))
        // The place was renamed in place: the old answer is not the new value's.
        #expect(ChipWordsFit.wordsFit(tooWide, for: Self.short))
    }

    @Test("Renamed in place and measured, in either order of the updates")
    func renamedInPlace() {
        // The new value's measurement arrives, a word is still wider than the line
        // ("Verlassen:" at the largest text size): hyphenated, as after reopening.
        var measured: ChipWordsFit? = ChipWordsFit(value: Self.long, fits: false)
        measured = ChipWordsFit(value: Self.short, fits: false)
        #expect(!ChipWordsFit.wordsFit(measured, for: Self.short))
        // Back to the long name and to the short one again: the same answer each time.
        measured = ChipWordsFit(value: Self.long, fits: false)
        #expect(!ChipWordsFit.wordsFit(measured, for: Self.long))
        measured = ChipWordsFit(value: Self.short, fits: false)
        #expect(!ChipWordsFit.wordsFit(measured, for: Self.short))
        // At a size where every word fits, the value stays unhyphenated.
        measured = ChipWordsFit(value: Self.short, fits: true)
        #expect(ChipWordsFit.wordsFit(measured, for: Self.short))
    }
}
