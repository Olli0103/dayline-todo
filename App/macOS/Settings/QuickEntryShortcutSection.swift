#if os(macOS)
import AppKit
import OpenTodoDesignSystem
import OpenTodoFeatures
import SwiftUI

/// Settings › Shortcuts & Siri on the Mac: the keyboard shortcut that opens Quick Entry from
/// any app (issue #309), recorded here. ⌃⌥⌘Space until the user records another one or
/// clears it; Restore Default brings it back (``QuickEntryShortcutModel/defaultShortcut``).
///
/// Click the field, then press the keys: at least two of ⌃, ⌥ and ⌘ with a key. Esc stops
/// recording and keeps the previous shortcut; Delete removes it. A shortcut macOS, Dayline
/// or another app already uses is refused with the reason, and the field keeps waiting.
/// While it waits, the keys typed in this window go to the field only
/// (``ShortcutRecorderMonitor``), and the current shortcut is off, so pressing it again
/// records it. Going to another window or app stops recording and keeps the previous shortcut.
struct QuickEntryShortcutSection: View {
    let model: QuickEntryShortcutModel

    @State private var monitor = ShortcutRecorderMonitor()
    @State private var host = HostWindow()

    var body: some View {
        Section {
            LabeledContent {
                HStack(spacing: 8) {
                    recorder
                    if model.shortcut != nil, !model.isRecording {
                        Button {
                            model.clear()
                        } label: {
                            Text("Clear", tableName: "Settings")
                        }
                        .accessibilityIdentifier("settings-quick-entry-shortcut-clear")
                    }
                    if model.canRestoreDefault, !model.isRecording {
                        Button {
                            model.restoreDefault()
                        } label: {
                            Text("Restore Default", tableName: "Settings")
                        }
                        .accessibilityIdentifier("settings-quick-entry-shortcut-default")
                    }
                }
            } label: {
                Text("Open Quick Entry", tableName: "Settings")
            }
            if let problem = model.problem {
                Label {
                    problemText(problem)
                        .fixedSize(horizontal: false, vertical: true)
                } icon: {
                    Image(systemName: "exclamationmark.triangle")
                        .foregroundStyle(.orange)
                }
                .accessibilityIdentifier("settings-quick-entry-shortcut-problem")
            }
        } header: {
            Text("Keyboard shortcut", tableName: "Settings")
        } footer: {
            Text(
                "Press the shortcut in any app to open Quick Entry. While recording, Esc stops and Delete removes the shortcut.",
                tableName: "Settings")
        }
        .onDisappear { monitor.cancel() }
    }

    /// The field: the shortcut, "Type Shortcut" while recording, or "Record Shortcut".
    private var recorder: some View {
        Button {
            if model.isRecording {
                monitor.cancel()
            } else {
                monitor.begin(model, in: host.window)
                guard model.isRecording else { return }
                // Announce what to do, since the field's text changes under the pointer.
                AccessibilityNotification.Announcement(
                    String(localized: "Type the shortcut", table: "Settings")
                ).post()
            }
        } label: {
            Group {
                if model.isRecording {
                    Text("Type the shortcut", tableName: "Settings")
                        .foregroundStyle(.secondaryText)
                } else if let shortcut = model.shortcut {
                    Text(verbatim: shortcut.displayString)
                        .monospacedDigit()
                } else {
                    Text("Record Shortcut", tableName: "Settings")
                }
            }
            .frame(minWidth: 140)
        }
        .background { HostWindowReader(host: host).accessibilityHidden(true) }
        .accessibilityLabel(accessibilityLabel)
        // Voice Control: the field's text as shown, then what it does (issue #413).
        .accessibilityInputLabels(inputLabels)
        .accessibilityIdentifier("settings-quick-entry-shortcut")
    }

    private var inputLabels: [Text] {
        if model.isRecording { return [Text("Type the shortcut", tableName: "Settings")] }
        let record = Text("Record Shortcut", tableName: "Settings")
        guard let shortcut = model.shortcut else { return [record] }
        return [Text(verbatim: shortcut.displayString), record]
    }

    private var accessibilityLabel: Text {
        if model.isRecording { return Text("Type the shortcut", tableName: "Settings") }
        guard let shortcut = model.shortcut else { return Text("Record Shortcut", tableName: "Settings") }
        return Text("Keyboard shortcut: \(shortcut.displayString)", tableName: "Settings")
    }

    /// The text for a ``GlobalShortcutProblem/messageKey``, as literals so Xcode keeps them in
    /// the catalog; `QuickEntryShortcutTests` (Linux) checks that each key is there.
    private func problemText(_ problem: GlobalShortcutProblem) -> Text {
        switch problem {
        case .needsTwoModifiers:
            Text(
                "Use at least two of ⌃, ⌥ and ⌘, so the shortcut doesn't type a character or start a menu command.",
                tableName: "Settings")
        case .usedByDayline: Text("A Dayline menu command uses this shortcut.", tableName: "Settings")
        case .inUse: Text("Another app already uses this shortcut. Choose another one.", tableName: "Settings")
        case let .usedBySystem(use):
            switch use {
            case .finderSearch:
                Text("macOS uses this shortcut to open a Finder search window.", tableName: "Settings")
            case .inputSources: Text("macOS uses this shortcut to switch input sources.", tableName: "Settings")
            case .emojiAndSymbols: Text("macOS uses this shortcut for Emoji & Symbols.", tableName: "Settings")
            case .lockScreen: Text("macOS uses this shortcut to lock the screen.", tableName: "Settings")
            case .forceQuit: Text("macOS uses this shortcut to force quit apps.", tableName: "Settings")
            case .dock: Text("macOS uses this shortcut to show and hide the Dock.", tableName: "Settings")
            case .fullScreen: Text("Apps use this shortcut for full screen.", tableName: "Settings")
            case .hideOthers: Text("Apps use this shortcut to hide other apps.", tableName: "Settings")
            case .screenshots: Text("macOS uses this shortcut for screenshots.", tableName: "Settings")
            case .accessibility:
                Text("macOS uses this shortcut for an accessibility feature.", tableName: "Settings")
            }
        }
    }
}
#endif
