#if os(iOS)
import XCTest

/// The spike's evidence that needs a real tab view: rotation, drag and drop, the keyboard,
/// what VoiceOver reads, and a resize. The tests print `SPIKE:` lines and attach
/// screenshots (kept in the result bundle); they assert only what the spike relies on.
///
/// Run one test at a time on the matching simulator, for example:
///
///     xcodebuild test -project ShellTabSidebar.xcodeproj -scheme ShellTabSidebar \
///       -destination 'platform=iOS Simulator,id=<iPad>' \
///       -only-testing:ShellTabSidebarUITests/PadSidebarTests/testDropTaskOnSidebarProject
@MainActor
class SpikeTestCase: XCTestCase {
    override func setUp() {
        continueAfterFailure = true
    }

    func launch(_ arguments: [String]) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = arguments
        app.launch()
        return app
    }

    func shot(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    func note(_ text: String) {
        print("SPIKE: \(name): \(text)")
        let attachment = XCTAttachment(string: text)
        attachment.name = "note"
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    /// The navigation state as the visible list's caption shows it.
    func caption(_ app: XCUIApplication) -> String {
        app.staticTexts["shell-state"].label
    }

    func sidebarRow(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }
}

@MainActor
final class PadSidebarTests: SpikeTestCase {
    override func tearDown() async throws {
        await MainActor.run { XCUIDevice.shared.orientation = .portrait }
    }

    /// Question 1, layout: portrait and landscape, with a project and its task open.
    func testSidebarInPortraitAndLandscape() {
        XCUIDevice.shared.orientation = .portrait
        let app = launch(["-spike.select", "project:p-garden", "-spike.task", "t-p-garden-1"])
        XCTAssertTrue(sidebarRow(app, "wide-sidebar-project-p-garden").waitForExistence(timeout: 5))
        shot("portrait, launch")
        let row = app.buttons["row-t-p-garden-2"]
        note("portrait: list row hittable with the sidebar shown = \(row.isHittable)")
        // Where the list is: tap it, as one would to get past the sidebar.
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.55, dy: 0.5)).tap()
        sleep(1)
        shot("portrait, after tapping the list")
        note("portrait after tap: sidebar row hittable = \(sidebarRow(app, "wide-sidebar-inbox").isHittable), list row hittable = \(row.isHittable); \(caption(app))")

        XCUIDevice.shared.orientation = .landscapeLeft
        sleep(2)
        shot("landscape")
        note("landscape: sidebar row hittable = \(sidebarRow(app, "wide-sidebar-inbox").isHittable), list row hittable = \(row.isHittable); \(caption(app))")
    }

    /// Portrait with `sidebar.preferredLayout = .tile` set through UIKit, then the sidebar
    /// hidden and shown again so the layout applies.
    func testPortraitWithTileLayoutThroughUIKit() {
        XCUIDevice.shared.orientation = .portrait
        let app = launch(["-spike.select", "project:p-garden", "-spike.sidebarLayout", "tile"])
        XCTAssertTrue(sidebarRow(app, "wide-sidebar-project-p-garden").waitForExistence(timeout: 5))
        shot("portrait tile, launch")
        choose(app, "spike-toggle-sidebar")
        sleep(1)
        choose(app, "spike-toggle-sidebar")
        sleep(2)
        shot("portrait tile, after hiding and showing through UIKit")
        note("portrait tile: list row hittable=\(app.buttons["row-t-p-garden-2"].isHittable) sidebar row hittable=\(sidebarRow(app, "wide-sidebar-inbox").isHittable); \(caption(app))")
    }

    /// Question 1, drop targets: a task from the Inbox dragged onto a project's sidebar row.
    func testDropTaskOnSidebarProject() {
        XCUIDevice.shared.orientation = .landscapeLeft
        let app = launch(["-spike.select", "inbox"])
        let row = app.buttons["row-t-inbox-1"]
        let target = sidebarRow(app, "wide-sidebar-project-p-work")
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        XCTAssertTrue(target.waitForExistence(timeout: 5))
        note("before: \(caption(app))")
        row.press(forDuration: 1.2, thenDragTo: target)
        sleep(2)
        shot("after drop on Work")
        let after = caption(app)
        note("after: \(after)")
        XCTAssertTrue(after.contains("drop=t-inbox-1 → p-work"), after)

        // A view-only project still takes the drop gesture; only the action can refuse.
        let second = app.buttons["row-t-inbox-2"]
        let viewOnly = sidebarRow(app, "wide-sidebar-project-p-club")
        if second.waitForExistence(timeout: 3), viewOnly.exists {
            second.press(forDuration: 1.2, thenDragTo: viewOnly)
            sleep(2)
            note("view-only target: \(caption(app))")
        }
    }

    /// Question 1, drop targets in portrait, where the sidebar is an overlay over the list.
    func testDropInPortrait() {
        XCUIDevice.shared.orientation = .portrait
        let app = launch(["-spike.select", "inbox"])
        let row = app.buttons["row-t-inbox-1"]
        let target = sidebarRow(app, "wide-sidebar-project-p-work")
        XCTAssertTrue(target.waitForExistence(timeout: 5))
        shot("portrait drop, before")
        row.press(forDuration: 1.2, thenDragTo: target)
        sleep(2)
        shot("portrait drop, after")
        note("portrait drop with the sidebar shown: \(caption(app))")
        // Close the overlay, then drag from the list towards where the sidebar was.
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.7, dy: 0.5)).tap()
        sleep(1)
        let start = row.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        start.press(forDuration: 1.2, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.03, dy: 0.06)))
        sleep(2)
        shot("portrait drop, sidebar closed, dragged to the top bar")
        note("portrait drop with the sidebar closed: \(caption(app)); sidebar row hittable=\(target.isHittable)")
    }

    /// Screenshots in landscape for the report: `TEST_RUNNER_SPIKE_ARGS` holds the launch
    /// arguments, the simulator's appearance and text size are set beforehand.
    func testLandscapeShot() {
        XCUIDevice.shared.orientation = .landscapeLeft
        let arguments = (ProcessInfo.processInfo.environment["SPIKE_ARGS"] ?? "-spike.select today")
            .split(separator: " ").map(String.init)
        let app = launch(arguments)
        sleep(3)
        shot(ProcessInfo.processInfo.environment["SPIKE_SHOT"] ?? "landscape")
        note(caption(app))
    }

    /// Question 1, keyboard: Tab into the sidebar, then the arrow keys.
    func testKeyboardMovesThroughSidebar() {
        XCUIDevice.shared.orientation = .landscapeLeft
        let app = launch(["-spike.select", "today"])
        XCTAssertTrue(sidebarRow(app, "wide-sidebar-today").waitForExistence(timeout: 5))
        note("start: \(caption(app))")
        app.typeKey(XCUIKeyboardKey.tab, modifierFlags: [])
        sleep(1)
        note("after Tab: \(caption(app))")
        for step in 1...3 {
            app.typeKey(XCUIKeyboardKey.downArrow, modifierFlags: [])
            sleep(1)
            note("after Down \(step): \(caption(app))")
        }
        app.typeKey(XCUIKeyboardKey.return, modifierFlags: [])
        sleep(1)
        shot("keyboard in the sidebar")
        note("after Return: \(caption(app))")
    }

    /// Question 1, VoiceOver: what each sidebar row exposes, and the accessibility audit.
    func testWhatVoiceOverReadsInSidebar() throws {
        XCUIDevice.shared.orientation = .landscapeLeft
        let app = launch(["-spike.select", "project:p-garden"])
        XCTAssertTrue(sidebarRow(app, "wide-sidebar-project-p-garden").waitForExistence(timeout: 5))
        var lines: [String] = []
        for id in [
            "wide-sidebar-inbox", "wide-sidebar-today", "wide-sidebar-assigned", "wide-sidebar-project-p-home",
            "wide-sidebar-project-p-garden", "wide-sidebar-project-p-club", "wide-sidebar-completed",
            "wide-sidebar-trash", "sidebar-help", "workspace-switcher",
        ] {
            let element = sidebarRow(app, id)
            guard element.exists else {
                lines.append("\(id): missing")
                continue
            }
            lines.append(
                "\(id): type=\(element.elementType.rawValue) label=\"\(element.label)\" value=\"\(element.value ?? "")\" selected=\(element.isSelected)"
            )
        }
        note(lines.joined(separator: "\n"))
        // The whole tree of the selected project's row, hint included.
        note(sidebarRow(app, "wide-sidebar-project-p-garden").debugDescription)
        var issues: [String] = []
        try app.performAccessibilityAudit(for: [.dynamicType, .contrast, .elementDetection, .hitRegion, .sufficientElementDescription]) { issue in
            issues.append("\(issue.auditType): \(issue.compactDescription) [\(issue.element?.identifier ?? "-")]")
            return true
        }
        note("audit issues (\(issues.count)):\n" + issues.joined(separator: "\n"))
    }

    /// Questions 1 and 3: a resize between regular and compact (Stage Manager, Slide Over),
    /// emulated with a scene trait override, keeps the navigation state.
    func testResizeKeepsNavigationState() {
        XCUIDevice.shared.orientation = .landscapeLeft
        let app = launch(["-spike.select", "project:p-garden", "-spike.task", "t-p-garden-1"])
        XCTAssertTrue(app.descendants(matching: .any)["wide-inspector"].waitForExistence(timeout: 5))
        shot("regular: project tab, task in the inspector")
        note("regular: \(caption(app))")
        choose(app, "spike-compact")
        sleep(2)
        shot("emulated compact: tab bar, Projects tab with project and task pushed")
        note("compact: \(caption(app)); tab bars=\(app.tabBars.count); detail=\(app.descendants(matching: .any)["task-detail-t-p-garden-1"].exists)")
        choose(app, "spike-regular")
        sleep(2)
        shot("back to regular")
        note("regular again: \(caption(app)); inspector=\(app.descendants(matching: .any)["wide-inspector"].exists)")
    }

    /// WideSidebarVisibility: the sidebar through UIKit's `sidebar.isHidden`.
    func testSidebarHiddenThroughUIKit() {
        XCUIDevice.shared.orientation = .landscapeLeft
        let app = launch(["-spike.select", "today"])
        XCTAssertTrue(sidebarRow(app, "wide-sidebar-today").waitForExistence(timeout: 5))
        choose(app, "spike-toggle-sidebar")
        sleep(2)
        shot("sidebar hidden through UIKit")
        note("hidden: \(caption(app)); inbox row hittable=\(sidebarRow(app, "wide-sidebar-inbox").isHittable)")
    }

    private func choose(_ app: XCUIApplication, _ id: String) {
        let menu = app.buttons.matching(identifier: "spike-menu").allElementsBoundByIndex.first(where: \.isHittable)
        menu?.tap()
        let item = app.buttons[id]
        if item.waitForExistence(timeout: 3) { item.tap() } else { note("menu item \(id) not found") }
    }
}

