import OpenTodoDesignSystem
import OpenTodoFeatures
import SwiftUI

// Labs in Settings › About (docs/labs-access.md), on iPhone and Mac. Nothing here shows in
// a build without the owner's key, and nothing shows before five taps on the version.
// Texts: the `LabsAccess` String Catalog.

extension View {
    /// On the version row: five taps reveal the Labs section. Without the owner's key the
    /// row is left as it is.
    @ViewBuilder
    func revealsLabsAccess(gate: LabsAccessGate = .shared) -> some View {
        if gate.isProvisioned {
            contentShape(.rect)
                .onTapGesture(count: 5) { gate.reveal() }
        } else {
            self
        }
    }
}

/// The Labs section of the About page: while locked (and revealed) the request code and a
/// field for the unlock code; while unlocked the expiry, the switch and the button of the
/// Multi-Server Lab, and Lock Labs.
struct LabsAccessSection: View {
    var gate = LabsAccessGate.shared

    /// Names this view as the lab's presenter (``LabsAccessGate/multiServerLabPresenter``).
    @State private var presenter = UUID()
    @State private var codeText = ""
    @State private var refusal: LabsAccessGate.Refusal?
    @State private var copied = false
    @Environment(\.locale) private var locale
    @Environment(\.calendar) private var calendar

    var body: some View {
        if case let .unlocked(expires, _) = gate.access {
            unlockedSection(expires: expires)
        } else if gate.isRevealed, let challenge = gate.challenge {
            lockedSection(challenge: challenge)
        }
    }

    // MARK: Unlocked

    private func unlockedSection(expires: Date) -> some View {
        Section {
            LabeledContent {
                let style = Date.FormatStyle(
                    date: .abbreviated, time: .shortened, locale: locale, calendar: calendar,
                    timeZone: calendar.timeZone)
                Text("Until \(expires.formatted(style))", tableName: "LabsAccess")
            } label: {
                Text("Access", tableName: "LabsAccess")
            }
            .accessibilityIdentifier("labs-access-expiry")
            if gate.grantsMultiServer {
                Toggle(isOn: multiServerEnabled) {
                    Text("Multi-Server Lab", tableName: "LabsAccess")
                }
                .accessibilityIdentifier("labs-multi-server-toggle")
                if gate.isMultiServerEnabled {
                    Button {
                        gate.presentMultiServerLab(from: presenter)
                    } label: {
                        Text("Open Multi-Server Lab", tableName: "LabsAccess")
                    }
                    .accessibilityIdentifier("labs-multi-server-open")
                    // On this row, so the lab closes with it when Labs locks or expires.
                    .sheet(isPresented: isPresentingMultiServerLab) {
                        LabsMultiServerLabHost(gate: gate)
                    }
                }
            }
            Button(role: .destructive) {
                codeText = ""
                refusal = nil
                gate.lock()
            } label: {
                Text("Lock Labs", tableName: "LabsAccess")
            }
            .accessibilityIdentifier("labs-lock")
        } header: {
            Text("Labs", tableName: "LabsAccess")
        } footer: {
            Text(
                "Experimental features for invited testers. They can change or stop working at any time. “Lock Labs” hides them again on this device.",
                tableName: "LabsAccess")
        }
    }

    private var multiServerEnabled: Binding<Bool> {
        Binding {
            gate.isMultiServerEnabled
        } set: { isEnabled in
            gate.setMultiServerEnabled(isEnabled)
        }
    }

    private var isPresentingMultiServerLab: Binding<Bool> {
        Binding {
            gate.multiServerLabPresenter == presenter
        } set: { isPresented in
            if !isPresented {
                gate.dismissMultiServerLab(from: presenter)
            }
        }
    }

    // MARK: Locked

    private func lockedSection(challenge: LabsChallenge) -> some View {
        Section {
            LabeledContent {
                Text(verbatim: challenge.text)
                    .monospaced()
                    .textSelection(.enabled)
            } label: {
                Text("Request code", tableName: "LabsAccess")
            }
            .accessibilityIdentifier("labs-request-code")
            Button {
                Task { await copy(challenge) }
            } label: {
                if copied {
                    Label {
                        Text("Copied", tableName: "LabsAccess")
                    } icon: {
                        Image(systemName: "checkmark")
                    }
                } else {
                    Text("Copy Request Code", tableName: "LabsAccess")
                }
            }
            .accessibilityIdentifier("labs-copy-request-code")
            TextField(text: $codeText, axis: .vertical) {
                Text("Unlock code", tableName: "LabsAccess")
            }
            .monospaced()
            .autocorrectionDisabled()
            #if os(iOS)
            .textInputAutocapitalization(.characters)
            .keyboardType(.asciiCapable)
            #endif
            .accessibilityIdentifier("labs-unlock-code")
            Button {
                refusal = gate.unlock(with: codeText)
                if refusal == nil {
                    codeText = ""
                }
            } label: {
                Text("Unlock", tableName: "LabsAccess")
            }
            .disabled(codeText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            .accessibilityIdentifier("labs-unlock")
            if let refusal = refusal ?? gate.notice {
                refusal.text
                    .foregroundStyle(.secondaryText)
                    .accessibilityIdentifier("labs-refusal")
            }
        } header: {
            Text("Labs", tableName: "LabsAccess")
        } footer: {
            Text(
                "Send the request code to the developer. The unlock code you get back works only on this installation and until its expiry date.",
                tableName: "LabsAccess")
        }
    }

    private func copy(_ challenge: LabsChallenge) async {
        SettingsPasteboard.copy(challenge.text)
        copied = true
        AccessibilityNotification.Announcement(String(localized: "Request code copied", table: "LabsAccess")).post()
        try? await Task.sleep(for: TransientUIDuration.acknowledgementForLaunch)
        copied = false
    }
}

extension LabsAccessGate.Refusal {
    fileprivate var text: Text {
        switch self {
        case .malformed:
            Text("This isn't a complete unlock code. Paste it exactly as you received it.", tableName: "LabsAccess")
        case .notForThisInstallation:
            Text("This unlock code isn't valid for this installation.", tableName: "LabsAccess")
        case .expired:
            Text("Your Labs access has expired. Ask for a new unlock code.", tableName: "LabsAccess")
        }
    }
}

/// The sheet of the Multi-Server Lab: `MultiServerLabView()` (App/Shared/Labs), and on the
/// Mac a Done button below it, as a Mac sheet has no other way out. It shows the lab only
/// while the gate allows it; the sheet itself closes when Labs locks or expires.
private struct LabsMultiServerLabHost: View {
    let gate: LabsAccessGate

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        Group {
            if gate.isMultiServerLabAvailable {
                MultiServerLabView()
            }
        }
        #if os(macOS)
        .frame(minWidth: 560, maxWidth: .infinity, minHeight: 420, maxHeight: .infinity)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            HStack {
                Spacer()
                Button {
                    dismiss()
                } label: {
                    Text("Done", tableName: "LabsAccess")
                }
                .keyboardShortcut(.cancelAction)
                .accessibilityIdentifier("labs-multi-server-done")
            }
            .padding()
            .background(.bar)
        }
        #endif
        .appAccent()
    }
}
