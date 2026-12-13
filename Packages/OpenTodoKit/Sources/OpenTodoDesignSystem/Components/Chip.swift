#if canImport(SwiftUI)
import SwiftUI

/// A property chip, the same in Quick Add and the task detail (issue #318; owner decision
/// of 2026-12-10): a capsule around a control (a button or a menu with a ``ChipLabel``),
/// with an optional × that clears the property.
///
/// - **Tinted, never glass.** A set property fills the capsule with its colour at 14 %
///   opacity; an unset one with the system's tertiary fill. No material and no Liquid
///   Glass: glass stays out of the content layer (docs/design.md "Visual language").
/// - The text stays the primary colour on the light fill, so it keeps 4.5:1 on every
///   accent, in light and dark.
/// - Chips wrap instead of being clipped: lay them out in a wrapping layout.
public struct Chip<Content: View>: View {
    /// The fill's opacity over the tint.
    public static var fillOpacity: Double { AccentSubtle.opacity }

    private let tint: Color?
    private let clear: ChipClear?
    private let content: Content

    /// - Parameters:
    ///   - tint: The property's colour; `nil` for an unset chip (neutral fill).
    ///   - clear: The ×; `nil` for none.
    ///   - content: The control.
    public init(tint: Color?, clear: ChipClear? = nil, @ViewBuilder content: () -> Content) {
        self.tint = tint
        self.clear = clear
        self.content = content()
    }

    public var body: some View {
        HStack(spacing: ChipMetrics.clearSpacing) {
            content
            if let clear {
                ChipClearButton(clear: clear)
                    // The × and its width stop growing with the symbols; the text grows on.
                    .dynamicTypeSize(...ChipMetrics.largestSymbolSize)
            }
        }
        .padding(.leading, ChipMetrics.padding)
        .padding(.trailing, clear == nil ? ChipMetrics.padding : ChipMetrics.clearTrailingPadding)
        .frame(minHeight: ChipMetrics.height)
        .background(fill, in: .capsule)
        .contentShape(.capsule)
    }

    private var fill: AnyShapeStyle {
        if let tint {
            AnyShapeStyle(tint.opacity(Self.fillOpacity))
        } else {
            AnyShapeStyle(.fill.tertiary)
        }
    }
}

/// The × of a chip: at least ``ChipMetrics/clearWidth`` wide (44 pt on iPhone), scaled
/// with the text up to the size the caller caps it to, so at large text sizes it keeps
/// its distance from the value (design review Q-3: at AX5 "Heute×" touched).
private struct ChipClearButton: View {
    let clear: ChipClear

    @ScaledMetric(relativeTo: .caption) private var width: CGFloat = ChipMetrics.clearWidth

    var body: some View {
        Button(action: clear.action) {
            Image(systemName: "xmark")
                .font(.caption.weight(.bold))
                .foregroundStyle(.secondary)
                .frame(minWidth: max(width, ChipMetrics.clearWidth), minHeight: ChipMetrics.height)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(clear.label)
        .accessibilityIdentifier(clear.identifier)
    }
}

/// A chip's ×: what VoiceOver calls it, its identifier and what it does.
public struct ChipClear {
    public let label: Text
    public let identifier: String
    public let action: () -> Void

    public init(label: Text, identifier: String, action: @escaping () -> Void) {
        self.label = label
        self.identifier = identifier
        self.action = action
    }
}

/// A chip's label: a symbol and the text, which wraps rather than being cut. The symbol
/// stops growing at the first accessibility size (``ChipMetrics/largestSymbolSize``).
///
/// An `HStack`, not a `Label`: in a `Form` row (the task detail) a `Label` gets the list's
/// icon column, and its title was squeezed to nothing in a wrapping layout.
public struct ChipLabel<Style: ShapeStyle>: View {
    private let title: Text
    private let symbol: String
    private let symbolStyle: Style

    public init(title: Text, symbol: String, symbolStyle: Style) {
        self.title = title
        self.symbol = symbol
        self.symbolStyle = symbolStyle
    }

    public var body: some View {
        HStack(spacing: Spacing.s) {
            Image(systemName: symbol)
                .chipIconColumn()
                .dynamicTypeSize(...ChipMetrics.largestSymbolSize)
                .foregroundStyle(symbolStyle)
                .accessibilityHidden(true)
            title
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .font(.subheadline.weight(.medium))
        .frame(minHeight: ChipMetrics.height)
        .contentShape(.rect)
    }
}

/// A ``ChipLabel`` whose symbol is a view of the caller's: a person's picture or initials
/// in the Assignee chip (issue #397). The icon takes the symbol's column; VoiceOver skips
/// it, as it skips the symbol.
public struct ChipIconLabel<Icon: View>: View {
    private let title: Text
    private let icon: Icon

    public init(title: Text, @ViewBuilder icon: () -> Icon) {
        self.title = title
        self.icon = icon()
    }

