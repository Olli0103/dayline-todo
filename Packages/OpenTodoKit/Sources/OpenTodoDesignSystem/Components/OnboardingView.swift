import Foundation

#if canImport(SwiftUI) && !os(watchOS)
import OpenTodoModel
import SwiftUI

/// The first-run onboarding (issue #193, docs/design.md "Onboarding"): its pages in a
/// system navigation stack, so pages are pushed with the system's transition (a
/// cross-fade with Reduce Motion) and the system's back button. The same view on iPhone,
/// iPhone Duo and in the Mac window; the app passes the path and the actions from
/// `OnboardingModel`. Not built for watchOS: the Watch shows no onboarding.
public struct OnboardingFlowView: View {
    @Binding private var path: [OnboardingPage]
    private let actions: (OnboardingPage) -> [OnboardingAction]
    private let canClose: Bool
    private let privacyPolicy: URL?
    private let perform: (OnboardingAction) -> Void
    private let onClose: () -> Void

    /// - Parameters:
    ///   - path: The pages pushed after the welcome page.
    ///   - actions: The buttons of a page, primary first.
    ///   - canClose: Adds Close, for pages opened again from Settings.
    ///   - privacyPolicy: The address of the welcome page's Privacy Policy link; `nil` leaves
    ///     the link out.
    ///   - perform: Carries out a button.
    ///   - onClose: Closes the pages without a choice.
    public init(
        path: Binding<[OnboardingPage]>,
        actions: @escaping (OnboardingPage) -> [OnboardingAction],
        canClose: Bool = false,
        privacyPolicy: URL? = nil,
        perform: @escaping (OnboardingAction) -> Void,
        onClose: @escaping () -> Void = {}
    ) {
        _path = path
        self.actions = actions
        self.canClose = canClose
        self.privacyPolicy = privacyPolicy
        self.perform = perform
        self.onClose = onClose
    }

    public var body: some View {
        NavigationStack(path: $path) {
            page(.welcome)
                .navigationDestination(for: OnboardingPage.self) { page($0) }
        }
        .accessibilityIdentifier("onboarding")
    }

    private func page(_ page: OnboardingPage) -> some View {
        OnboardingPageView(page, actions: actions(page), privacyPolicy: privacyPolicy, perform: perform)
            .toolbar {
                if canClose {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(role: .close, action: onClose)
                            .accessibilityIdentifier("onboarding.close")
                    }
                }
            }
    }
}

/// One onboarding page: a large symbol, the title, one or two short paragraphs, the
/// welcome page's three points, and its buttons in a bar at the bottom (the control
/// layer, so the buttons are Liquid Glass; the content scrolls under them with the
/// system's scroll edge effect). One centred column, at most about 540 pt wide, so lines
/// stay readable on iPhone Duo's inner display and in the Mac window. Dynamic Type scales
/// everything; at accessibility sizes the points stack their symbol above the text, the
/// page scrolls, and only the main button stays in the bar: the second button and its
/// footnote follow the content, because the whole stack would be taller than the screen
/// and cover the text. There the second button is bordered, not glass: the content is not
/// the control layer (``OnboardingButtonsArrangement``). Nothing is truncated.
public struct OnboardingPageView: View {
    private let page: OnboardingPage
    private let actions: [OnboardingAction]
    private let privacyPolicy: URL?
    private let perform: (OnboardingAction) -> Void

