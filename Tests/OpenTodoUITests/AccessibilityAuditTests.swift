import XCTest

#if os(iOS)
/// The system's accessibility audit for missing descriptions on the main iPhone screens
/// (WP-61, issue #32), on the fixture data in English and German: every element VoiceOver
/// reaches has a description, so no button reads only "button" and no image only its file
/// name (docs/design.md, "Design acceptance"). The audit runs on what is on screen; the
/// device checklist in docs/acceptance/m6.md covers the full VoiceOver walk-through by hand.
/// ``AccessibilityVisualAuditTests`` has contrast, hit regions and Dynamic Type.
///
/// The lists are opened through the shell the device shows (issue #413): a tab on every
/// iPhone and the folded iPhone Duo, a row of the system sidebar at regular width (the
/// open Duo, an iPad). Before, the tests looked for a tab for five seconds and then tapped
/// any button with the tab's name, whether or not one was there, and on a busy simulator
/// the first tab was looked for before the shell was up. Each audit also checks that the app is still in front before and after it runs,
/// so a lost app is reported as that, with the screen it was lost on.
final class AccessibilityAuditTests: XCTestCase {
    override func setUp() {
        // Every issue of a screen is listed, not only the first.
        continueAfterFailure = true
    }

    @MainActor
    func testTodayAndInboxAreDescribed() throws {
        try auditTodayAndInbox(in: .english)
    }

    @MainActor
    func testTodayAndInboxAreDescribedInGerman() throws {
        try auditTodayAndInbox(in: .german)
    }

    @MainActor
    func testUpcomingAndProjectsAreDescribed() throws {
        try auditUpcomingAndProjects(in: .english)
    }

    @MainActor
    func testUpcomingAndProjectsAreDescribedInGerman() throws {
        try auditUpcomingAndProjects(in: .german)
    }

    @MainActor
    func testTaskDetailIsDescribed() throws {
        try auditTaskDetail(in: .english)
    }

    @MainActor
    func testTaskDetailIsDescribedInGerman() throws {
        try auditTaskDetail(in: .german)
    }

    @MainActor
    func testQuickAddIsDescribed() throws {
        try auditQuickAdd(in: .english)
    }

    @MainActor
    func testQuickAddIsDescribedInGerman() throws {
        try auditQuickAdd(in: .german)
    }

    @MainActor
    func testSettingsIsDescribed() throws {
        try auditSettings(in: .english)
    }

    @MainActor
    func testSettingsIsDescribedInGerman() throws {
        try auditSettings(in: .german)
    }

    // MARK: - Screens

    @MainActor
    private func auditTodayAndInbox(in language: AuditLanguage) throws {
        guard let app = launchForAudit(in: language) else { return }
        try audit(app, "Today", for: .sufficientElementDescription)
        guard openForAudit(.inbox, in: app, language: language) else { return }
        try audit(app, "Inbox", for: .sufficientElementDescription)
    }

    @MainActor
    private func auditUpcomingAndProjects(in language: AuditLanguage) throws {
        guard let app = launchForAudit(in: language) else { return }
        guard openForAudit(.upcoming, in: app, language: language) else { return }
        try audit(app, "Upcoming", for: .sufficientElementDescription)
        guard openForAudit(.projects, in: app, language: language) else { return }
        try audit(app, "Projects", for: .sufficientElementDescription)
    }

    @MainActor
    private func auditTaskDetail(in language: AuditLanguage) throws {
        guard let app = launchForAudit(in: language), openTaskDetailForAudit(in: app, language: language)
        else { return }
        try audit(app, "Task detail", for: .sufficientElementDescription)
    }

    @MainActor
    private func auditQuickAdd(in language: AuditLanguage) throws {
        let draftCleanup = addQuickAddDraftCleanup()
        guard let app = launchForAudit(in: language) else { return }
        let title = tapAddTask(in: app)
        try audit(app, "Quick Add", for: .sufficientElementDescription)

        app.buttons["quick-add-cancel"].firstMatch.tap()
        XCTAssertTrue(title.waitForNonExistence(timeout: 5), "An unedited draft closes at once")
        draftCleanup.draftWasDiscarded()
    }

    @MainActor
    private func auditSettings(in language: AuditLanguage) throws {
        guard let app = launchForAudit(in: language), openSettingsForAudit(in: app) else { return }
        try audit(app, "Settings", for: .sufficientElementDescription)
    }
}
#endif
