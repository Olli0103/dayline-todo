import OpenTodoDesignSystem
import SwiftUI

// Keeping words whole on the Watch (issue #371): a word that fits a line moves to the next
// line as a whole instead of being hyphenated ("Ein-gang", "dei-nem", "Klemp-ner"), as on
// iPhone and Mac (issue #268). The iPhone's `keepsWordsWhole(_:)` measures, stores the
// result and lays out again; here the choice is made within one layout pass
// (`ViewThatFits` and a `Layout`), so it also holds in the Watch snapshot tests, which draw
// with `ImageRenderer`.
//
// Only a word wider than the line may be broken (issue #421). Hyphenation is a setting of
// the whole text, so with it on for "hinzufügen", which is wider than the button's line at
// 41 mm and AX3, the system also broke "Eingang", which fits. A text with such a word is
// therefore laid out word by word (`WatchWordFlow`): the words that fit sit on their lines
// whole, and only the too-wide word is a text of its own that the system hyphenates.

extension View {
    /// Keeps the words of a wrapping text whole: when every word of `text` fits the width
    /// the view gets, its lines break only between words. When a word is wider than that,
    /// the system breaks that word with a hyphen, on lines of its own, and the other words
    /// stay whole (issue #421).
    ///
    /// Apply it to a plain `Text(verbatim: text)`, inside the text's `.font(_:)`, so the
    /// words are measured in that font. Styling goes after it (`.font`, `.strikethrough`,
    /// `.foregroundStyle` as view modifiers): the text with a too-wide word is drawn from
    /// `text`, not from the view this is applied to.
    func watchKeepsWordsWhole(_ text: String) -> some View {
        modifier(WatchWholeWordsModifier(text: text))
    }
}

/// A localized text that keeps its words whole (``View/watchKeepsWordsWhole(_:)``).
struct WatchText: View {
    private let resource: LocalizedStringResource

    @Environment(\.locale) private var locale

    init(_ resource: LocalizedStringResource) {
        self.resource = resource
    }

    var body: some View {
        let string = resolved
        Text(verbatim: string)
            .watchKeepsWordsWhole(string)
    }

    /// The text in the environment's locale, as `Text` would show it.
    private var resolved: String { resource.watchString(in: locale) }
}

extension LocalizedStringResource {
    /// The text in `locale`, as a `Text` in an environment with that locale would show it.
    fileprivate func watchString(in locale: Locale) -> String {
        var resource = self
        resource.locale = locale
        return String(localized: resource)
    }
}

/// The label of a Watch button: a symbol and a title that keeps its words whole.
///
/// At the accessibility text sizes a title that does not fit on one line beside the symbol
/// gets the button's whole width: the symbol moves above it, as on the iPhone
/// (docs/design.md "Whole words"; owner decision on issue #421). "Zum Eingang hinzufügen"
/// then reads "Zum Eingang / hinzufügen" at 41 mm and AX3, without a hyphen. A title that
/// fits on one line stays beside its symbol, and below the accessibility sizes the label
/// is a ``WatchLabel``. A word wider than even the whole width is still the only one
/// hyphenated (``View/watchKeepsWordsWhole(_:)``).
struct WatchButtonLabel: View {
    private let title: LocalizedStringResource
    private let systemImage: String

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.locale) private var locale

    init(_ title: LocalizedStringResource, systemImage: String) {
        self.title = title
        self.systemImage = systemImage
    }

    var body: some View {
        if dynamicTypeSize.isAccessibilitySize {
            let string = title.watchString(in: locale)
            ViewThatFits(in: .horizontal) {
                // Fits only when the whole title fits on one line beside the symbol.
                Label {
                    Text(verbatim: string)
                        .lineLimit(1)
                } icon: {
                    Image(systemName: systemImage)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Image(systemName: systemImage)
                        .accessibilityHidden(true)
                    Text(verbatim: string)
                        .watchKeepsWordsWhole(string)
                }
            }
        } else {
            WatchLabel(title, systemImage: systemImage)
        }
    }
}

extension View {
    /// The border of a Watch button with a ``WatchButtonLabel``: at the accessibility text
    /// sizes a rounded rectangle instead of the capsule, whose round corners a label of
    /// several lines runs into and out of (issue #371).
    func watchButtonBorder() -> some View {
        modifier(WatchButtonBorder())
    }
}

private struct WatchButtonBorder: ViewModifier {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    func body(content: Content) -> some View {
        content.buttonBorderShape(dynamicTypeSize.isAccessibilitySize ? .roundedRectangle : .automatic)
    }
}

/// A label whose localized title keeps its words whole.
struct WatchLabel: View {
    private let title: LocalizedStringResource
    private let systemImage: String

    init(_ title: LocalizedStringResource, systemImage: String) {
        self.title = title
        self.systemImage = systemImage
    }

    var body: some View {
        Label {
            WatchText(title)
        } icon: {
            Image(systemName: systemImage)
        }
    }
}

private struct WatchWholeWordsModifier: ViewModifier {
    let text: String

    func body(content: Content) -> some View {
        ViewThatFits(in: .horizontal) {
            // Fits only when the widest word fits the width on offer.
            WidestWordFit {
                content.typesettingLanguage(WatchWholeWords.unhyphenated)
                WatchWidestWordProbe(text: text)
            }
            // A word is wider than the line: word by word, so only that word is broken.
            WatchWordFlow(text: text)
        }
    }
}

/// `text` laid out word by word in the environment's font, for a text with a word wider
/// than its line (issue #421): words that fit a line are never broken, and a word wider
/// than the line gets lines of its own, where the system hyphenates it in the
/// environment's language. One element for VoiceOver, with the whole text.
private struct WatchWordFlow: View {
    let text: String