    @Environment(\.locale) private var locale
    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .largeTitle) private var symbolSize: CGFloat = 60

    /// The hero symbol's largest size: it grows with the text, but not past this, so the
    /// text stays near the top at accessibility sizes (design review O-2).
    static let maximumSymbolSize: CGFloat = 88

    /// The column's largest width.
    static let columnWidth: CGFloat = 540

    public init(
        _ page: OnboardingPage, actions: [OnboardingAction], privacyPolicy: URL? = nil,
        perform: @escaping (OnboardingAction) -> Void
    ) {
        self.page = page
        self.actions = actions
        self.privacyPolicy = privacyPolicy
        self.perform = perform
    }

    public var body: some View {
        let presentation = OnboardingPagePresentation(page, actions: actions, locale: locale)
        let barParts: OnboardingButtonsArrangement.Parts = typeSize.isAccessibilitySize ? .primary : .all
        // Centred, except at accessibility sizes: there long centred paragraphs are hard
        // to read, so the column is leading-aligned (design review O-2).
        let alignment: HorizontalAlignment = typeSize.isAccessibilitySize ? .leading : .center
        ScrollView {
            VStack(alignment: alignment, spacing: Spacing.xxl) {
                Image(systemName: presentation.symbolName)
                    .font(.system(size: min(symbolSize, Self.maximumSymbolSize)))
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(.accentText)
                    .accessibilityHidden(true)
                VStack(alignment: alignment, spacing: Spacing.m) {
                    Text(verbatim: presentation.title)
                        .font(.largeTitle.weight(.bold))
                        .accessibilityAddTraits(.isHeader)
                    Text(verbatim: presentation.message)
                        .font(.body)
                    if let detail = presentation.detail {
                        Text(verbatim: detail)
                            .font(.body)
                            .foregroundStyle(.secondaryText)
                    }
                }
                .multilineTextAlignment(typeSize.isAccessibilitySize ? .leading : .center)
                .fixedSize(horizontal: false, vertical: true)
                if !presentation.points.isEmpty {
                    VStack(alignment: .leading, spacing: Spacing.xl) {
                        ForEach(presentation.points) { point in
                            OnboardingPointRow(point: point)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                if let privacyPolicy, let title = presentation.privacyPolicyTitle {
                    Link(destination: privacyPolicy) {
                        Text(verbatim: title)
                            .font(.subheadline)
                            .foregroundStyle(.accentText)
                            // A comfortable target for a single line of text.
                            .frame(minHeight: 44)
                            .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("onboarding.privacyPolicy")
                }
                if barParts == .primary, presentation.secondary != nil || presentation.footnote != nil {
                    OnboardingButtons(presentation: presentation, parts: .secondary, perform: perform)
                }
            }
            .frame(maxWidth: Self.columnWidth)
            .padding(.horizontal, Spacing.xl)
            .padding(.top, Spacing.xxl)
            .padding(.bottom, Spacing.xl)
            .frame(maxWidth: .infinity)
        }
        .scrollBounceBehavior(.basedOnSize)
        // On the scroll view only: on the whole page it would also replace the buttons'
        // own identifiers in the bar below (the Continue button read
        // "onboarding.page.welcome" in the iPhone UI tests).
        .accessibilityIdentifier("onboarding.page.\(page.rawValue)")
        .safeAreaBar(edge: .bottom) {
            OnboardingButtons(presentation: presentation, parts: barParts, perform: perform)
        }
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
    }
}

/// A point of the welcome page: symbol, title and one line. VoiceOver reads it as one
/// element. At accessibility text sizes the symbol sits above the text, so the text keeps
/// the full width.
private struct OnboardingPointRow: View {
    let point: OnboardingPagePresentation.Point

    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .body) private var symbolWidth: CGFloat = IconColumn.width

    var body: some View {
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: Spacing.s))
            : AnyLayout(HStackLayout(alignment: .top, spacing: Spacing.l))
        layout {
            Image(systemName: point.symbolName)
                .font(.title2)
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(.accentText)
                .frame(width: typeSize.isAccessibilitySize ? nil : symbolWidth)
            VStack(alignment: .leading, spacing: Spacing.xxs) {
                Text(verbatim: point.title)
                    .font(.headline)
                Text(verbatim: point.detail)
                    .font(.subheadline)
                    .foregroundStyle(.secondaryText)
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: point.accessibilityLabel))
    }
}

