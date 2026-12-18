import OpenTodoFeatures
import SwiftUI

/// The Settings page Notifications (issue #156; ``SettingsPageContent``, the iPhone sheet
/// and the Mac window): reminders on or off (off by default; turning them on asks for
/// permission the first time) and whether notifications show task titles (on for a new
/// install, off for one used before, TF-2b; without them the lock screen says "Dayline
/// reminder"). Titles apply to every notification of the app, reminders, shared tasks and
/// location reminders, so that switch works with reminders off too. Per device, on
/// ``AppReminders/settings``. Then the count on the app icon (``AppBadgeSettingsSection``,
/// issue #308), and on iPhone Location Reminders (``LocationReminderSettingsSection``, WP-46).
struct ReminderSettingsSection: View {
    let settings: ReminderSettingsModel

    var body: some View {
        Section {
            Toggle(isOn: remindersEnabled) {
                Text("Reminders", tableName: "Reminders")
            }
            .disabled(settings.isRequestingPermission)
            .accessibilityIdentifier("settings-reminders")
            // Also for shared-task and location notifications, so it works with reminders off.
            Toggle(isOn: showsTitles) {
                Text("Show task titles", tableName: "Reminders")
            }
            .accessibilityIdentifier("settings-reminder-titles")
        } footer: {
            if settings.authorization == .denied {
                Text("Notifications for Dayline are off in the system Settings.", tableName: "Reminders")
            } else {
                Text(
                    "Reminders of the next 7 days arrive as notifications once this device has synced. Without titles, they say only “Dayline reminder” and the due time, and notifications about shared tasks say only “A shared task”.",
                    tableName: "Reminders")
            }
        }
        .task { await settings.refreshAuthorization() }
        // The count on the app icon (issue #308).
        AppBadgeSettingsSection(model: AppReminders.shared.badge)
        #if os(iOS)
        // Location reminders fire only on a phone (WP-46); the Mac has no such section.
        LocationReminderSettingsSection(model: AppReminders.shared.location.settings)
        #endif
    }

    private var remindersEnabled: Binding<Bool> {
        Binding {
            settings.preferences.isEnabled
        } set: { isOn in
            Task { await settings.setRemindersEnabled(isOn) }
        }
    }

    private var showsTitles: Binding<Bool> {
        Binding {
            settings.preferences.showsTitles
        } set: { isOn in
            settings.setShowsTitles(isOn)
        }
    }
}

#Preview {
    Form {
        ReminderSettingsSection(settings: AppReminders.shared.settings)
    }
}
