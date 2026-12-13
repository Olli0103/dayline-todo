import OpenTodoDesignSystem
import SwiftUI

// Keeping words whole (issue #268): a short word moves to the next line as a whole
// instead of being broken in two ("Wochenen-de", "Tomor-row", "member-ship"). The layouts
// first give a label the room its widest word needs (a symbol above instead of beside it,
// a date below a day name, a count below a project name, docs/design.md "Whole words").
// What is left is ``View/keepsWordsWhole(_:)``.

/// Splits text into the words a line may break between.
enum WholeWords {
    /// The words of `text` (the design system's ``WordBreaks``): the runs between spaces
    /// and line breaks, and a compound split after each of its hyphens.
    static func words(in text: String) -> [String] {
        WordBreaks.words(in: text)
    }
}

/// An invisible line as wide as the widest word of `text` in the environment's font, and
/// no height. Placed in a stack, it keeps the stack at least that wide; in a
/// `ViewThatFits` candidate, it makes the candidate fit only when that word fits.
struct WidestWordProbe: View {
    let text: String

    init(_ text: String) {
        self.text = text
    }

    var body: some View {
        ZStack(alignment: .leading) {
            ForEach(WholeWords.words(in: text), id: \.self) { word in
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

extension View {
    /// Keeps the words of a wrapping text whole: when every word of `text` fits the width
    /// the view gets, it wraps only between words. When a word is wider than that, the
    /// text is shown one or two text sizes smaller if that is enough for the word to fit
    /// ("Mitgliedschaft", "Unteraufgaben" at the largest text size); otherwise it keeps its
    /// size and the system breaks the word, as nothing else can show it whole.
    ///
    /// Apply it inside the text's `.font(_:)`, so the words are measured in that font.
    /// The view takes the full width it is offered, aligned to the leading edge.
    func keepsWordsWhole(_ text: String) -> some View {
        modifier(WholeWordsModifier(text: text))
    }
}

private struct WholeWordsModifier: ViewModifier {
    let text: String

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    /// How many text sizes smaller every word fits; `nil` when a word is too wide even
    /// two sizes smaller.
    @State private var stepsDown: Int? = 0

    func body(content: Content) -> some View {
        content
            .dynamicTypeSize(dynamicTypeSize.smaller(by: stepsDown ?? 0))
            .typesettingLanguage(WholeWords.unhyphenated, isEnabled: stepsDown != nil)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(alignment: .topLeading) {
                // Measured in the original size: the first candidate whose widest word
                // fits the view's width is shown, and says how many sizes smaller it is.
                ViewThatFits(in: .horizontal) {
                    probe(stepsDown: 0)
                    probe(stepsDown: 1)
                    probe(stepsDown: 2)
                    Color.clear
                        .frame(width: 0, height: 0)
                        .onGeometryChange(for: Int?.self) { _ in nil } action: { value in
                            stepsDown = value
                        }
                }
                .accessibilityHidden(true)
            }
    }

    private func probe(stepsDown steps: Int) -> some View {
        WidestWordProbe(text)
            .dynamicTypeSize(dynamicTypeSize.smaller(by: steps))
            .onGeometryChange(for: Int?.self) { _ in steps } action: { stepsDown = $0 }
    }
}

extension WholeWords {
    /// The typesetting language of a text whose words all fit its lines: one without
    /// hyphenation rules, so a line breaks only between words. ("zxx": no linguistic
    /// content.)
    static let unhyphenated = Locale.Language(identifier: "zxx")
}

extension DynamicTypeSize {
    /// The text size `steps` sizes smaller, at least the smallest.
    func smaller(by steps: Int) -> DynamicTypeSize {
        let sizes = DynamicTypeSize.allCases
        guard steps > 0, let index = sizes.firstIndex(of: self) else { return self }
        return sizes[max(sizes.startIndex, index - steps)]
    }
}
