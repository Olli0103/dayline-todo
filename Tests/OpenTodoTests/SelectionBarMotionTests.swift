#if os(iOS)
import SwiftUI
import Testing
@testable import OpenTodo

/// How Select mode's bar takes the place of the Add Task bar (WP-18): beside the iPad's
/// sidebar the Add Task capsule's glass turns into the bar's buttons, and with Reduce Motion
/// the one fades out and the other in (docs/design.md: "With Reduce Motion the same
/// changes happen as cross-fades").
@Suite("Selection bar motion")
struct SelectionBarMotionTests {
    @Test("Morphs unless Reduce Motion is on")
    func motion() {
        #expect(SelectionBarMotion(reduceMotion: false) == .morph)
        #expect(SelectionBarMotion(reduceMotion: true) == .crossFade)
    }

    @Test("The Add Task capsule shares its glass with one of the bar's buttons only when it morphs")
    func captureGlass() {
        let buttons = Set(SelectionBarMotion.buttonGlassIDs)
        #expect(buttons.count == 4)
        #expect(buttons.contains(SelectionBarMotion.morph.captureGlassID))
        #expect(!buttons.contains(SelectionBarMotion.crossFade.captureGlassID))
    }

    @Test("A short ease with Reduce Motion, the system's smooth spring otherwise")
    func animation() {
        #expect(SelectionBarMotion.crossFade.animation == .easeInOut(duration: 0.2))
        #expect(SelectionBarMotion.morph.animation == .smooth)
    }
}
#endif