    public var body: some View {
        HStack(spacing: Spacing.s) {
            icon
                .chipIconColumn()
                .accessibilityHidden(true)
            title
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .font(.subheadline.weight(.medium))
        .frame(minHeight: ChipMetrics.height)
        .contentShape(.rect)
    }
}

/// A ``ChipLabel`` for a value shown as it is (a label's name, a place, a date), which
/// keeps the value's words whole (issue #341): the text wraps only between words while
/// every word fits a line ("Beim / Verlassen:", not "Beim Ver- / lassen:" at the largest
/// text size). When a word is wider than the line ("Fitnessstudio"), the system
/// hyphenates it as in a ``ChipLabel``: without hyphenation the word would be cut
/// without a hyphen.
///
/// The text is a verbatim one of the string: a localized `Text` keeps its language's
/// hyphenation whatever is set on it (docs/design.md "Whole words").
///
/// A view of its own: with this in ``ChipLabel``, Quick Add's menu chips drew their
/// symbols and text differently at the largest text size.
public struct WholeWordsChipLabel<Style: ShapeStyle>: View {
    private let value: String
    private let symbol: String
    private let symbolStyle: Style

    /// What the probe last measured, and for which value. The text starts without
    /// hyphenation, so its lines break between words and a word wider than the line fills
    /// the line; the text is then as wide as its widest line. The probe behind it is as
    /// wide as the widest word: when that is wider than the text, a word did not fit, and
    /// the text gets the system's hyphenation back.
    @State private var measured: ChipWordsFit?

    /// Whether every word of the value shown fits the text's width. A measurement of
    /// another value does not count: a value that changes in place (a place renamed on
    /// another device) starts without hyphenation and is measured anew, like a fresh
    /// label, in whatever order the updates arrive (issue #399).
    private var wordsFit: Bool { ChipWordsFit.wordsFit(measured, for: value) }

    public init(value: String, symbol: String, symbolStyle: Style) {
        self.value = value
        self.symbol = symbol
        self.symbolStyle = symbolStyle
    }

    public var body: some View {
        HStack(spacing: 6) {
            Image(systemName: symbol)
                .dynamicTypeSize(...ChipMetrics.largestSymbolSize)
                .foregroundStyle(symbolStyle)
                .accessibilityHidden(true)
            Text(verbatim: value)
                .typesettingLanguage(Locale.Language(identifier: "zxx"), isEnabled: wordsFit)
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
                .background(alignment: .topLeading) { probe }
        }
        .font(.subheadline.weight(.medium))
        .frame(minHeight: ChipMetrics.height)
        .contentShape(.rect)
    }

    private var probe: some View {
        // Locals, so the measuring closures capture a string and not the view.
        let value = value
        return ViewThatFits(in: .horizontal) {
            WidestChipWord(words: WordBreaks.words(in: value))
                .onGeometryChange(for: ChipWordsFit.self) { _ in
                    ChipWordsFit(value: value, fits: true)
                } action: {
                    measured = $0
                }
            Color.clear
                .frame(width: 0, height: 0)
                .onGeometryChange(for: ChipWordsFit.self) { _ in
                    ChipWordsFit(value: value, fits: false)
                } action: {
                    measured = $0
                }
        }
        // Room for rounding: a word exactly as wide as the text fits.
        .padding(.horizontal, -0.5)
        .accessibilityHidden(true)
        // A probe of its own for every value, so each value reports its measurement even
        // where the new text is exactly as wide as the old one.
        .id(value)
    }
}

/// An invisible line as wide as the widest of `words` in the environment's font, and no
/// height.
private struct WidestChipWord: View {
    let words: [String]

    var body: some View {
        ZStack(alignment: .leading) {
            ForEach(words, id: \.self) { word in
                Text(verbatim: word)
                    .lineLimit(1)
                    .fixedSize()
            }
        }
        .frame(height: 0, alignment: .top)
        .hidden()
    }
}

/// The size of the chips and their × (docs/design.md, "Quick Add"): 44 pt touch targets
/// on iPhone, Mac-sized controls (about 28 pt, like a regular bordered button) on the Mac
/// (issue #191). All are minimums, so larger text still grows them.
public enum ChipMetrics {
    /// The largest text size the chip's symbol and × follow; the text itself grows on. At
    /// AX5 a full-size symbol took the room a word needed, and a chip hyphenated a word
    /// that fits the line ("Wieder-holen", "Biblio-thek") or wrapped "Wed 18:00".
    public static let largestSymbolSize = DynamicTypeSize.accessibility1

    /// The room between a chip's value and its ×.
    public static let clearSpacing: CGFloat = Spacing.xs

    #if os(macOS)
    public static let height: CGFloat = 28
    /// The ×'s width at the default text size; it scales up to ``largestSymbolSize``.
    public static let clearWidth: CGFloat = 28
    /// Between the × and the chip's end.
    public static let clearTrailingPadding: CGFloat = Spacing.xxs
    public static let padding: CGFloat = Spacing.s
    #else
    public static let height: CGFloat = 44
    /// The ×'s width at the default text size, the minimum touch target; it scales up to
    /// ``largestSymbolSize`` (design review Q-3).
    public static let clearWidth: CGFloat = 44
    /// Between the × and the chip's end: none, the ×'s own width gives the room.
    public static let clearTrailingPadding: CGFloat = 0
    public static let padding: CGFloat = Spacing.m
    #endif
}
#endif
