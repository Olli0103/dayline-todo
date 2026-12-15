import XCTest

/// Opening Work via the overview must reach the same project and sections as the sidebar.
@MainActor
private func checkProjectOverview(_ app: XCUIApplication) {
    func element(_ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }
    let work = element("project-overview-row-fixture-en-project-work")
    XCTAssertTrue(element("project-overview-archived").waitForExistence(timeout: 10))
    XCTAssertTrue(work.wait(for: \.isHittable, toEqual: true, timeout: 10))
    #if os(macOS)
    work.click()
    #else
    work.tap()
    #endif
    XCTAssertTrue(element("section-heading-no-section").waitForExistence(timeout: 10))
}

#if os(iOS)
final class ProjectOverviewUITests: XCTestCase {
    @MainActor
    func testOpenWorkFromOverview() {
        continueAfterFailure = false
        let app = XCUIApplication.launchWithFixtures()
        let tab = app.tabBars.buttons["Projects"].firstMatch
        let button = app.buttons["Projects"].firstMatch
        waitUntil("Projects is reachable", in: app) { tab.exists || button.exists }
        (tab.exists ? tab : button).tap()
        let overview = app.descendants(matching: .any)["projects-open-overview"].firstMatch
        XCTAssertTrue(overview.wait(for: \.isHittable, toEqual: true, timeout: 10))
        overview.tap()
        checkProjectOverview(app)
    }
}
#endif

#if os(macOS)
final class MacProjectOverviewUITests: XCTestCase {
    @MainActor
    func testOpenWorkFromOverview() {
        continueAfterFailure = false
        let app = XCUIApplication.launchMac()
        let projects = app.descendants(matching: .any)["sidebar-projects"].firstMatch
        XCTAssertTrue(projects.wait(for: \.isHittable, toEqual: true, timeout: 10))
        projects.click()
        checkProjectOverview(app)
    }
}
#endif
