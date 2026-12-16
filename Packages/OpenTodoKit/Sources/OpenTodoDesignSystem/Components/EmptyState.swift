#if canImport(SwiftUI)
import SwiftUI

/// The empty Today and Inbox states (docs/design.md "States every screen must
/// handle"; art direction docs/ux-concept.md §4.6): one large SF Symbol in the accent
/// colour on a soft disc of it, a rounded title, one sentence, and one secondary Add
/// task action. No illustrations, no third-party art.
///
/// - The symbol is hierarchical and decorative (VoiceOver skips it); the title is a
///   heading and says what the symbol shows.
/// - The accent is the environment's tint: Iris by default, the user's accent once
///   they pick one (docs/ux-concept.md §4.3). Not a status colour.
/// - Content sits on the screen's background: no glass, no card.
/// - When it doesn't fit the height (largest text sizes, a short window) it scrolls,
///   so the action stays reachable.
///
/// Only for lists that are really empty. While there is no cached data (offline
/// without cache, first load) the screen shows sign-in, retry or placeholders
/// instead, never a misleading empty Inbox.
public struct EmptyState: View {
    public typealias Kind = EmptyStateKind

    /// The opacity of the accent disc behind the symbol (docs/ux-concept.md §4.6:
    /// "a soft Iris disc (10 % opacity)"). A tint over the opaque screen background,
    /// not a translucent material.
    static let discOpacity = 0.10

    private let kind: Kind
    private let onAddTask: (() -> Void)?

    @Environment(\.dayFinished) private var finished
    @Environment(\.inboxEmptied) private var emptied
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var trayImpulse = 0
    @Environment(\.locale) private var locale
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    /// The disc grows with Dynamic Type, like the title next to it.
    @ScaledMetric(relativeTo: .largeTitle) private var discSize: CGFloat = 112

    /// - Parameters:
    ///   - kind: Which list is empty.
    ///   - onAddTask: Starts capture in this list's context. `nil` hides the button
    ///     (for example on the Watch, where "+" lives in the toolbar).
    public init(_ kind: Kind, onAddTask: (() -> Void)? = nil) {
        self.kind = kind
        self.onAddTask = onAddTask
    }

    public var body: some View {
        let presentation = EmptyStatePresentation(kind, locale: locale)
        ViewThatFits(in: .vertical) {
            content(presentation)
            ScrollView {
                content(presentation)
            }
        }
    }

    private func content(_ presentation: EmptyStatePresentation) -> some View {
        // At the largest text sizes the disc stops growing at 1.5 times its size, so
        // title and action keep the room.
        let disc = min(discSize, 168)
        return VStack(spacing: Spacing.l) {
            if kind == .today && finished {
                DaySun()
            } else {
                Image(systemName: presentation.symbolName)
                    .symbolEffect(.wiggle, value: trayImpulse)
                    .onChange(of: emptied, initial: true) { _, active in
                        if kind == .inbox && active && !reduced { trayImpulse += 1 }
                    }
                    .font(.system(size: disc * 0.42, weight: .light))
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(.accentText)
                    .frame(width: disc, height: disc)
                    .background(.tint.opacity(Self.discOpacity), in: .circle)
                    .accessibilityHidden(true)
            }

            VStack(spacing: Spacing.s) {
                Text(
                    verbatim: kind == .today && finished
                        ? Localizer(locale: locale)(.finishedToday)
                        : presentation.title
                )
                .font(.title2.weight(.semibold))
                .fontDesign(.rounded)
                .accessibilityAddTraits(.isHeader)
                if kind != .today || !finished {
                    Text(verbatim: presentation.message)
                        .font(.body)
                        .foregroundStyle(.secondaryText)
                }
            }
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)

            if let onAddTask {
                addButton(presentation, action: onAddTask)
            }
        }
        .animation(.easeInOut(duration: 0.18), value: finished)
        .typesettingLanguage(locale.language)
        // 32 pt (docs/ux-concept.md §4.2); half at accessibility sizes, where the
        // width is needed for the text.
        .padding(isAccessibilitySize ? Spacing.l : Spacing.xxl)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var isAccessibilitySize: Bool { dynamicTypeSize.isAccessibilitySize }

    /// "+ Add task" in a capsule. At accessibility sizes the button spans the width
    /// and drops the symbol, so the title breaks between words, never inside one
    /// ("Aufgabe hinzufügen").
    @ViewBuilder
    private func addButton(_ presentation: EmptyStatePresentation, action: @escaping () -> Void) -> some View {
        let button = Button(action: action) {
            if isAccessibilitySize {
                Text(verbatim: presentation.actionTitle)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity)
            } else {
                Label {
                    Text(verbatim: presentation.actionTitle)
                } icon: {
                    Image(systemName: "plus")
                }
                .padding(.horizontal, Spacing.s)
            }
        }
        .buttonStyle(.bordered)
        .controlSize(.large)
        .padding(.top, Spacing.s)
        .accessibilityIdentifier("empty-state-add-task")

        if isAccessibilitySize {
            button.buttonBorderShape(.roundedRectangle)
        } else {
            button
        }
    }
}
#endif
