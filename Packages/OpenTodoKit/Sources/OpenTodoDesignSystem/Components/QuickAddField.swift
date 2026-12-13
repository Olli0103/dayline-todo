#if canImport(SwiftUI)
import OpenTodoModel
import SwiftUI

/// One-step capture (docs/design.md principle 1): type a title, press Return or the
/// add button, and the caller gets a ``TaskDraft`` with only a title, so the task
/// lands in the Inbox unless the caller adds a project. A blank title is never
/// submitted. After submitting, the field is cleared for the next task.
///
/// The sheet, popover or bottom accessory around it (and "Discard this task?") belong
/// to the screen.
public struct QuickAddField: View {
    @Binding private var text: String
    private let autofocus: Bool
    private let onSubmit: (TaskDraft) -> Void

    @FocusState private var isFocused: Bool
    @Environment(\.locale) private var locale

    /// - Parameters:
    ///   - text: The title being typed. Owned by the caller so a draft survives
    ///     errors and dismissal.
    ///   - autofocus: Focus the field when it appears (the capture sheet does).
    ///   - onSubmit: Receives the draft. Called only for a non-blank title.
    public init(text: Binding<String>, autofocus: Bool = false, onSubmit: @escaping (TaskDraft) -> Void) {
        _text = text
        self.autofocus = autofocus
        self.onSubmit = onSubmit
    }

    public var body: some View {
        let presentation = QuickAddPresentation(locale: locale)
        let canSave = TaskDraft(title: text).canSave
        HStack(alignment: .center, spacing: 8) {
            TextField(presentation.placeholder, text: $text)
                .focused($isFocused)
                .submitLabel(.done)
                .onSubmit(submit)
                .accessibilityIdentifier("quick-add-field")

            // A standard prominent button (docs/design.md: no custom chrome where a
            // system control exists); the system draws its shape, size, disabled
            // state and Increase Contrast look.
            Button(action: submit) {
                Label(presentation.addActionName, systemImage: "plus")
                    .onAccentLabel()
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.borderedProminent)
            .buttonBorderShape(.circle)
            .controlSize(.large)
            .disabled(!canSave)
            .accessibilityIdentifier("quick-add-button")
        }
        .onAppear {
            if autofocus { isFocused = true }
        }
    }

    private func submit() {
        let draft = TaskDraft(title: text)
        guard draft.canSave else { return }
        onSubmit(TaskDraft(title: draft.trimmedTitle))
        text = ""
    }
}
#endif
