#if os(macOS)
import Observation
import ServiceManagement
import SwiftUI

/// What ``OpenAtLoginModel`` needs of `SMAppService`, so tests can stand in for it.
@MainActor
protocol LoginItemService {
    var status: SMAppService.Status { get }
    func register() throws
    func unregister() throws
}

extension SMAppService: LoginItemService {}

/// Settings › Shortcuts & Siri on the Mac: Open at Login (audit F-8). The Quick Entry
/// shortcut works only while Dayline is open, so it can open when the user logs in, as the
/// app itself (`SMAppService.mainApp`), which System Settings › Login Items lists.
///
/// The state is System Settings', which the user can change there at any time: it is read
/// again each time Settings shows the section. Until the user allows it there
/// (`requiresApproval`), the switch stays on and a note says where to allow it.
@MainActor
@Observable
final class OpenAtLoginModel {
    private(set) var status: SMAppService.Status
    /// The last change could not be made.
    private(set) var failed = false
    @ObservationIgnored private let service: any LoginItemService

    init(service: any LoginItemService = SMAppService.mainApp) {
        self.service = service
        status = service.status
    }

    /// The switch: on once Dayline is registered, also while it waits for approval.
    var opensAtLogin: Bool {
        get { status == .enabled || status == .requiresApproval }
        set { change(to: newValue) }
    }

    /// Dayline is registered, but System Settings › Login Items has not allowed it yet.
    var needsApproval: Bool { status == .requiresApproval }

    /// Reads the state again: the user may have changed it in System Settings.
    func refresh() {
        status = service.status
    }

    private func change(to opens: Bool) {
        guard opens != opensAtLogin else { return }
        do {
            if opens { try service.register() } else { try service.unregister() }
            failed = false
        } catch {
            failed = true
        }
        refresh()
    }
}

/// The switch, with the note to allow Dayline in System Settings while it waits for that.
struct OpenAtLoginSection: View {
    @State private var model = OpenAtLoginModel()

    var body: some View {
        @Bindable var model = model
        Section {
            Toggle(isOn: $model.opensAtLogin) {
                Text("Open at Login", tableName: "Mac")
            }
            .accessibilityIdentifier("settings-open-at-login")
            if model.needsApproval || model.failed {
                LabeledContent {
                    Button {
                        SMAppService.openSystemSettingsLoginItems()
                    } label: {
                        Text("Open System Settings", tableName: "Mac")
                    }
                } label: {
                    Label {
                        note
                            .fixedSize(horizontal: false, vertical: true)
                    } icon: {
                        Image(systemName: "exclamationmark.triangle")
                            .foregroundStyle(.orange)
                    }
                }
                .accessibilityIdentifier("settings-open-at-login-note")
            }
        } footer: {
            Text("The Quick Entry shortcut works while Dayline is open.", tableName: "Mac")
        }
        // System Settings has the last word: read its state each time Settings shows it,
        // and when the user comes back from System Settings.
        .onAppear { model.refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            model.refresh()
        }
    }

    private var note: Text {
        model.needsApproval
            ? Text("Allow Dayline in System Settings under Login Items.", tableName: "Mac")
            : Text("Dayline couldn't change this. Try it in System Settings under Login Items.", tableName: "Mac")
    }
}
#endif
