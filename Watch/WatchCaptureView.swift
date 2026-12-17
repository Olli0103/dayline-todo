import OpenTodoDesignSystem
import OpenTodoModel
import OpenTodoWatchBridge
import SwiftUI

/// System text input returns a draft. Only the confirmation page queues a command.
///
/// The dictated words are read for a date and a time on the Watch (issue #350,
/// ``WatchDictation``): "Call the plumber tomorrow at 3pm" is reviewed as "Call the
/// plumber" with "Tomorrow, 15:00" below it. The × on the date keeps every word as the
/// title, without a date.
struct WatchCaptureView: View {
    /// Reads the dictated text: the title, and the date and time its words name.
    var read: @MainActor (String) -> WatchDictation = { WatchDictation(line: $0) }
    /// The account's day start, for "Today" and "Tomorrow" on the review page.
    var dayStartMinutes = 0
    /// The task is for no account: the Watch knows none yet, or the iPhone left the one open
    /// when the capture began. It waits on the Watch ("Not assigned yet").
    var isUnassigned = false
    /// Queues the task, or says why not. Then the page stays, with the words and the reason.
    let onAdd: @MainActor (WatchDictation) -> WatchCaptureRefusal?

    @Environment(\.dismiss) private var dismiss
    @State private var path: [WatchDictation] = []
    @State private var refusal: WatchCaptureRefusal?

    var body: some View {
        NavigationStack(path: $path) {
            WatchCaptureEntry { text in
                let dictation = read(text)
                if TaskDraft(title: dictation.line).canSave { path = [dictation] }
            }
            .navigationTitle(Text("New task"))
            .navigationDestination(for: WatchDictation.self) { dictation in
                WatchCaptureConfirmation(
                    dictation: dictation, dayStartMinutes: dayStartMinutes, isUnassigned: isUnassigned,
                    add: { reviewed in
                        refusal = onAdd(reviewed)
                        if refusal == nil { dismiss() }
                    }
                )
                .navigationTitle(Text("Review task"))
                .alert(
                    Text("Task not added"),
                    isPresented: Binding(get: { refusal != nil }, set: { if !$0 { refusal = nil } }),
                    presenting: refusal
                ) { _ in
                    Button("OK", role: .cancel) {}
                } message: { refusal in
                    Text(Self.reason(refusal))
                }
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", role: .cancel) { dismiss() }
                }
            }
        }
    }

    private static func reason(_ refusal: WatchCaptureRefusal) -> LocalizedStringResource {
        switch refusal {
        case .blank: "The title is empty."
        case .tooLong: "The text is too long for a title. Dictate a shorter one."
        case .signedOut: "Signed out on iPhone"
        }
    }
}

struct WatchCaptureEntry: View {
    let onSubmit: (String) -> Void

    var body: some View {
        TextFieldLink(prompt: Text("Task title")) {
            WatchButtonLabel("Task title", systemImage: "square.and.pencil")
        } onSubmit: { title in
            onSubmit(title)
        }
        .watchButtonBorder()
    }
}

struct WatchCaptureConfirmation: View {
    let dictation: WatchDictation
    var dayStartMinutes = 0
    var isUnassigned = false
    /// Adds what is on the page: with the date, or with every word as the title.
    let add: (WatchDictation) -> Void

    /// The user removed the recognised date: its words stay in the title.
    @State private var keepsWordsAsText = false

    private var reviewed: WatchDictation {
        keepsWordsAsText ? dictation.keepingWordsAsText : dictation
    }

    var body: some View {
        ScrollView {
            WatchCaptureConfirmationContent(
                title: reviewed.title, due: reviewed.due, dayStartMinutes: dayStartMinutes,
                isUnassigned: isUnassigned,
                removeDate: { keepsWordsAsText = true },
                add: { add(reviewed) })
        }
    }
}

/// What the review page scrolls: the title, the date and time its words named (issue
/// #350), and Add to Inbox. A view of its own because the Watch snapshot tests draw it
/// with `ImageRenderer`, which draws nothing for a `ScrollView`.
struct WatchCaptureConfirmationContent: View {
    let title: String
    /// The recognised due date; `nil` for none.
    var due: Due?
    var dayStartMinutes = 0
    /// There is no Inbox to name yet: the button only says that the task is saved.
    var isUnassigned = false
    /// The × on the date; `nil` for none.
    var removeDate: (() -> Void)?
    let add: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(verbatim: title)
                .watchKeepsWordsWhole(title)
                .font(.headline)
                .fixedSize(horizontal: false, vertical: true)
                // The dictated words: hidden in Always On (audit G-5).
                .privacySensitive()
            if let due {
                WatchCaptureDueRow(due: due, dayStartMinutes: dayStartMinutes, remove: removeDate)
            }
            Button(action: add) {
                Group {
                    if isUnassigned {
                        WatchButtonLabel("Save on Watch", systemImage: "applewatch")
                    } else {
                        WatchButtonLabel("Add to Inbox", systemImage: "tray.and.arrow.down")
                    }
                }
                // On the accent fill (audit H-10): black where white is too faint.
                .onAccentLabel()
            }
            .buttonStyle(.borderedProminent)
            // At the accessibility sizes the label takes several lines (the symbol, then
            // "Zum Eingang / hinzufügen"), and a whole word on the last one runs into the
            // capsule's round corner and out of the button. A rounded rectangle keeps every
            // line inside (issue #371).
            .watchButtonBorder()
            .handGestureShortcut(.primaryAction)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// The date and time a dictated task gets, in the words the iPhone's rows use
/// (``DuePresentation``: "Tomorrow, 15:00"), with a × that keeps the words as text.
struct WatchCaptureDueRow: View {
    let due: Due
    var dayStartMinutes = 0
    let remove: (() -> Void)?

    @Environment(\.locale) private var locale
    @Environment(\.calendar) private var calendar
    @Environment(\.watchReferenceTime) private var referenceTime

    var body: some View {
        let presentation = DuePresentation(
            due: due, now: referenceTime ?? Date(), calendar: calendar, locale: locale,
            dayStartMinutes: dayStartMinutes)
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Label {
                Text(verbatim: presentation.displayText)
                    .watchKeepsWordsWhole(presentation.displayText)
                    .fixedSize(horizontal: false, vertical: true)
            } icon: {
                Image(systemName: "calendar")
            }
            .foregroundStyle(.tint)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: presentation.accessibilityLabel))
            Spacer(minLength: 0)
            if let remove {
                Button(action: remove) {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("Remove date"))
                .accessibilityHint(Text("Its words stay in the title"))
            }
        }
        .font(.subheadline)
    }
}

#Preview {
    WatchCaptureView(read: { WatchDictation($0, now: Date(), calendar: .current) }, onAdd: { _ in nil })
}
