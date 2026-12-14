#if canImport(SwiftUI)
import OpenTodoModel
import SwiftUI

/// Whether a local change has reached the server, in words and with a symbol, for
/// every ``SyncState``: "Synced", "Waiting to sync", "Saved on Watch", "Sent to iPhone",
/// "Not synced" for a failed change and "Change refused" for a refused one. Colour only
/// adds to the text.
///
/// A failed change also shows why (the error headline) and, when `onRetry` is given,
/// a Retry button (docs/design.md "Write failed"). Retry sits under the text, in the text
/// column, so it is at the same place in every row (design review E-2); the symbol has a
/// column of fixed width, so the text starts at the same place for every state (E-3).
/// At accessibility text sizes the symbol stands above the text instead, which then has
/// the whole width and doesn't wrap short labels.
/// A refused change shows why and, when `onKeepServerVersion` is given, "Keep Server's
/// Version…" (issue #299), which opens what was refused; it sits under the text too.
///
/// Contrast (issue #54): every status text keeps at least 4.5:1 in light and dark
/// mode, with and without Increase Contrast. The label of an unsent or synced change
/// uses the primary label colour (the system's secondary one is only 3.4:1 on white); a
/// problem uses ``StatusTint`` (``StatusRole/attention``) for the label, and the reason
/// is in the secondary text token (``SecondaryText``), quieter than the label. The symbol
/// carries the tone colour. In a selected task row the problem colour gives way to the
/// selected-row foreground (``RowTint``).
public struct SyncStatusBadge: View {
    private let state: SyncState
    private let onRetry: (() -> Void)?
    private let onKeepServerVersion: (() -> Void)?

    @Environment(\.locale) private var locale
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    /// The symbol's column, as wide as the widest status symbol at this text size.
    @ScaledMetric(relativeTo: .footnote) private var symbolWidth: CGFloat = IconColumn.smallWidth

    public init(state: SyncState, onRetry: (() -> Void)? = nil, onKeepServerVersion: (() -> Void)? = nil) {
        self.state = state
        self.onRetry = onRetry
        self.onKeepServerVersion = onKeepServerVersion
    }

    public var body: some View {
        let presentation = SyncStatusPresentation(state, locale: locale)
        // At accessibility sizes the symbol stands above the text, so the text has the
        // whole width and "Saved on Watch" or "Change refused" stays on one line.
        let isStacked = dynamicTypeSize.isAccessibilitySize
        let layout = isStacked
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: Spacing.xxs))
            : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: Spacing.xs))
        layout {
            Image(systemName: presentation.symbolName)
                .foregroundStyle(Self.symbolStyle(for: presentation.tone))
                .frame(width: isStacked ? nil : symbolWidth)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: Spacing.s) {
                VStack(alignment: .leading, spacing: Spacing.xxs) {
                    Text(verbatim: presentation.label)
                        .fontWeight(presentation.tone == .problem ? .semibold : nil)
                        .foregroundStyle(Self.labelStyle(for: presentation.tone))
                    if let detail = presentation.detail {
                        Text(verbatim: detail)
                            .foregroundStyle(.secondaryText)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text(verbatim: presentation.accessibilityLabel))

                if presentation.canRetry, let onRetry {
                    Button(ErrorAction.retry.title(locale: locale), action: onRetry)
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                }
                if presentation.canKeepServerVersion, let onKeepServerVersion {
                    Button(RefusedChangePresentation.actionTitle(locale: locale), action: onKeepServerVersion)
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .accessibilityIdentifier("keep-server-version-button")
                }
            }
        }
        .taskRowFont(.footnote)
        .typesettingLanguage(locale.language)
    }

    /// The label's colour: at least 4.5:1 in every mode.
    static func labelStyle(for tone: SyncStatusPresentation.Tone) -> AnyShapeStyle {
        switch tone {
        case .neutral, .pending: AnyShapeStyle(.primary)
        case .problem: AnyShapeStyle(RowTint(.attention))
        }
    }

    /// The symbol's colour. The symbol repeats the text, so the quieter secondary
    /// colour is enough for neutral and pending states.
    static func symbolStyle(for tone: SyncStatusPresentation.Tone) -> AnyShapeStyle {
        switch tone {
        case .neutral, .pending: AnyShapeStyle(DesignColor.symbolNeutral)
        case .problem: AnyShapeStyle(RowTint(.attention))
        }
    }
}
#endif
