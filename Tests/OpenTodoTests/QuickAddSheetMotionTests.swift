import Testing
@testable import OpenTodo

/// How the Quick Add sheet comes in on iPhone (WP-18): it grows out of the Add task control's
/// glass, and with Reduce Motion it cross-fades instead (docs/design.md: "With Reduce Motion
/// the same changes happen as cross-fades").
@Suite("Quick Add sheet motion")
struct QuickAddSheetMotionTests {
    @Test("Out of the control that opened it, unless Reduce Motion is on")
    func zoom() {
        #expect(QuickAddSheetMotion(hasSource: true, reduceMotion: false, supportsCrossFade: true) == .zoom)
        #expect(QuickAddSheetMotion(hasSource: true, reduceMotion: false, supportsCrossFade: false) == .zoom)
    }

    @Test("With Reduce Motion a cross-fade where the system has one, else the standard sheet, never the zoom")
    func reduceMotion() {
        #expect(QuickAddSheetMotion(hasSource: true, reduceMotion: true, supportsCrossFade: true) == .crossFade)
        #expect(QuickAddSheetMotion(hasSource: false, reduceMotion: true, supportsCrossFade: true) == .crossFade)
        #expect(QuickAddSheetMotion(hasSource: true, reduceMotion: true, supportsCrossFade: false) == .standard)
    }

    @Test("Without a control to grow from (a restored draft, Shortcuts) the standard sheet")
    func noSource() {
        #expect(QuickAddSheetMotion(hasSource: false, reduceMotion: false, supportsCrossFade: true) == .standard)
    }
}
