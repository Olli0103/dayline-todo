import Foundation
import OpenTodoModel
import Testing
@testable import OpenTodoFeatures

/// The setting "Location Reminders · On this phone" and its states (WP-46; upstream
/// docs/location-reminders.md v1.15.0: explain, then ask; "with only 'While using the app'
/// nothing is watched, and the setting tells you how to change it").
@Suite("Location reminder settings")
@MainActor
struct LocationReminderSettingsTests {
    private func model(
        _ authorizer: FakeLocationAuthorizer, notifications: FakeNotificationCenter = FakeNotificationCenter(),
        store: InMemoryLocationReminderPreferencesStore = InMemoryLocationReminderPreferencesStore()
    ) -> LocationReminderSettingsModel {
        LocationReminderSettingsModel(store: store, authorizer: authorizer, notifications: notifications)
    }

    @Test("The states: off, needs Always, needs notifications, on, too many places")
    func states() {
        func status(
            _ enabled: Bool, _ access: LocationAccess, _ notifications: ReminderAuthorization = .authorized,
            armed: Int = 3
        ) -> LocationReminderStatus {
            .derive(isEnabled: enabled, access: access, notifications: notifications, armed: armed)
        }
        #expect(status(false, .always) == .off)
        #expect(status(true, .notDetermined) == .needsAlways(.notDetermined))
        #expect(status(true, .whenInUse) == .needsAlways(.whenInUse))
        #expect(status(true, .denied) == .needsAlways(.denied))
        #expect(status(true, .restricted) == .needsAlways(.restricted))
        #expect(status(true, .always, .denied) == .needsNotifications)
        #expect(status(true, .always, .notDetermined) == .needsNotifications)
        #expect(status(true, .always) == .on(watching: 3))
        #expect(status(true, .always, armed: 0) == .on(watching: 0))
        #expect(status(true, .always, armed: 19) == .on(watching: 19))
        #expect(status(true, .always, armed: 20) == .tooManyPlaces(watching: 19, armed: 20))

        #expect(status(true, .always).isWatching)
        #expect(status(true, .always, armed: 25).isWatching)
        #expect(!status(false, .always).isWatching)
        #expect(!status(true, .whenInUse).isWatching)
        #expect(!status(true, .always, .denied).isWatching)
    }

    @Test("Open Settings only where the app cannot ask again")
    func systemSettings() {
        #expect(LocationReminderStatus.needsAlways(.denied).needsSystemSettings(alwaysWasAsked: false))
        #expect(LocationReminderStatus.needsAlways(.restricted).needsSystemSettings(alwaysWasAsked: false))
        #expect(LocationReminderStatus.needsNotifications.needsSystemSettings(alwaysWasAsked: false))
        #expect(!LocationReminderStatus.needsAlways(.whenInUse).needsSystemSettings(alwaysWasAsked: false))
        #expect(LocationReminderStatus.needsAlways(.whenInUse).needsSystemSettings(alwaysWasAsked: true))
        #expect(!LocationReminderStatus.needsAlways(.notDetermined).needsSystemSettings(alwaysWasAsked: true))
        #expect(!LocationReminderStatus.on(watching: 2).needsSystemSettings(alwaysWasAsked: true))
        #expect(!LocationReminderStatus.off.needsSystemSettings(alwaysWasAsked: true))
    }

    @Test("Off by default; turning on explains first and asks nothing yet")
    func explainsFirst() async {
        let authorizer = FakeLocationAuthorizer()
        let notifications = FakeNotificationCenter(authorization: .notDetermined)
        let settings = model(authorizer, notifications: notifications)
        #expect(!settings.preferences.isEnabled)
        #expect(settings.status == .off)

        await settings.setEnabled(true)
        #expect(settings.isExplaining)
        #expect(!settings.preferences.isEnabled)
        #expect(authorizer.requests.isEmpty)
        #expect(notifications.permissionRequests == 0)

        settings.cancelExplanation()
        #expect(!settings.isExplaining)
        #expect(settings.status == .off, "Not Now leaves it off")
    }

    @Test("Continue asks for notifications, While Using, then Always, and turns it on")
    func fullFlow() async {
        let authorizer = FakeLocationAuthorizer()
        let notifications = FakeNotificationCenter(authorization: .notDetermined)
        let store = InMemoryLocationReminderPreferencesStore()
        let settings = model(authorizer, notifications: notifications, store: store)
        var changes = 0
        settings.onChange = { changes += 1 }

        await settings.setEnabled(true)
        await settings.continueFromExplanation()
        #expect(notifications.permissionRequests == 1)
        #expect(authorizer.requests == ["whenInUse", "always"])
        #expect(!settings.isExplaining)
        #expect(!settings.isRequestingPermission)
        #expect(settings.preferences.isEnabled)
        #expect(store.load().isEnabled, "stored on the device")
        #expect(settings.status == .on(watching: 0))
        #expect(changes >= 1)
    }

