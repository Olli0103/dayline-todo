#if os(iOS)
import OpenTodoDesignSystem
import OpenTodoFeatures
import SwiftUI
import UIKit

/// Settings › Notifications › Location Reminders (WP-46, issue #93; iPhone and iPad): the
/// switch "On this phone" (off by default), what it does now in words, and Open Settings
/// when the fix is in the system Settings. Turning it on shows the explanation first
/// (``LocationReminderExplanation``), then the system asks for location access. Strings in
/// `LocationReminders.xcstrings`, whose English and German texts say "this device" and name
/// no system, as the keys' "iPhone" and "iOS" don't hold on iPad (audit U3).
struct LocationReminderSettingsSection: View {
    let model: LocationReminderSettingsModel
    @Environment(\.openURL) private var openURL

    var body: some View {
        Section {
            Toggle(isOn: isEnabled) {
                Text("On this phone", tableName: "LocationReminders")
            }
            .disabled(model.isRequestingPermission)
            .accessibilityIdentifier("settings-location-reminders")
            // On the switch's row, not on the Section: a List spreads a Section's modifiers
            // over its rows, which would attach the sheet more than once.
            .sheet(isPresented: isExplaining) {
                LocationReminderExplanation(model: model)
            }
            .task { await model.refresh() }
            if model.needsSystemSettings {
                Button {
                    if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                } label: {
                    Text("Open Settings", tableName: "LocationReminders")
                }
                .accessibilityIdentifier("settings-location-open-settings")
            } else if case .needsAlways = model.status {
                Button {
                    Task { await model.askAgain() }
                } label: {
                    Text("Allow Location Access…", tableName: "LocationReminders")
                }
                .disabled(model.isRequestingPermission)
                .accessibilityIdentifier("settings-location-allow")
            }
        } header: {
            Text("Location Reminders", tableName: "LocationReminders")
        } footer: {
            LocationReminderStatusText(status: model.status)
                .accessibilityIdentifier("settings-location-status")
        }
    }

    /// On while the setting is on, and while the explanation is up after the user turned
    /// it on: the switch shows what the user did until Not Now turns it back off.
    private var isEnabled: Binding<Bool> {
        Binding {
            model.preferences.isEnabled || model.isExplaining
        } set: { isOn in
            Task { await model.setEnabled(isOn) }
        }
    }

    private var isExplaining: Binding<Bool> {
        Binding {
            model.isExplaining
        } set: { isShown in
            if !isShown { model.cancelExplanation() }
        }
    }
}

/// What the setting does now, in words (status is never shown only by the switch).
struct LocationReminderStatusText: View {
    let status: LocationReminderStatus

    var body: some View {
        switch status {
        case .off:
            Text(
                "Reminders when you arrive at a place or leave it fire on this iPhone. Your position stays on this iPhone.",
                tableName: "LocationReminders")
        case .needsAlways(.denied):
            Text(
                "Nothing is watched: location access for Dayline is off. Allow “Always” in the system Settings.",
                tableName: "LocationReminders")
        case .needsAlways(.restricted):
            Text("Nothing is watched: location access is not allowed on this iPhone.", tableName: "LocationReminders")
        case .needsAlways:
            Text(
                "Nothing is watched: location reminders need location access “Always”. With “While Using the App” they can't fire while Dayline is closed.",
                tableName: "LocationReminders")
        case .needsNotifications:
            Text(
                "Nothing is watched: notifications for Dayline are off in the system Settings.",
                tableName: "LocationReminders")
        case .on(watching: 0):
            Text("On. No location reminder to watch yet.", tableName: "LocationReminders")
        case let .on(watching):
            Text("On. Watching \(watching) places.", tableName: "LocationReminders")
        case let .tooManyPlaces(watching, armed):
            Text(
                "On. Watching the \(watching) nearest of \(armed) places; they are picked again when you travel.",
                tableName: "LocationReminders")
        }
    }
}

/// What location reminders use the location for, shown when the switch is turned on and
/// before iOS asks (upstream docs/location-reminders.md: "Turning it on first explains what
/// the location is used for, then asks for location access").
struct LocationReminderExplanation: View {
    let model: LocationReminderSettingsModel

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Image(systemName: "location.circle.fill")
                        .font(.system(size: 56))
                        .foregroundStyle(.tint)
                        .accessibilityHidden(true)
                    Text("Reminders at a place", tableName: "LocationReminders")
                        .font(.title2.bold())
                        .accessibilityAddTraits(.isHeader)
                    Text(
                        "Dayline can remind you when you arrive at a place or leave it, like “Buy stamps” when you get to the post office.",
                        tableName: "LocationReminders")
                    Text(
                        "For that, this iPhone watches the places of your location reminders: at most 19 at a time, the nearest to where you are. When iOS asks, choose “Allow While Using App”, then “Change to Always Allow”. With “While Using the App” only, nothing is watched.",
                        tableName: "LocationReminders")
                    Label {
                        Text(
                            "Your position stays on this iPhone. It is never sent to your server, never logged and never part of diagnostics.",
                            tableName: "LocationReminders")
                    } icon: {
                        Image(systemName: "lock.fill")
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding()
            }
            .safeAreaInset(edge: .bottom) {
                VStack(spacing: 8) {
                    Button {
                        Task { await model.continueFromExplanation() }
                    } label: {
                        Text("Continue", tableName: "LocationReminders")
                            .onAccentLabel()
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.glassProminent)
                    .controlSize(.large)
                    .disabled(model.isRequestingPermission)
                    .accessibilityIdentifier("location-explanation-continue")
                    Button {
                        model.cancelExplanation()
                    } label: {
                        Text("Not Now", tableName: "LocationReminders")
                            .frame(maxWidth: .infinity)
                    }
                    .controlSize(.large)
                    .disabled(model.isRequestingPermission)
                    .accessibilityIdentifier("location-explanation-not-now")
                }
                .padding()
            }
        }
        .interactiveDismissDisabled(model.isRequestingPermission)
        // Contained, so the sheet's identifier never replaces its buttons' own.
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("location-explanation")
    }
}

/// The Privacy page's line for location reminders (iPhone and iPad: "Only on this device").
struct LocationPrivacyRow: View {
    var body: some View {
        LabeledContent {
            Text("Only on this iPhone", tableName: "LocationReminders")
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text("Your location", tableName: "LocationReminders")
                Text(
                    "Used for location reminders only. Never sent to your server, never logged, not in diagnostics.",
                    tableName: "LocationReminders"
                )
                .font(.footnote)
                .foregroundStyle(.secondaryText)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("settings-privacy-location")
    }
}
#endif
