import OpenTodoFeatures
import SwiftUI

/// Settings › Notifications › Shared Tasks (issue #159, T5): three switches, off by
/// default, per device (upstream docs/assignment-notifications.md v1.15.0: "Each device
/// decides for itself, and both are off until you turn them on"). Turning one on asks for
/// notification permission the first time. The footer says that they arrive only when
/// this device syncs: there is no push.
struct TeamNotificationSettingsSection: View {
    let settings: TeamNotificationSettingsModel

    var body: some View {
        Section {
            Toggle(isOn: binding(.assignedToMe)) {
                Text("Assigned to me", tableName: "TeamNotifications")
            }
            .accessibilityIdentifier("settings-team-assigned")
            Toggle(isOn: binding(.completedOrReopened)) {
                Text("Completed or reopened", tableName: "TeamNotifications")
            }
            .accessibilityIdentifier("settings-team-completed")
            Toggle(isOn: binding(.comments)) {
                Text("Comments on my tasks", tableName: "TeamNotifications")
            }
            .accessibilityIdentifier("settings-team-comments")
        } header: {
            Text("Shared Tasks", tableName: "TeamNotifications")
        } footer: {
            if settings.authorization == .denied {
                Text("Notifications for Dayline are off in the system Settings.", tableName: "TeamNotifications")
            } else {
                Text(
                    "When someone else assigns you a task, completes or reopens a task assigned to you, or comments on a task assigned to you or created by you. They arrive when this device syncs, at most one per task every five minutes.",
                    tableName: "TeamNotifications")
            }
        }
        .disabled(settings.isRequestingPermission)
        .task { await settings.refreshAuthorization() }
    }

    private func binding(_ item: TeamNotificationSettingsModel.Switch) -> Binding<Bool> {
        Binding {
            settings.isOn(item)
        } set: { isOn in
            Task { await settings.set(item, isOn: isOn) }
        }
    }
}
