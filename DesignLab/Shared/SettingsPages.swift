import SwiftUI

/// The settings information architecture of docs/ux-concept.md §4. The same pages
/// appear as pushed lists on iPhone (a sheet from the account button) and as tabs of
/// the Mac Settings window (⌘,). Only settings that change real behaviour; the ones
/// that wait for an unbuilt work package say so and are disabled.
enum SettingsPage: String, CaseIterable, Identifiable, Hashable {
    case account
    case sync
    case today
    case quickAdd
    case shortcuts
    case notifications
    case watch
    case appearance
    case privacy
    case help
    case about

    var id: String { rawValue }

    var title: Text {
        switch self {
        case .account: Text(lab: "Account & Server")
        case .sync: Text(lab: "Sync")
        case .today: Text(lab: "Today & Upcoming")
        case .quickAdd: Text(lab: "Quick Add")
        case .shortcuts: Text(lab: "Shortcuts & Siri")
        case .notifications: Text(lab: "Notifications")
        case .watch: Text(lab: "Apple Watch")
        case .appearance: Text(lab: "Appearance")
        case .privacy: Text(lab: "Privacy")
        case .help: Text(lab: "Help")
        case .about: Text(lab: "About")
        }
    }

    var symbol: String {
        switch self {
        case .account: "server.rack"
        case .sync: "arrow.triangle.2.circlepath"
        case .today: "sun.max.fill"
        case .quickAdd: "plus"
        case .shortcuts: "command"
        case .notifications: "bell.badge.fill"
        case .watch: "applewatch"
        case .appearance: "paintbrush.fill"
        case .privacy: "hand.raised.fill"
        case .help: "questionmark"
        case .about: "info"
        }
    }

    var color: Color {
        switch self {
        case .account: .gray
        case .sync: .green
        case .today: .orange
        case .quickAdd: .iris
        case .shortcuts: .pink
        case .notifications: .red
        case .watch: .black
        case .appearance: .indigo
        case .privacy: .blue
        case .help: .teal
        case .about: .gray
        }
    }

    /// The value shown next to the row on iPhone.
    var summary: Text? {
        switch self {
        case .sync: Text(lab: "Up to date")
        case .notifications: Text(lab: "Later")
        case .watch: Text(lab: "Connected")
        default: nil
        }
    }
}

/// The sections of one settings page. Works inside an iPhone `List` and a Mac `Form`.
struct SettingsPageContent: View {
    let page: SettingsPage

    @State private var dayStart = 0
    @State private var showsEvening = true
    @State private var badgesToday = true
    @State private var laterDaysInFull = false
    @State private var newTasksGoTo = 0
    @State private var recognisesDates = true
    @State private var remindersOn = false
    @State private var iconChoice = 0

    var body: some View {
        switch page {
        case .account: account
        case .sync: sync
        case .today: today
        case .quickAdd: quickAdd
        case .shortcuts: shortcuts
        case .notifications: notifications
        case .watch: watch
        case .appearance: appearance
        case .privacy: privacy
        case .help: help
        case .about: about
        }
    }

    @ViewBuilder private var account: some View {
        Section {
            LabeledContent { Text(verbatim: "todo.example.com") } label: { Text(lab: "Server") }
            LabeledContent { Text(lab: "Cloudflare Access, signed in") } label: { Text(lab: "Connection") }
            LabeledContent { Text(verbatim: "OpenTodo 1.15.0") } label: { Text(lab: "Server version") }
        } header: {
            Text(lab: "Server")
        }
        Section {
            LabeledContent { Text(verbatim: "sam@example.com") } label: { Text(lab: "Signed in as") }
            LabeledContent { Text(lab: "Full access") } label: { Text(lab: "API token") }
        } header: {
            Text(lab: "Account")
        }
        Section {
            Button(role: .destructive) {} label: { Text(lab: "Sign Out…") }
        } footer: {
            Text(lab: "Signing out removes this device's copy. Changes that have not reached the server are listed first, so nothing is lost by accident.")
        }
    }

    @ViewBuilder private var sync: some View {
        Section {
            LabeledContent { Text(lab: "Up to date") } label: { Text(lab: "Status") }
            LabeledContent { Text(verbatim: "10:58") } label: { Text(lab: "Last synced") }
            LabeledContent { Text(verbatim: "0") } label: { Text(lab: "Waiting to send") }
            Button {} label: { Text(lab: "Sync Now") }
        }
        Section {
            Button {} label: { Text(lab: "Copy Diagnostics") }
        } header: {
            Text(lab: "Diagnostics")
        } footer: {
            Text(lab: "Versions, sync state and recent error codes. Never tokens or task text.")
        }
    }

    @ViewBuilder private var today: some View {
        Section {
            LabeledContent { Text(verbatim: "00:00") } label: { Text(lab: "Day starts at") }
            Toggle(isOn: $showsEvening) { Text(lab: "This Evening group") }
            Toggle(isOn: $badgesToday) { Text(lab: "Today count on the app icon") }
        } header: {
            Text(lab: "Today")
        } footer: {
            Text(lab: "Day start comes from your OpenTodo account. This Evening needs the evening field in the app's model (WP-27).")
        }
        Section {
            LabeledContent { Text(lab: "Monday") } label: { Text(lab: "Week starts on") }
            Toggle(isOn: $laterDaysInFull) { Text(lab: "Show later days in full") }
        } header: {
            Text(lab: "Upcoming")
        }
    }

