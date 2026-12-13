import XCTest

#if os(iOS)
/// Going back from a pushed screen in UI tests (issue #383).
///
/// On an iPhone the Back control is the first button of the navigation bar. On iPhone
/// Duo's folded cover display the system stands the bars on the trailing edge
/// (docs/design.md, "iPhone Duo"), and XCUITest found no button in a navigation bar
/// there, so every test that went back with `app.navigationBars.buttons.firstMatch`
/// stopped at that step. The control is therefore looked up by what it is, wherever the
/// system puts it: the system's Back button by its identifier, in a navigation bar first,
/// then anywhere on screen, then a button named Back.
///
/// The control is tapped, never replaced by a swipe: a screen without a Back control on
/// some display is a bug the tests must show.
extension XCTestCase {
    /// Taps the Back control of the screen on top, once it is there. Fails with the screen
    /// and the element tree attached when none shows up
    /// (``waitUntil(_:in:timeout:file:line:_:)``).
    @MainActor
    func goBack(in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
        var back: XCUIElement?
        let found = waitUntil("A Back control is on screen", in: app, file: file, line: line) {
            back = backControl(in: app)
            return back != nil
        }
        guard found, let back else { return }
        back.tap()
    }

    /// The Back control, if one is on screen. In a navigation bar: the system's Back button,
    /// else the bar's first button, which is where an iPhone has it. Without one in a
    /// navigation bar (iPhone Duo folded): the system's Back button wherever it is, else a
    /// button named Back.
    @MainActor
    private func backControl(in app: XCUIApplication) -> XCUIElement? {
        let named = NSPredicate(format: "label IN %@", ["Back", "Zurück"])
        let candidates = [
            app.navigationBars.buttons.matching(identifier: "BackButton").firstMatch,
            app.navigationBars.buttons.firstMatch,
            app.buttons.matching(identifier: "BackButton").firstMatch,
            app.buttons.matching(named).firstMatch,
        ]
        return candidates.first { $0.exists }
    }
}
#endif
