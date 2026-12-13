import OpenTodoDesignSystem
import SwiftUI

/// The inside of a choice tile (the When picker's ``WhenChoiceTile``, the Deadline
/// sheet's tiles): the symbol, the name with the date below it, and a checkmark for the
/// current choice.
///
/// The symbol sits beside the name while every word of the name fits beside it, and
/// above the name otherwise, so the name gets the tile's whole width and keeps its words
/// whole ("Wochenende" in a German two-column tile, "Tomorrow" at the largest text size,
/// issue #268). The checkmark stays at the trailing edge, on the symbol's line.
///
/// The symbol has a column of fixed width, so the names of all tiles start at the same
/// place whatever the symbol's width (design review W-1).
struct ChoiceTileLabel: View {
    let symbol: String
    let tint: AnyShapeStyle
    let title: Text
    /// The name as a string, to measure its words.
    let titleString: String
    let detail: String?
    let detailStyle: AnyShapeStyle
    let isCurrent: Bool

    @ScaledMetric(relativeTo: .body) private var symbolWidth: CGFloat = IconColumn.width

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline, spacing: Spacing.m) {
                symbolView(alignment: .center)
                VStack(alignment: .leading, spacing: 0) {
                    texts
                        .frame(minWidth: 0, idealWidth: 0, maxWidth: .infinity, alignment: .leading)
                    // The candidate fits only when the name's widest word fits here.
                    WidestWordProbe(titleString)
                        .font(.headline)
                }
                checkmark
            }
            VStack(alignment: .leading, spacing: Spacing.s) {
                HStack(alignment: .center, spacing: Spacing.m) {
                    symbolView(alignment: .leading)
                    Spacer(minLength: 0)
                    checkmark
                }
                texts
            }
        }
    }

    /// The symbol in its fixed column: centred beside the name, at the leading edge above
    /// it (so it lines up with the name below).
    private func symbolView(alignment: Alignment) -> some View {
        Image(systemName: symbol)
            .font(.title3)
            .foregroundStyle(tint)
            .frame(width: symbolWidth, alignment: alignment)
    }

    private var texts: some View {
        VStack(alignment: .leading, spacing: Spacing.xxs) {
            title
                .keepsWordsWhole(titleString)
                .font(.headline)
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
            if let detail {
                Text(verbatim: detail)
                    .font(.subheadline)
                    .foregroundStyle(detailStyle)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @ViewBuilder
    private var checkmark: some View {
        if isCurrent {
            Image(systemName: "checkmark")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.accentText)
        }
    }
}

extension View {
    /// A choice tile's padding and background (the When picker's and the Deadline sheet's
    /// tiles): the tertiary fill, or for the current choice the accent at 14 % with a
    /// 1.5 pt accent border (design review W-3), and the popover's keyboard ring. With
    /// `fillsHeight`, the tile takes its grid row's height, so the tiles of a row are equally
    /// tall. With `isCompact` (the When picker's one-line choices, issue #406), the tile is
    /// as low as a touch target allows on iPhone and as a menu row on the Mac.
    func choiceTileBackground(
        isCurrent: Bool, isHighlighted: Bool = false, fillsHeight: Bool = false, isCompact: Bool = false
    ) -> some View {
        self
            .padding(.horizontal, Spacing.m)
            .padding(.vertical, isCompact ? Spacing.s : Spacing.m)
            .frame(
                maxWidth: .infinity, minHeight: isCompact ? ChoiceTileMetrics.compactMinHeight : 52,
                maxHeight: fillsHeight ? CGFloat.infinity : nil,
                alignment: .leading)
            .background(
                isCurrent ? AnyShapeStyle(.accentSubtle) : AnyShapeStyle(.fill.tertiary), in: .rect(cornerRadius: Radius.medium)
            )
            .overlay {
                if isHighlighted {
                    RoundedRectangle(cornerRadius: Radius.medium)
                        .strokeBorder(.tint, lineWidth: 2)
                } else if isCurrent {
                    RoundedRectangle(cornerRadius: Radius.medium)
                        .strokeBorder(.tint, lineWidth: 1.5)
                }
            }
            .contentShape(.rect(cornerRadius: Radius.medium))
    }
}

/// Sizes of the choice tiles.
enum ChoiceTileMetrics {
    /// The least height of a compact tile: a touch target on iPhone, a pointer row on the Mac.
    #if os(macOS)
    static let compactMinHeight: CGFloat = 30
    #else
    static let compactMinHeight: CGFloat = 44
    #endif
}
