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
/// and cover the text. Nothing is truncated.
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
        let barParts: OnboardingButtons.Parts = typeSize.isAccessibilitySize ? .primary : .all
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
/// Mac.
private struct OnboardingButtons: View {
    /// Which buttons this stack shows: all of them in the bar; at accessibility text sizes
    /// the main one in the bar and the rest at the end of the content.
    enum Parts { case all, primary, secondary }

    let presentation: OnboardingPagePresentation
    let parts: Parts
    let perform: (OnboardingAction) -> Void

    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        VStack(spacing: Spacing.m) {
            if parts != .secondary {
                primaryButton
            }
            if parts != .primary {
                secondaryButtonAndFootnote
            }
        }
        .controlSize(.large)
        .frame(maxWidth: OnboardingPageView.columnWidth)
        // In the content the column already has its margins.
        .padding(.horizontal, parts == .secondary ? 0 : 24)
        .padding(.top, Spacing.s)
        .padding(.bottom, parts == .secondary ? 0 : 16)
        .frame(maxWidth: .infinity)
    }

    private var primaryButton: some View {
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
        .modifier(OnboardingButtonGlass(prominent: true))
        .keyboardShortcut(.defaultAction)
        .accessibilityIdentifier(presentation.primary.identifier)
    }

    @ViewBuilder private var secondaryButtonAndFootnote: some View {
        if let secondary = presentation.secondary {
            Button {
                perform(secondary.action)
            } label: {
                Text(verbatim: secondary.title)
                    .frame(maxWidth: .infinity)
            }
            .modifier(OnboardingButtonGlass(prominent: false))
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

/// The buttons' Liquid Glass: `.glassProminent` for the main button, `.glass` for the
/// second one. With ``EnvironmentValues/glassButtonStandIn`` (the snapshot tests only)
/// `.borderedProminent` and `.bordered` instead: same place, size and text.
private struct OnboardingButtonGlass: ViewModifier {
    let prominent: Bool

    @Environment(\.glassButtonStandIn) private var standIn

    @ViewBuilder
    func body(content: Content) -> some View {
        switch (prominent, standIn) {
        case (true, false): content.buttonStyle(.glassProminent)
        case (false, false): content.buttonStyle(.glass)
        case (true, true): content.buttonStyle(.borderedProminent)
        case (false, true): content.buttonStyle(.bordered)
        }
    }
}

extension EnvironmentValues {
    /// Draws Liquid Glass buttons as their bordered counterparts. Only the snapshot tests
    /// set it: their offscreen renderer cannot draw Liquid Glass, and a view that contains
    /// it records transparent, the content around it included (docs/workflow.md, "Snapshot
    /// tests"). The app never sets it.
    @Entry var glassButtonStandIn: Bool = false
}
#endif
