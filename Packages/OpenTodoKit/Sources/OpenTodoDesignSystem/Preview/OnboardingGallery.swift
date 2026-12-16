#if DEBUG && canImport(SwiftUI) && !os(watchOS)
import Foundation
import OpenTodoFixtures
import OpenTodoModel
import SwiftUI

#if os(iOS)
/// The screen sizes the onboarding is designed for (issue #193): iPhone, iPhone Duo's
/// cover display (folded) and inner display (open), and the Mac window at its default
/// size. For the `#Preview`s and the snapshot tests, which are the mock-ups the owner
/// approves.
///
/// iPhone Duo's sizes and size classes are those of issue #187 (466 × 678 pt folded,
/// 951 × 669 pt open; compact width folded, regular open). The Mac entry is the iOS
/// renderer at the Mac window's default size (1,100 × 700 pt, regular size classes): it
/// shows the layout of the column and the bar, not AppKit's exact controls.
enum OnboardingDisplay: String, CaseIterable, Sendable, CustomStringConvertible {
    /// iPhone 17, the snapshot tests' pinned simulator: 390 × 844 pt.
    case iPhone
    /// iPhone Duo folded: 466 × 678 pt.
    case duoFolded
    /// iPhone Duo open: 951 × 669 pt.
    case duoOpen
    /// The Mac window's default size: 1,100 × 700 pt.
    case macWindow

    var size: CGSize {
        switch self {
        case .iPhone: CGSize(width: 390, height: 844)
        case .duoFolded: CGSize(width: 466, height: 678)
        case .duoOpen: CGSize(width: 951, height: 669)
        case .macWindow: CGSize(width: 1_100, height: 700)
        }
    }

    var horizontalSizeClass: UserInterfaceSizeClass {
        switch self {
        case .iPhone, .duoFolded: .compact
        case .duoOpen, .macWindow: .regular
        }
    }

    var verticalSizeClass: UserInterfaceSizeClass { .regular }

    var description: String { rawValue }
}
#endif

/// The app passes its own address (`PrivacyPolicy` in OpenTodoFeatures); the previews never open it.
private let galleryPrivacyPolicy = URL(string: "https://example.com/privacy")

/// One onboarding page as the app shows it: the flow with the pages before it pushed,
/// so pushed pages have the system's back button. Fixed date, calendar and locale.
struct OnboardingGallery: View {
    var page: OnboardingPage
    var language: FixtureLanguage = .english

    /// The path that shows `page` on top.
    static func path(to page: OnboardingPage) -> [OnboardingPage] {
        switch page {
        case .welcome: []
        case .connect: [.connect]
        case .demoReady: [.connect, .demoReady]
        }
    }

    var body: some View {
        OnboardingFlowView(
            path: .constant(Self.path(to: page)),
            actions: OnboardingPagePresentation.defaultActions,
            privacyPolicy: galleryPrivacyPolicy,
            perform: { _ in }
        )
        .galleryContext(language)
    }
}

/// One onboarding page by itself, the view the flow shows: without the navigation stack,
/// so without the system's navigation bar and back button. For the snapshot tests, whose
/// offscreen renderer cannot draw the back button's Liquid Glass (docs/workflow.md,
/// "Snapshot tests"); the previews above show the whole flow. Fixed date, calendar and
/// locale.
struct OnboardingPageGallery: View {
    var page: OnboardingPage
    var language: FixtureLanguage = .english

    var body: some View {
        OnboardingPageView(
            page,
            actions: OnboardingPagePresentation.defaultActions(page),
            privacyPolicy: galleryPrivacyPolicy,
            perform: { _ in }
        )
        .galleryContext(language)
    }
}

#Preview("Onboarding, iPhone") {
    OnboardingGallery(page: .welcome)
}

#Preview("Onboarding, Connect, German, AX5") {
    OnboardingGallery(page: .connect, language: .german)
        .previewVariant(PreviewVariant(dynamicTypeSize: PreviewVariant.largestTextSize))
}

#Preview("Onboarding, demo data, dark") {
    OnboardingGallery(page: .demoReady)
        .previewVariant(PreviewVariant(colorScheme: .dark))
}

#Preview("Onboarding, iPhone Duo open", traits: .fixedLayout(width: 951, height: 669)) {
    OnboardingGallery(page: .welcome)
}

#Preview("Onboarding, Mac window", traits: .fixedLayout(width: 1_100, height: 700)) {
    OnboardingGallery(page: .connect)
}
#endif