    var body: some View {
        let pieces = WordBreaks.pieces(in: text)
        WordFlowLayout(followsSpace: pieces.map(\.followsSpace)) {
            ForEach(Array(pieces.enumerated()), id: \.offset) { _, piece in
                Text(verbatim: piece.text)
            }
            // Two probes, placed out of sight: their widths differ by one space.
            Text(verbatim: "x x")
                .lineLimit(1)
                .fixedSize()
                .hidden()
            Text(verbatim: "xx")
                .lineLimit(1)
                .fixedSize()
                .hidden()
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: text))
    }
}

/// Places words on lines (``WordBreaks/lines(widths:followsSpace:space:lineWidth:)``). Its
/// subviews are one text per word, then the two probes whose widths differ by a space.
private struct WordFlowLayout: Layout {
    /// For each word, whether a space comes before it.
    let followsSpace: [Bool]

    private struct Row {
        var pieces: Range<Int>
        var isTooWide: Bool
        var size: CGSize
    }

    private struct Arrangement {
        var rows: [Row] = []
        var widths: [CGFloat] = []
        var space: CGFloat = 0
        var size: CGSize = .zero
    }

    private func arrangement(width: CGFloat?, subviews all: Subviews) -> Arrangement {
        // Indexed from zero: the subviews collection need not start at index 0.
        let subviews = Array(all)
        let count = subviews.count - 2
        guard count > 0, count == followsSpace.count else { return Arrangement() }
        let ideal = (0..<count).map { subviews[$0].sizeThatFits(.unspecified) }
        let space = max(
            0, subviews[count].sizeThatFits(.unspecified).width - subviews[count + 1].sizeThatFits(.unspecified).width)
        let lineWidth = width ?? .infinity
        let lines = WordBreaks.lines(
            widths: ideal.map { Double($0.width) }, followsSpace: followsSpace, space: Double(space),
            lineWidth: Double(lineWidth))
        var result = Arrangement(widths: ideal.map(\.width), space: space)
        for line in lines {
            let size: CGSize
            if line.isTooWide {
                // The word wraps within the line's width, hyphenated by the system.
                size = subviews[line.pieces.lowerBound].sizeThatFits(ProposedViewSize(width: lineWidth, height: nil))
            } else {
                var lineSize = CGSize.zero
                for index in line.pieces {
                    if index > line.pieces.lowerBound, followsSpace[index] { lineSize.width += space }
                    lineSize.width += ideal[index].width
                    lineSize.height = max(lineSize.height, ideal[index].height)
                }
                size = lineSize
            }
            result.rows.append(Row(pieces: line.pieces, isTooWide: line.isTooWide, size: size))
            result.size.width = max(result.size.width, size.width)
            result.size.height += size.height
        }
        return result
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        arrangement(width: proposal.width, subviews: subviews).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews all: Subviews, cache: inout ()) {
        // Indexed from zero: the subviews collection need not start at index 0, and slicing
        // it by a range traps there (Watch snapshot crash in CI).
        let subviews = Array(all)
        let count = subviews.count - 2
        guard count >= 0 else { return }
        for probe in subviews[count...] {
            probe.place(at: bounds.origin, anchor: .topLeading, proposal: .unspecified)
        }
        let arrangement = arrangement(width: bounds.width, subviews: all)
        var y = bounds.minY
        for row in arrangement.rows {
            if row.isTooWide {
                subviews[row.pieces.lowerBound].place(
                    at: CGPoint(x: bounds.minX, y: y), anchor: .topLeading,
                    proposal: ProposedViewSize(width: bounds.width, height: row.size.height))
            } else {
                var x = bounds.minX
                for index in row.pieces {
                    if index > row.pieces.lowerBound, followsSpace[index] { x += arrangement.space }
                    subviews[index].place(at: CGPoint(x: x, y: y), anchor: .topLeading, proposal: .unspecified)
                    x += arrangement.widths[index]
                }
            }
            y += row.size.height
        }
    }
}

enum WatchWholeWords {
    /// A typesetting language without hyphenation rules, so a line breaks only between
    /// words ("zxx": no linguistic content). The same as the iPhone's.
    static let unhyphenated = Locale.Language(identifier: "zxx")
}

/// An invisible line as wide as the widest word of `text` in the environment's font.
private struct WatchWidestWordProbe: View {
    let text: String

    var body: some View {
        ZStack(alignment: .leading) {
            ForEach(WordBreaks.words(in: text), id: \.self) { word in
                Text(verbatim: word)
                    .lineLimit(1)
                    .fixedSize()
            }
        }
        .frame(height: 0, alignment: .top)
        .hidden()
        .accessibilityHidden(true)
    }
}

/// Lays out its first subview, the text, as if it were alone, but reports the width of its
/// second subview, the widest word, as its ideal width. `ViewThatFits` compares the ideal
/// width with the width on offer, so this candidate is chosen exactly when the widest word
/// fits; a wrapping text's own ideal width is that of its one-line form and would never fit.
private struct WidestWordFit: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard subviews.count == 2 else { return .zero }
        guard proposal.width != nil else {
            let widest = subviews[1].sizeThatFits(.unspecified).width
            let text = subviews[0].sizeThatFits(ProposedViewSize(width: widest, height: proposal.height))
            return CGSize(width: widest, height: text.height)
        }
        return subviews[0].sizeThatFits(proposal)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count == 2 else { return }
        subviews[0].place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
        subviews[1].place(at: bounds.origin, proposal: .unspecified)
    }
}