    @ViewBuilder private var quickAdd: some View {
        Section {
            Picker(selection: $newTasksGoTo) {
                Text(lab: "The list you're in").tag(0)
                Text(lab: "Inbox").tag(1)
            } label: {
                Text(lab: "New tasks go to")
            }
            Toggle(isOn: $recognisesDates) { Text(lab: "Recognise dates, priorities and #projects") }
        } footer: {
            Text(lab: "While you type, the line goes to your own OpenTodo server to be read. Offline, it is saved as typed.")
        }
        Section {
            Toggle(isOn: .constant(false)) { Text(lab: "Ramble") }
                .disabled(true)
        } footer: {
            Text(lab: "Not available on this server yet (WP-52).")
        }
    }

    @ViewBuilder private var shortcuts: some View {
        Section {
            Label { Text(lab: "Add Task") } icon: { Image(systemName: "plus.circle") }
            Label { Text(lab: "Open Quick Add") } icon: { Image(systemName: "square.and.pencil") }
            Label { Text(lab: "Start Ramble") } icon: { Image(systemName: Symbol.ramble) }
                .foregroundStyle(.secondary)
        } header: {
            Text(lab: "App Shortcuts")
        } footer: {
            Text(lab: "Ask Siri, find them in Spotlight, or put one on the Action Button.")
        }
        Section {
            Text(lab: "1. Open the Shortcuts app on your Mac.")
            Text(lab: "2. Find “Open Quick Add” and choose Get Info.")
            Text(lab: "3. Choose Add Keyboard Shortcut and press your keys, for example ⌃⌥⌘N.")
        } header: {
            Text(lab: "A global shortcut on the Mac")
        } footer: {
            Text(lab: "Quick Entry then opens over any app.")
        }
    }

    @ViewBuilder private var notifications: some View {
        Section {
            Toggle(isOn: $remindersOn) { Text(lab: "Reminders") }
                .disabled(true)
        } footer: {
            Text(lab: "Reminders need push support for this app (WP-40, waiting for the server).")
        }
    }

    @ViewBuilder private var watch: some View {
        Section {
            LabeledContent { Text(lab: "Connected") } label: { Text(lab: "Apple Watch") }
            LabeledContent { Text(verbatim: "10:58") } label: { Text(lab: "Today sent") }
            Button {} label: { Text(lab: "Send Today Now") }
        } footer: {
            Text(lab: "The Watch shows Today, including overdue tasks, and keeps what you add until the iPhone confirms it.")
        }
    }

    @ViewBuilder private var appearance: some View {
        Section {
            Picker(selection: $iconChoice) {
                Text(lab: "Iris").tag(0)
                Text(lab: "Graphite").tag(1)
                Text(lab: "Paper").tag(2)
            } label: {
                Text(lab: "App icon")
            }
        } footer: {
            Text(lab: "Light, dark, clear and tinted versions follow the system. Alternative icons depend on WP-39.")
        }
    }

    @ViewBuilder private var privacy: some View {
        Section {
            LabeledContent { Text(lab: "On this device") } label: { Text(lab: "Search") }
            LabeledContent { Text(lab: "To your server") } label: { Text(lab: "Quick Add text") }
            LabeledContent { Text(lab: "Off") } label: { Text(lab: "Ramble") }
            LabeledContent { Text(lab: "Only when you copy them") } label: { Text(lab: "Diagnostics") }
        } header: {
            Text(lab: "What leaves this device")
        } footer: {
            Text(lab: "Ramble, when available, names the service that processes your voice before the first recording.")
        }
        Section {
            Button(role: .destructive) {} label: { Text(lab: "Remove Local Copy…") }
        }
    }

    @ViewBuilder private var help: some View {
        Section {
            Label { Text(lab: "Getting started") } icon: { Image(systemName: "sparkles") }
            Label { Text(lab: "Keyboard shortcuts") } icon: { Image(systemName: "keyboard") }
            Label { Text(lab: "Connecting through Cloudflare") } icon: { Image(systemName: "network") }
            Label { Text(lab: "Report a problem") } icon: { Image(systemName: "exclamationmark.bubble") }
        }
    }

    @ViewBuilder private var about: some View {
        Section {
            LabeledContent { Text(verbatim: "0.1.0 (1)") } label: { Text(lab: "Version") }
            LabeledContent { Text(verbatim: "OpenTodo 1.15.0") } label: { Text(lab: "Server") }
        }
        Section {
            LabeledContent { Text(verbatim: "MIT") } label: { Text(verbatim: "GRDB.swift") }
        } header: {
            Text(lab: "Licences")
        } footer: {
            Text(lab: "Dayline is a client for OpenTodo servers and part of the OpenTodo organisation on GitHub. Some of its logic is adapted from OpenTodo.")
        }
    }
}
