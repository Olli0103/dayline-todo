import OpenTodoFeatures
import SwiftUI

/// The count on the app icon (issue #308), on the Settings page Notifications after the
/// reminders: on by default, per device. On the iPhone the badge needs the notification
/// permission; while it was never asked the section offers to ask (alerts, sounds and
/// badges in one question), and when it is off in the system Settings it says so. The Mac's
/// Dock tile needs no permission. On ``AppReminders/badge``.
struct AppBadgeSettingsSection: View {
    let model: AppBadgeModel

    var body: some View {
        Section {
            Toggle(isOn: showsCount) {
                #if os(macOS)
                Text("Today count in the Dock", tableName: "Reminders")
                #else
                Text("Today count on app icon", tableName: "Reminders")
                #endif
            }
            .disabled(model.isRequestingPermission)
            .accessibilityIdentifier("settings-app-badge")
            if model.preferences.showsCount, model.permission == .notAsked {
                Button {
                    Task { await model.requestPermission() }
                } label: {
                    Text("Allow Notifications", tableName: "Reminders")
                }
                .disabled(model.isRequestingPermission)
                .accessibilityIdentifier("settings-app-badge-allow")
            }
        } footer: {
            if model.preferences.showsCount, model.permission == .denied {
                Text("Badges for Dayline are off in the system Settings.", tableName: "Reminders")
            } else if model.preferences.showsCount, model.permission == .notAsked {
                Text(
                    "The count needs permission for notifications. Dayline asks for alerts, sounds and badges in one question.",
                    tableName: "Reminders")
            } else {
                Text(
                    "Shows how many tasks Today lists, overdue ones included. It changes after every change and sync, and when a new day begins.",
                    tableName: "Reminders")
            }
        }
        .task { await model.refreshPermission() }
    }

    private var showsCount: Binding<Bool> {
        Binding {
            model.preferences.showsCount
        } set: { isOn in
            Task { await model.setShowsCount(isOn) }
        }
    }
}
