import Foundation

/// Where a line of text may break without breaking a word (issue #268). Pure, so the
/// rule is tested on Linux; ``ChipLabel`` and the app's `keepsWordsWhole(_:)` measure
/// these words.
public enum WordBreaks {
    /// The words of `text`: the runs between spaces and line breaks, and a compound split
    /// after each of its hyphens, where a line may also break ("OpenTodo-Server." is
    /// "OpenTodo-" and "Server.", issue #196). Each word once, in order.
    public static func words(in text: String) -> [String] {
        var seen = Set<Substring>()
        return text.split(whereSeparator: \.isWhitespace)
            .flatMap(splitAfterHyphens)
            .filter { seen.insert($0).inserted }
            .map(String.init)
    }

    /// A word of a text laid out word by word (``pieces(in:)``).
    public struct Piece: Hashable, Sendable {
        public var text: String
        /// `true` when a space separates the piece from the one before it; `false` for the
        /// first piece and for the part of a compound after its hyphen.
        public var followsSpace: Bool

        public init(text: String, followsSpace: Bool) {
            self.text = text
            self.followsSpace = followsSpace
        }
    }

    /// Every word of `text` in order, repeated ones included (unlike ``words(in:)``), with
    /// whether a space comes before it. Runs of spaces and line breaks count as one space.
    public static func pieces(in text: String) -> [Piece] {
        text.split(whereSeparator: \.isWhitespace).enumerated().flatMap { index, word in
            splitAfterHyphens(word).enumerated().map { part, piece in
                Piece(text: String(piece), followsSpace: part == 0 && index > 0)
            }
        }
    }

    /// One line of a text laid out word by word (``lines(widths:followsSpace:space:lineWidth:)``).
    public struct Line: Hashable, Sendable {
        /// The pieces on the line, as indices into the measured widths.
        public var pieces: Range<Int>
        /// `true` for a single piece wider than the line: the only kind of word that may be
        /// broken (issue #421). It has the line to itself.
        public var isTooWide: Bool

        public init(pieces: Range<Int>, isTooWide: Bool) {
            self.pieces = pieces
            self.isTooWide = isTooWide
        }
    }

    /// Breaks pieces of the given widths into lines of `lineWidth`, only between pieces: a
    /// piece that fits a line is never split, it moves to the next line whole. A piece wider
    /// than the line gets lines of its own (``Line/isTooWide``), where the caller lets the
    /// system break it.
    /// - Parameters:
    ///   - widths: each piece's width on one line.
    ///   - followsSpace: for each piece, whether a space comes before it (``Piece/followsSpace``).
    ///   - space: the width of a space.
    public static func lines(widths: [Double], followsSpace: [Bool], space: Double, lineWidth: Double) -> [Line] {
        var lines: [Line] = []
        var start = 0
        var used = 0.0
        for index in widths.indices {
            let width = widths[index]
            let gap = index > start && index < followsSpace.count && followsSpace[index] ? space : 0
            if index > start, used + gap + width <= lineWidth {
                used += gap + width
                continue
            }
            if index > start {
                lines.append(Line(pieces: start..<index, isTooWide: false))
            }
            if width > lineWidth {
                lines.append(Line(pieces: index..<(index + 1), isTooWide: true))
                start = index + 1
                used = 0
            } else {
                start = index
                used = width
            }
        }
        if start < widths.count {
            lines.append(Line(pieces: start..<widths.count, isTooWide: false))
        }
        return lines
    }

    /// `word` cut after every hyphen that has a letter on both sides.
    private static func splitAfterHyphens(_ word: Substring) -> [Substring] {
        var parts: [Substring] = []
        var start = word.startIndex
        var index = word.startIndex
        while index < word.endIndex {
            let next = word.index(after: index)
            if word[index] == "-", index > start, next < word.endIndex, word[next].isLetter {
                parts.append(word[start..<next])
                start = next
            }
            index = next
        }
        parts.append(word[start..<word.endIndex])
        return parts
    }
}
