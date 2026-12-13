import OpenTodoDesignSystem
import OpenTodoFeatures
import OpenTodoModel
import SwiftUI

#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif

/// Settings › Today & Upcoming › Calendar Events (issue #322), on iPhone and Mac: the
/// switch (off by default), what it does now in words, and the calendars to show. Turning
/// it on is what asks for calendar access, never earlier. Without access the footer says
/// why, with **Allow Calendar Access…** while the system may still ask, or **Open
/// Settings** where only the system Settings can help. Strings in
/// `CalendarEvents.xcstrings`.
///
/// On iPhone the calendars are a page of their own (**Calendars**, "3 of 4"); in the Mac's
/// grouped form they follow the switch, one section per account.
struct CalendarEventsSettingsSection: View {
    let model: CalendarEventsModel

    @Environment(\.openURL) private var openURL

    var body: some View {
        Section {
            Toggle(isOn: isEnabled) {
                Text("Show Calendar Events", tableName: "CalendarEvents")
            }
            .disabled(model.isRequestingAccess)
            .accessibilityIdentifier("settings-calendar-events")
            .task { await model.refresh() }
            if model.status.needsSystemSettings {
                Button {
                    if let url = Self.systemSettingsURL { openURL(url) }
                } label: {
                    Text("Open Settings", tableName: "CalendarEvents")
                }
                .accessibilityIdentifier("settings-calendar-events-open-settings")
            } else if model.status.canAskForAccess {
                Button {
                    Task { await model.askForAccess() }
                } label: {
                    Text("Allow Calendar Access…", tableName: "CalendarEvents")
                }
                .disabled(model.isRequestingAccess)
                .accessibilityIdentifier("settings-calendar-events-allow")
            }
            #if os(iOS)
            if model.preferences.isEnabled, model.access == .fullAccess, !model.calendars.isEmpty {
                NavigationLink {
                    CalendarEventsCalendarsPage(model: model)
                } label: {
                    LabeledContent {
                        Text(
                            "\(model.shownCalendarIDs.count) of \(model.calendars.count)", tableName: "CalendarEvents")
                    } label: {
                        Text("Calendars", tableName: "CalendarEvents")
                    }
                }
                .accessibilityIdentifier("settings-calendar-events-calendars")
            }
            #endif
        } header: {
            #if os(iOS)
            Text("Calendar Events", tableName: "CalendarEvents")
            #endif
        } footer: {
            CalendarEventsStatusText(status: model.status)
                .accessibilityIdentifier("settings-calendar-events-status")
        }
        #if os(macOS)
        if model.preferences.isEnabled, model.access == .fullAccess {
            CalendarEventsCalendarSections(model: model)
        }
        #endif
    }

    /// On while the setting is on.
    private var isEnabled: Binding<Bool> {
        Binding {
            model.preferences.isEnabled
        } set: { isOn in
            Task { await model.setEnabled(isOn) }
        }
    }

    /// The app's page in the system Settings (iPhone), or Privacy & Security › Calendars
    /// (Mac).
    @MainActor static var systemSettingsURL: URL? {
        #if os(iOS)
        URL(string: UIApplication.openSettingsURLString)
        #else
        URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Calendars")
        #endif
    }
}

/// What the setting does now, in words (never shown only by the switch).
struct CalendarEventsStatusText: View {
    let status: CalendarEventsStatus

    var body: some View {
        switch status {
        case .off, .on:
            Text(
                "Your calendars' events appear above your tasks in Today and Upcoming, read-only. Dayline reads them on this device and never sends them anywhere.",
                tableName: "CalendarEvents")
        case .needsAccess(.denied):
            Text(
                "Dayline can't read your calendars: calendar access is off. Allow full access in the system Settings.",
                tableName: "CalendarEvents")
        case .needsAccess(.writeOnly):
            Text(
                "Dayline can only add events, not read them. Allow full access in the system Settings.",
                tableName: "CalendarEvents")
        case .needsAccess(.restricted):
            Text("Calendar access isn't allowed on this device.", tableName: "CalendarEvents")
        case .needsAccess:
            Text("Dayline needs access to your calendars to show their events.", tableName: "CalendarEvents")
        case .noCalendars:
            Text("No calendar is chosen, so no events are shown.", tableName: "CalendarEvents")
        }
    }
}

/// The calendars to show, one section per account, each a switch with the calendar's
/// colour.
struct CalendarEventsCalendarSections: View {
    let model: CalendarEventsModel

    var body: some View {
        ForEach(model.calendarsBySource, id: \.source) { group in
            Section {
                ForEach(group.calendars) { calendar in
                    Toggle(isOn: shown(calendar)) {
                        Label {
                            Text(verbatim: calendar.title)
                        } icon: {
                            ProjectColorDot(calendar.color)
                        }
                    }
                    .accessibilityIdentifier("settings-calendar-\(calendar.id)")
                }
            } header: {
                Text(verbatim: group.source)
            }
        }
    }

    private func shown(_ calendar: DeviceCalendar) -> Binding<Bool> {
        Binding {
            model.isShown(calendar)
        } set: { isShown in
            Task { await model.setShown(isShown, calendarID: calendar.id) }
        }
    }
}

#if os(iOS)
/// Settings › Today & Upcoming › Calendars (iPhone): which calendars' events are shown.
struct CalendarEventsCalendarsPage: View {
    let model: CalendarEventsModel

    var body: some View {
        Form {
            Section {
            } footer: {
                Text(
                    "Choose the calendars whose events appear in Today and Upcoming.", tableName: "CalendarEvents")
            }
            CalendarEventsCalendarSections(model: model)
        }
        .navigationTitle(Text("Calendars", tableName: "CalendarEvents"))
        .navigationBarTitleDisplayMode(.inline)
        .accessibilityIdentifier("settings-calendars")
    }
}
#endif

/// The Privacy page's line for calendar events.
struct CalendarEventsPrivacyRow: View {
    var body: some View {
        LabeledContent {
            Text("Only on this device", tableName: "CalendarEvents")
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text("Calendar events", tableName: "CalendarEvents")
                Text(
                    "Read from this device's calendars to show them in Today and Upcoming. Never sent to your server.",
                    tableName: "CalendarEvents"
                )
                .font(.footnote)
                .foregroundStyle(.secondaryText)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("settings-privacy-calendar-events")
    }
}
