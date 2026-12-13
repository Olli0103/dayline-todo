// Snapshot tests of the first-run onboarding (issue #193): every page in English and
// German, light and dark, and at the largest accessibility text size, on iPhone, iPhone
// Duo folded and open, and (light and dark) at the Mac window's default size. These
// images are the mock-ups the owner approves before the onboarding merges. Same pinned
// simulator and recording rules as ComponentSnapshotTests.swift (docs/workflow.md,
// "Snapshot tests"); the display size and size classes are set by the test. The accent is
// Iris, as in the app.
//
// The renderer cannot draw Liquid Glass: a view that contains it records transparent,
// content included (the first recording of the whole flow showed only the back chevron
// and two lines of text). So each page is recorded by itself, without the navigation bar
// and its glass back button, and with its glass buttons drawn as their bordered
// counterparts (`glassButtonStandIn`). The `#Preview`s in OnboardingGallery.swift show the
// whole flow with its glass.
//
// iOS simulator only. On Linux and macOS this file compiles to nothing.

#if os(iOS)
import OpenTodoFixtures
import OpenTodoModel
import SnapshotTesting
import SwiftUI
import Testing
import UIKit
@testable import OpenTodoDesignSystem

@MainActor
@Suite("Onboarding snapshots", .serialized)
struct OnboardingSnapshotTests {
    /// One image: a display, a variant and a language.
    struct Case: Sendable, CustomTestStringConvertible {
        var display: OnboardingDisplay
        var variant: PreviewVariant
        var language: FixtureLanguage

        var testDescription: String { name }

        var name: String { [display.description, variant.description, language.rawValue].joined(separator: "-") }
    }

    /// Light and dark at the default text size, and light at the largest accessibility
    /// size, on the touch displays; light and dark in the Mac window (the Mac has no
    /// Dynamic Type sizes). Both languages each.
    nonisolated static let cases: [Case] = FixtureLanguage.allCases.flatMap { language in
        let touch: [Case] = [OnboardingDisplay.iPhone, .duoFolded, .duoOpen].flatMap { display in
            [
                PreviewVariant.standard, PreviewVariant(colorScheme: .dark),
                PreviewVariant(dynamicTypeSize: PreviewVariant.largestTextSize),
            ].map { Case(display: display, variant: $0, language: language) }
        }
        let mac = [PreviewVariant.standard, PreviewVariant(colorScheme: .dark)].map {
            Case(display: .macWindow, variant: $0, language: language)
        }
        return touch + mac
    }

    @Test("Welcome", arguments: cases)
    func welcome(_ snapshotCase: Case) {
        snapshot(.welcome, snapshotCase)
    }

    @Test("Connect a server or try the demo data", arguments: cases)
    func connect(_ snapshotCase: Case) {
        snapshot(.connect, snapshotCase)
    }

    @Test("The demo data is ready", arguments: cases)
    func demoReady(_ snapshotCase: Case) {
        snapshot(.demoReady, snapshotCase)
    }

    // MARK: Helpers

    /// The share of pixels that must match (issue #228).
    private static let precision: Float = 0.999

    /// The whole display: a fixed size, as a window of that size shows it (without status
    /// bar and navigation bar).
    private func snapshot(
        _ page: OnboardingPage,
        _ snapshotCase: Case,
        fileID: StaticString = #fileID,
        filePath: StaticString = #filePath,
        testName: String = #function,
        line: UInt = #line,
        column: UInt = #column
    ) {
        let display = snapshotCase.display
        // In Iris, the accent the app ships with, as the app's root sets it (design
        // review O-3), not the system blue.
        let content = OnboardingPageGallery(page: page, language: snapshotCase.language)
            .tint(AccentColorChoice.default.dynamicColor)
            .environment(\.accentColorChoice, .default)
            .environment(\.glassButtonStandIn, true)
            .environment(\.horizontalSizeClass, display.horizontalSizeClass)
            .environment(\.verticalSizeClass, display.verticalSizeClass)
            .previewVariant(snapshotCase.variant)
        assertSnapshot(
            of: content,
            // Whole screens: the system scroll edge effect above the button bar is drawn
            // or left out at random by the offscreen renderer (a one-pixel hairline, issue
            // #228). A full-width pixel row is under 0.07 % of the smallest display, so a
            // tolerance of 0.1 % absorbs it; anything larger, such as moved or clipped
            // text, still fails.
            as: .image(
                precision: Self.precision,
                layout: .fixed(width: display.size.width, height: display.size.height),
                traits: traits(snapshotCase.variant, display)),
            named: snapshotCase.name,
            fileID: fileID,
            file: filePath,
            testName: testName,
            line: line,
            column: column
        )
    }

    private func traits(_ variant: PreviewVariant, _ display: OnboardingDisplay) -> UITraitCollection {
        variant.traits.modifyingTraits { traits in
            traits.horizontalSizeClass = display.horizontalSizeClass == .regular ? .regular : .compact
            traits.verticalSizeClass = display.verticalSizeClass == .regular ? .regular : .compact
        }
    }
}
#endif
