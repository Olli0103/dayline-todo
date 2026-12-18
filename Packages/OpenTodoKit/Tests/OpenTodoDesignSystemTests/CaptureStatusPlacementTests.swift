import OpenTodoDesignSystem
import Testing

/// Where the iPhone's capture accessory puts the status of its Undo (plan U2): beside
/// Undo on one line, in a wrapping bar above the accessory at the accessibility text
/// sizes, or only as Undo's accessibility value.
@Suite("Capture status placement")
struct CaptureStatusPlacementTests {
    typealias Host = CaptureStatusPlacement.Host

    /// Every host, with the status showing or timed out, at standard and accessibility sizes.
    static let cases: [(Host, Bool, Bool)] = Host.allCases.flatMap { host in
        [false, true].flatMap { showsText in [false, true].map { (host, showsText, $0) } }
    }

    @Test("A status that shows is on screen once: beside Undo or above the accessory", arguments: cases)
    func onScreenOnce(_ host: Host, _ showsText: Bool, _ isAccessibilitySize: Bool) {
        let placement = CaptureStatusPlacement(
            host: host, showsText: showsText, isAccessibilitySize: isAccessibilitySize)
        #expect(!(placement.showsTextBesideUndo && placement.showsTextAbove))
        if !showsText {
            #expect(!placement.showsTextBesideUndo && !placement.showsTextAbove, "A timed-out status shows nowhere")
        }
    }

    @Test("VoiceOver finds the status with Undo wherever it is not beside Undo", arguments: cases)
    func undoCarriesTheStatus(_ host: Host, _ showsText: Bool, _ isAccessibilitySize: Bool) {
        let placement = CaptureStatusPlacement(
            host: host, showsText: showsText, isAccessibilitySize: isAccessibilitySize)
        #expect(placement.undoCarriesText == !placement.showsTextBesideUndo)
    }

    @Test("At the accessibility sizes the tab bar's status wraps above the accessory, expanded or minimised")
    func accessibilitySizesInTheTabBar() {
        for host in [Host.tabBar, .tabBarInline] {
            let placement = CaptureStatusPlacement(host: host, showsText: true, isAccessibilitySize: true)
            #expect(placement.showsTextAbove, "\(host)")
            #expect(!placement.showsTextBesideUndo, "\(host): the accessory's one line gives way")
            #expect(placement.undoCarriesText, "\(host)")
        }
        #expect(CaptureStatusPlacement.showsTextAboveTabBar(showsText: true, isAccessibilitySize: true))
        #expect(!CaptureStatusPlacement.showsTextAboveTabBar(showsText: false, isAccessibilitySize: true))
        #expect(!CaptureStatusPlacement.showsTextAboveTabBar(showsText: true, isAccessibilitySize: false))
    }

    @Test("At the standard sizes the accessory is as before: beside Undo expanded, as Undo's value inline")
    func standardSizes() {
        let expanded = CaptureStatusPlacement(host: .tabBar, showsText: true, isAccessibilitySize: false)
        #expect(expanded.showsTextBesideUndo && !expanded.showsTextAbove && !expanded.undoCarriesText)
        let inline = CaptureStatusPlacement(host: .tabBarInline, showsText: true, isAccessibilitySize: false)
        #expect(!inline.showsTextBesideUndo && !inline.showsTextAbove && inline.undoCarriesText)
    }

    @Test("The wide layout's capture bar keeps the status in its capsule at every size", arguments: [false, true])
    func captureBar(_ isAccessibilitySize: Bool) {
        let placement = CaptureStatusPlacement(
            host: .captureBar, showsText: true, isAccessibilitySize: isAccessibilitySize)
        #expect(placement.showsTextBesideUndo)
        #expect(!placement.showsTextAbove)
        #expect(!placement.undoCarriesText)
    }

    @Test("Above the accessory the status takes a few lines, fewer in landscape")
    func lineLimits() {
        let portrait = CaptureStatusPlacement.lineLimitAbove(isCompactHeight: false)
        let landscape = CaptureStatusPlacement.lineLimitAbove(isCompactHeight: true)
        #expect(portrait > 1, "It wraps")
        #expect(landscape > 1, "It wraps in landscape too")
        #expect(landscape < portrait)
    }
}
