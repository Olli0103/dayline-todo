import Foundation
import Testing
@testable import OpenTodoDesignSystem

/// The onboarding page's buttons (audit U1, docs/design.md "Onboarding"): system Liquid
/// Glass only in the bar at the bottom, the control layer, where the two buttons share one
/// glass container; the second button bordered where it follows the content at the
/// accessibility text sizes; the main button always the prominent accent style; and the
/// snapshot tests' stand-in the same hierarchy without glass, as the approved mock-ups show.
@Suite("Onboarding buttons: glass only in the bar")
struct OnboardingButtonsArrangementTests {
    typealias Arrangement = OnboardingButtonsArrangement

    @Test(
        "In the bar: the main button prominent glass, the second plain glass, both in one container at the stack's spacing"
    )
    func bar() {
        let bar = Arrangement(parts: .all, hasSecondary: true, standIn: false)
        #expect(bar.primary == .glassProminent)
        #expect(bar.secondary == .glass)
        #expect(bar.glassGroupSpacing == Arrangement.spacing)
    }

    @Test("The stack keeps the 12 pt between its buttons that the mock-ups show, and the container matches it")
    func spacing() {
        #expect(Arrangement.spacing == Spacing.m)
        #expect(Arrangement(parts: .all, hasSecondary: true, standIn: false).glassGroupSpacing == Spacing.m)
    }

    @Test(
        "A stack with a single glass button needs no container",
        arguments: [(Arrangement.Parts.all, false), (.primary, true), (.primary, false)])
    func loneButton(parts: Arrangement.Parts, hasSecondary: Bool) {
        #expect(Arrangement(parts: parts, hasSecondary: hasSecondary, standIn: false).glassGroupSpacing == nil)
    }

    @Test("At accessibility sizes the second button follows the content bordered, never glass, and ungrouped")
    func inContent() {
        let content = Arrangement(parts: .secondary, hasSecondary: true, standIn: false)
        #expect(content.secondary == .bordered)
        #expect(!content.secondary.isGlass)
        #expect(content.glassGroupSpacing == nil)
    }

    @Test(
        "The main button keeps the prominent accent style wherever it is",
        arguments: Arrangement.Parts.allCases, [false, true])
    func primaryIsProminent(parts: Arrangement.Parts, standIn: Bool) {
        let arrangement = Arrangement(parts: parts, hasSecondary: true, standIn: standIn)
        #expect(arrangement.primary == (standIn ? .borderedProminent : .glassProminent))
        #expect(arrangement.primary.isProminent)
        #expect(!arrangement.secondary.isProminent)
    }

    @Test(
        "The snapshot stand-in draws bordered buttons without a glass container, as the approved mock-ups do",
        arguments: Arrangement.Parts.allCases, [false, true])
    func standIn(parts: Arrangement.Parts, hasSecondary: Bool) {
        let arrangement = Arrangement(parts: parts, hasSecondary: hasSecondary, standIn: true)
        #expect(arrangement.primary == .borderedProminent)
        #expect(arrangement.secondary == .bordered)
        #expect(arrangement.glassGroupSpacing == nil)
    }

    @Test(
        "Glass appears only in the bar, and a container only around two glass buttons",
        arguments: Arrangement.Parts.allCases, [false, true])
    func glassOnlyInTheBar(parts: Arrangement.Parts, hasSecondary: Bool) {
        let arrangement = Arrangement(parts: parts, hasSecondary: hasSecondary, standIn: false)
        if parts == .secondary {
            #expect(!arrangement.secondary.isGlass)
        } else {
            #expect(arrangement.primary.isGlass)
        }
        if arrangement.glassGroupSpacing != nil {
            #expect(parts == .all && hasSecondary)
            #expect(arrangement.primary.isGlass && arrangement.secondary.isGlass)
        }
    }
}