/// The page's buttons: the prominent one full width, the second one under it, and the
/// footnote that says what the second one does. Return triggers the prominent one on the
/// Mac. Their styles, and the glass container the bar's two buttons share, come from
/// ``OnboardingButtonsArrangement``.
private struct OnboardingButtons: View {
    let presentation: OnboardingPagePresentation
    let parts: OnboardingButtonsArrangement.Parts
    let perform: (OnboardingAction) -> Void

    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.glassButtonStandIn) private var standIn

    var body: some View {
        buttons
            .controlSize(.large)
            .frame(maxWidth: OnboardingPageView.columnWidth)
            // In the content the column already has its margins.
            .padding(.horizontal, parts == .secondary ? 0 : 24)
            .padding(.top, Spacing.s)
            .padding(.bottom, parts == .secondary ? 0 : 16)
            .frame(maxWidth: .infinity)
    }

    @ViewBuilder private var buttons: some View {
        let arrangement = OnboardingButtonsArrangement(
            parts: parts, hasSecondary: presentation.secondary != nil, standIn: standIn)
        if let spacing = arrangement.glassGroupSpacing {
            // The bar's two glass buttons in one container at the stack's own spacing:
            // glass cannot sample glass, so apart they would each sample the other.
            GlassEffectContainer(spacing: spacing) { stack(arrangement) }
        } else {
            stack(arrangement)
        }
    }

    private func stack(_ arrangement: OnboardingButtonsArrangement) -> some View {
        VStack(spacing: OnboardingButtonsArrangement.spacing) {
            if parts != .secondary {
                primaryButton(arrangement.primary)
            }
            if parts != .primary {
                secondaryButtonAndFootnote(arrangement.secondary)
            }
        }
    }

    private func primaryButton(_ style: OnboardingButtonsArrangement.Style) -> some View {
        Button {
            perform(presentation.primary.action)
        } label: {
            // On the accent: white, or black where white falls below 4.5:1 (every dark
            // accent; issue #126). Drawn in Iris since design review O-3, the snapshots
            // showed white on the dark accent.
            Text(verbatim: presentation.primary.title)
                .frame(maxWidth: .infinity)
                .onAccentLabel()
        }
        .modifier(OnboardingButtonLook(style: style))
        .keyboardShortcut(.defaultAction)
        .accessibilityIdentifier(presentation.primary.identifier)
    }

    @ViewBuilder
    private func secondaryButtonAndFootnote(_ style: OnboardingButtonsArrangement.Style) -> some View {
        if let secondary = presentation.secondary {
            Button {
                perform(secondary.action)
            } label: {
                Text(verbatim: secondary.title)
                    .frame(maxWidth: .infinity)
            }
            .modifier(OnboardingButtonLook(style: style))
            .accessibilityIdentifier(secondary.identifier)
        }
        if let footnote = presentation.footnote {
            Text(verbatim: footnote)
                .font(.footnote)
                .foregroundStyle(.secondaryText)
                .multilineTextAlignment(typeSize.isAccessibilitySize ? .leading : .center)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// A button in its ``OnboardingButtonsArrangement/Style``: the system's glass styles in the
/// bar; the bordered ones in the content, and for the snapshot tests' stand-in
/// (``EnvironmentValues/glassButtonStandIn``): same place, size and text.
private struct OnboardingButtonLook: ViewModifier {
    let style: OnboardingButtonsArrangement.Style

    @ViewBuilder
    func body(content: Content) -> some View {
        switch style {
        case .glassProminent: content.buttonStyle(.glassProminent)
        case .glass: content.buttonStyle(.glass)
        case .borderedProminent: content.buttonStyle(.borderedProminent)
        case .bordered: content.buttonStyle(.bordered)
        }
    }
}

extension EnvironmentValues {
    /// Draws Liquid Glass buttons as their bordered counterparts, without the glass
    /// container around them (``OnboardingButtonsArrangement``). Only the snapshot tests
    /// set it: their offscreen renderer cannot draw Liquid Glass, and a view that contains
    /// it records transparent, the content around it included (docs/workflow.md, "Snapshot
    /// tests"). The app never sets it.
    @Entry var glassButtonStandIn: Bool = false
}
#endif

/// How a stack of an onboarding page's buttons draws them (docs/design.md, "Onboarding";
/// audit U1). Pure, so the tests check it on every platform.
///
/// In the bar at the bottom, the control layer, the buttons are the system's Liquid Glass:
/// the main one `.glassProminent` in the accent, the second one `.glass`, and the two share
/// one `GlassEffectContainer` at the stack's own spacing. At accessibility text sizes the
/// second button follows the content, which is not the control layer: there it is
/// `.bordered`, as the empty lists' Add Task button, and the main button stays alone in the
/// bar. The snapshot tests' stand-in draws `.borderedProminent` and `.bordered` without a
/// container, since their renderer cannot draw glass.
struct OnboardingButtonsArrangement: Hashable, Sendable {
    /// Which buttons a stack shows: all of them in the bar; at accessibility text sizes the
    /// main one in the bar and the rest at the end of the content.
    enum Parts: Hashable, Sendable, CaseIterable {
        case all, primary, secondary
    }

    /// A button's style.
    enum Style: Hashable, Sendable {
        case glassProminent, glass, borderedProminent, bordered

        /// Drawn in the system's Liquid Glass.
        var isGlass: Bool { self == .glassProminent || self == .glass }
        /// Filled with the accent: the page's main action.
        var isProminent: Bool { self == .glassProminent || self == .borderedProminent }
    }

    /// The space between the buttons and the footnote; also the glass container's spacing.
    static let spacing: CGFloat = Spacing.m

    /// The main button's style.
    let primary: Style
    /// The second button's style.
    let secondary: Style
    /// The spacing of the `GlassEffectContainer` around the stack, or `nil` for none: a
    /// stack with fewer than two glass buttons has nothing to group.
    let glassGroupSpacing: CGFloat?

    /// - Parameters:
    ///   - parts: Which buttons the stack shows.
    ///   - hasSecondary: Whether the page has a second button.
    ///   - standIn: The snapshot tests' bordered stand-in for glass.
    init(parts: Parts, hasSecondary: Bool, standIn: Bool) {
        primary = standIn ? .borderedProminent : .glassProminent
        secondary = standIn || parts == .secondary ? .bordered : .glass
        glassGroupSpacing = !standIn && parts == .all && hasSecondary ? Self.spacing : nil
    }
}