@MainActor
final class PhoneShellTests: SpikeTestCase {
    override func tearDown() async throws {
        await MainActor.run { XCUIDevice.shared.orientation = .portrait }
    }

    /// The iPhone keeps its five tabs, the search role and the accessory.
    func testPhoneKeepsTabBarAccessoryAndSearch() {
        XCUIDevice.shared.orientation = .portrait
        let app = launch(["-spike.select", "today", "-spike.sidebarOnly", "conditional"])
        XCTAssertTrue(app.tabBars.firstMatch.waitForExistence(timeout: 5))
        let tabs = app.tabBars.firstMatch.buttons.allElementsBoundByIndex.map(\.label)
        note("tab bar buttons: \(tabs)")
        note("accessory: \(app.descendants(matching: .any)["capture-accessory"].exists)")
        shot("iPhone portrait")
        app.tabBars.firstMatch.buttons["Projects"].tap()
        let garden = app.buttons["Garden"]
        if garden.waitForExistence(timeout: 3) { garden.tap() }
        app.buttons["row-t-p-garden-1"].tap()
        sleep(1)
        shot("iPhone: project and task pushed on the Projects tab")
        note("pushed: \(caption(app)); accessory=\(app.descendants(matching: .any)["capture-accessory"].exists)")
    }

    /// WP-09's sheet above the switch: a task's sheet, opened in the inspector beside the
    /// sidebar, stays open with its text while the detail becomes a pushed screen.
    func testDetailSheetOutlivesTheSwitch() {
        XCUIDevice.shared.orientation = .landscapeLeft
        let app = launch([
            "-spike.select", "today", "-spike.task", "t-today-1", "-spike.iphoneSidebar", "always",
            "-spike.sidebarOnly", "conditional",
        ])
        let when = app.buttons["detail-when"]
        XCTAssertTrue(when.waitForExistence(timeout: 5))
        when.tap()
        let field = app.textFields["when-field"]
        XCTAssertTrue(field.waitForExistence(timeout: 3))
        field.tap()
        field.typeText("tomorrow 9")
        shot("landscape: sheet over the inspector")
        note("landscape: \(caption(app))")
        XCUIDevice.shared.orientation = .portrait
        sleep(2)
        shot("portrait: same sheet over the pushed detail")
        let after = app.textFields["when-field"]
        note("portrait: sheet=\(after.exists) text=\(after.value as? String ?? "-") \(caption(app))")
        XCTAssertEqual(after.value as? String, "tomorrow 9")
    }

    /// Question 2: an iPhone at regular width (the largest iPhones in landscape, the open
    /// iPhone Duo). Launch with `-spike.iphoneSidebar off|always|regular`.
    func testPhoneAtRegularWidth() {
        let modes = (ProcessInfo.processInfo.environment["SPIKE_MODES"] ?? "off regular always").split(separator: " ").map(String.init)
        for mode in modes {
            XCUIDevice.shared.orientation = .portrait
            let app = launch([
                "-spike.select", "project:p-garden", "-spike.task", "t-p-garden-1", "-spike.iphoneSidebar", mode,
                "-spike.sidebarOnly", "conditional",
            ])
            sleep(2)
            shot("\(mode): portrait")
            note("\(mode) portrait: tab bars=\(app.tabBars.count) \(caption(app))")
            XCUIDevice.shared.orientation = .landscapeLeft
            sleep(2)
            shot("\(mode): landscape")
            note("\(mode) landscape: tab bars=\(app.tabBars.count) \(caption(app))")
            XCUIDevice.shared.orientation = .portrait
            sleep(2)
            shot("\(mode): portrait again")
            note("\(mode) portrait again: tab bars=\(app.tabBars.count) \(caption(app))")
            app.terminate()
        }
    }
}
#endif
