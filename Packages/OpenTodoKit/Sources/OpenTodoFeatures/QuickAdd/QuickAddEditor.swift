import Foundation

/// When Quick Add asks for the title's focus again (issue #191).
///
/// Quick Add focuses its title when it appears and, because some presentations drop
/// that first request, again a few times while the title isn't focused yet. On macOS
/// `@FocusState` may never report focus for a `TextEditor` in a popover, and making its
/// text view first responder again puts the insertion point at the start: typing `R`,
/// then `ep` gave `epR`. So the retries stop for good once focus was seen or the user
/// typed, whatever focus reports after that.
public struct QuickAddTitleFocus: Hashable, Sendable {
    /// How often focus is asked for again at most, after the first request.
    public static let retries = 6
    /// The pause before each retry.
    public static let retryInterval: Duration = .milliseconds(300)

    /// `true` once focus was seen or the user typed: no more retries.
    public private(set) var isSettled = false

    public init() {}

    /// The title reported focus.
    public mutating func focusSeen() {
        isSettled = true
    }

    /// The user changed the title (a keystroke, a paste).
    public mutating func userTyped() {
        isSettled = true
    }

    /// Whether a retry should ask for focus now. `isFocused` is what the title reports;
    /// `isShowingOtherUI` is `true` while a dialog or picker of Quick Add's own has the
    /// focus on purpose. A focused title settles the retries.
    public mutating func shouldRetry(isFocused: Bool, isShowingOtherUI: Bool) -> Bool {
        if isFocused { focusSeen() }
        return !isSettled && !isShowingOtherUI
    }
}

/// What Quick Add's title editor shows: the characters of the line and which of them
/// are highlighted as recognised words (issue #191).
///
/// The editor's own `AttributedString` can't be compared with the wanted one: on macOS
/// the text view adds its typing attributes (font, colour) to what the user types, so
/// the two differ although the same characters are highlighted, and replacing the text
/// loses the insertion point. This compares only what Quick Add sets.
public struct QuickAddEditorText: Hashable, Sendable {
    /// The characters.
    public var line: String
    /// The highlighted characters, counted in `Character`s: sorted, inside `line`, and
    /// with touching or overlapping ranges merged, so that runs of one colour read from
    /// the editor compare equal to the tokens that set them.
    public private(set) var highlights: [Range<Int>]

    public init(line: String, highlights: [Range<Int>]) {
        self.line = line
        self.highlights = Self.normalized(highlights, count: line.count)
    }

    /// The line with the words of `tokens` highlighted. Tokens outside the line are
    /// left out.
    public init(line: String, tokens: [QuickAddToken]) {
        self.init(line: line, highlights: tokens.map(\.range))
    }

    /// Whether the editor showing `shown` has to be given this text: when the characters
    /// or the highlighted ranges differ. Other attributes don't count.
    public func needsUpdate(from shown: QuickAddEditorText) -> Bool {
        self != shown
    }

    /// Where the insertion point goes when the editor's text changes from `old` to
    /// `new`, both counted in `Character`s: text before the change keeps its offset,
    /// text after it keeps its distance from the end, and an insertion point inside the
    /// changed part goes to the end of the new part. A line that was empty (a restored
    /// draft) puts it at the end.
    public static func caret(_ caret: Int, from old: String, to new: String) -> Int {
        let oldCharacters = Array(old)
        let newCharacters = Array(new)
        guard !oldCharacters.isEmpty else { return newCharacters.count }
        let caret = min(max(caret, 0), oldCharacters.count)
        let shorter = min(oldCharacters.count, newCharacters.count)
        var prefix = 0
        while prefix < shorter, oldCharacters[prefix] == newCharacters[prefix] { prefix += 1 }
        var suffix = 0
        while suffix < shorter - prefix,
            oldCharacters[oldCharacters.count - 1 - suffix] == newCharacters[newCharacters.count - 1 - suffix]
        {
            suffix += 1
        }
        if caret <= prefix { return caret }
        let fromEnd = oldCharacters.count - caret
        if fromEnd <= suffix { return newCharacters.count - fromEnd }
        return newCharacters.count - suffix
    }

    private static func normalized(_ ranges: [Range<Int>], count: Int) -> [Range<Int>] {
        var merged: [Range<Int>] = []
        for range in ranges.sorted(by: { $0.lowerBound < $1.lowerBound }) {
            guard range.lowerBound >= 0, range.upperBound <= count, !range.isEmpty else { continue }
            if let last = merged.last, range.lowerBound <= last.upperBound {
                merged[merged.count - 1] = last.lowerBound..<max(last.upperBound, range.upperBound)
            } else {
                merged.append(range)
            }
        }
        return merged
    }
}