    @Test("While Using only: on, but nothing is watched and the setting says so, with Open Settings")
    func whenInUseOnly() async {
        let authorizer = FakeLocationAuthorizer(allowsAlways: false)
        let settings = model(authorizer)
        await settings.setEnabled(true)
        await settings.continueFromExplanation()
        #expect(settings.preferences.isEnabled)
        #expect(settings.status == .needsAlways(.whenInUse))
        #expect(!settings.status.isWatching)
        #expect(settings.needsSystemSettings, "iOS asks for Always once; the rest is in the system Settings")

        // The user allows Always in the system Settings and comes back.
        authorizer.set(.always)
        await settings.refresh()
        #expect(settings.status == .on(watching: 0))
        #expect(!settings.needsSystemSettings)
    }

    /// Finding D-11: iOS asks for "Always" once per install. The model forgot at the next
    /// launch that it had asked, so it offered Allow, which could no longer ask anything,
    /// instead of Open Settings.
    @Test("That Always was asked is kept on the device: the next launch still offers Open Settings")
    func alwaysWasAskedIsKept() async {
        let authorizer = FakeLocationAuthorizer(allowsAlways: false)
        let store = InMemoryLocationReminderPreferencesStore()
        let first = model(authorizer, store: store)
        await first.setEnabled(true)
        await first.continueFromExplanation()
        #expect(first.needsSystemSettings)
        #expect(store.load().alwaysWasAsked)

        let next = model(authorizer, store: store)
        await next.refresh()
        #expect(next.status == .needsAlways(.whenInUse))
        #expect(next.alwaysWasAsked)
        #expect(next.needsSystemSettings, "iOS will not ask again")
        await next.askAgain()
        #expect(authorizer.requests == ["whenInUse", "always"], "Nothing more is asked")

        // Turned off and on again: still asked.
        await next.setEnabled(false)
        #expect(store.load().alwaysWasAsked)
    }

    @Test("Location access reset in the system Settings: iOS may ask for Always again, so the app does too")
    func resetAccessForgetsTheQuestion() async {
        let authorizer = FakeLocationAuthorizer(allowsAlways: false)
        let store = InMemoryLocationReminderPreferencesStore(.init(isEnabled: true, alwaysWasAsked: true))
        let settings = model(authorizer, store: store)
        await settings.refresh()
        #expect(settings.status == .needsAlways(.notDetermined))
        #expect(!settings.alwaysWasAsked)
        #expect(!store.load().alwaysWasAsked)
    }

    @Test("Preferences stored before the question was kept read as not asked")
    func olderPreferencesDecode() throws {
        let data = Data(#"{"isEnabled":true}"#.utf8)
        let preferences = try JSONDecoder().decode(LocationReminderPreferences.self, from: data)
        #expect(preferences == LocationReminderPreferences(isEnabled: true, alwaysWasAsked: false))
    }

    @Test("On without a question asked yet (a new install restored its settings): Allow asks again")
    func askAgain() async {
        let authorizer = FakeLocationAuthorizer()
        let settings = model(authorizer, store: InMemoryLocationReminderPreferencesStore(.init(isEnabled: true)))
        await settings.refresh()
        #expect(settings.status == .needsAlways(.notDetermined))
        #expect(!settings.needsSystemSettings)
        await settings.askAgain()
        #expect(authorizer.requests == ["whenInUse", "always"])
        #expect(settings.status == .on(watching: 0))
        await settings.askAgain()
        #expect(authorizer.requests.count == 2, "nothing to ask once on")
    }

    @Test("Location refused: on, needs Always, Open Settings")
    func refused() async {
        let settings = model(FakeLocationAuthorizer(allowsWhenInUse: false))
        await settings.setEnabled(true)
        await settings.continueFromExplanation()
        #expect(settings.status == .needsAlways(.denied))
        #expect(settings.needsSystemSettings)
    }

    @Test("Already Always with notifications allowed: on at once, no explanation")
    func alreadyAllowed() async {
        let authorizer = FakeLocationAuthorizer(.always)
        let settings = model(authorizer)
        await settings.setEnabled(true)
        #expect(!settings.isExplaining)
        #expect(settings.preferences.isEnabled)
        #expect(authorizer.requests.isEmpty)
    }

    @Test("Notifications off in the system Settings: on, needs notifications")
    func notificationsOff() async {
        let settings = model(
            FakeLocationAuthorizer(.always), notifications: FakeNotificationCenter(authorization: .denied))
        await settings.setEnabled(true)
        #expect(settings.isExplaining)
        await settings.continueFromExplanation()
        #expect(settings.status == .needsNotifications)
        #expect(settings.needsSystemSettings)
    }

    @Test("Turning off never asks; the count of armed reminders gives too many places")
    func offAndCount() async {
        let authorizer = FakeLocationAuthorizer(.always)
        let settings = model(authorizer, store: InMemoryLocationReminderPreferencesStore(.init(isEnabled: true)))
        await settings.refresh()
        settings.setArmedCount(23)
        #expect(settings.status == .tooManyPlaces(watching: 19, armed: 23))
        await settings.setEnabled(false)
        #expect(settings.status == .off)
        #expect(authorizer.requests.isEmpty)
    }
}
