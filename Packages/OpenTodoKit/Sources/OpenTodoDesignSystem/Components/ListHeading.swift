#if canImport(SwiftUI)
import SwiftUI

/// A group heading in a task list (Overdue, Today, a day in Upcoming): headline,
/// semibold, title case, primary colour (docs/ux-concept.md §4.1). The detail (a day's
/// date) follows the title on its line; when the two don't fit on one line, the detail
/// moves below the title, so the title keeps the whole width and its words stay whole
/// ("Tomorrow" at the largest text size, issue #268).
public struct ListHeading<Action: View>: View {
    private let title: Text
    private let detail: Text?
    /// An SF Symbol before the title; decorative, the title says it.
    private let symbol: String?
    private let action: Action

    public init(
        _ title: Text, detail: Text? = nil, symbol: String? = nil, @ViewBuilder action: () -> Action
    ) {
        self.title = title
        self.detail = detail
        self.symbol = symbol
        self.action = action()
    }

    public init(_ title: Text, detail: Text? = nil, symbol: String? = nil) where Action == EmptyView {
        self.init(title, detail: detail, symbol: symbol) { EmptyView() }
    }

    public var body: some View {
        Group {
            if Action.self == EmptyView.self {
                heading
            } else {
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .firstTextBaseline, spacing: Spacing.s) {
                        heading
                        Spacer(minLength: Spacing.s)
                        action.foregroundStyle(.accentText)
                    }
                    VStack(alignment: .leading, spacing: Spacing.xs) {
                        heading
                        action.foregroundStyle(.accentText)
                    }
                }
                .accessibilityElement(children: .contain)
            }
        }
        .textCase(nil)
    }

    private var heading: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline, spacing: Spacing.s) {
                symbolView
                titleView
                detailView
            }
            VStack(alignment: .leading, spacing: Spacing.xxs) {
                HStack(alignment: .firstTextBaseline, spacing: Spacing.s) {
                    symbolView
                    titleView
                }
                detailView
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }

    @ViewBuilder
    private var symbolView: some View {
        if let symbol {
            Image(systemName: symbol)
                .font(.headline)
                .foregroundStyle(.indigo)
                .accessibilityHidden(true)
        }
    }

    private var titleView: some View {
        title
            .font(.headline)
            .foregroundStyle(DesignColor.headingText)
    }

    @ViewBuilder
    private var detailView: some View {
        if let detail {
            detail
                .font(.subheadline)
                .foregroundStyle(.secondaryText)
        }
    }
}
#endif
