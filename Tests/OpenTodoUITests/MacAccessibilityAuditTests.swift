#if os(macOS)
import XCTest

/// The system's accessibility audit of the Mac window on the fixture data, in English and
/// German: descriptions, contrast and hit regions (Dynamic Type has no audit on the Mac).
/// Issues are reported (``AuditOutcome/reported``), in xcodebuild's log too, because the
/// Mac's result bundle is deleted after a run.
///
/// The macOS CI job runs these on the Mac's screen (`scripts/ci/mac-ui-tests.sh`,
/// docs/workflow.md, "macOS UI tests").
final class MacAccessibilityAuditTests: XCTestCase {
    private static var types: XCUIAccessibilityAuditType { [.sufficientElementDescription, .contrast, .hitRegion] }

    override func setUp() {
        continueAfterFailure = true
    }

    @MainActor
    func testMainWindow() throws {
        try auditMainWindow(in: .english)
    }

    @MainActor
    func testMainWindowInGerman() throws {
        try auditMainWindow(in: .german)
    }

    /// Today, then the Inbox with a task in the inspector.
    @MainActor
    private func auditMainWindow(in language: AuditLanguage) throws {
        let app = XCUIApplication.launchMac(defaults: language.launchDefaults)
        let today = app.descendants(matching: .any)[language.row("call-plumber")].firstMatch
        guard waitUntil("Today shows its tasks after the launch", in: app, { today.exists }) else { return }
        try audit(app, "Mac: Today", for: Self.types, outcome: .reported)

        // Restore the window's focus after the system accessibility audit.
        app.activate()
        app.pressKey("1", modifierFlags: .command)
        let milk = app.descendants(matching: .any)[language.row("buy-milk")].firstMatch
        guard waitUntil("The Inbox shows its tasks", in: app, { milk.exists }) else { return }
        app.pressKey(.downArrow, modifierFlags: [])
        let title = app.descendants(matching: .any)["task-title-field"].firstMatch
        guard waitUntil("The inspector shows the selected task", in: app, { title.exists }) else { return }
        try audit(app, "Mac: Inbox and inspector", for: Self.types, outcome: .reported)
    }
}
#endif
