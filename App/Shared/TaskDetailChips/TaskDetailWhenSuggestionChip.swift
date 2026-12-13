import OpenTodoDesignSystem
import OpenTodoFeatures
import OpenTodoModel
import SwiftUI

/// The task detail's suggestion for a date or time typed into the title (issue #350;
/// docs/design.md "View and edit details"): a chip below the title, "Set When:
/// Fri 14:00?". A tap sets When as one undoable step (``TaskDetailModel/applyWhenSuggestion(calendar:)``);
/// its × hides it. The title is never changed. Shown on iPhone and Mac while Settings ›
/// Quick Add › recognition is on (``QuickAddRecognitionPreference``), and only for words
/// typed in this visit (``TaskDetailModel/whenSuggestion(calendar:)``).
///
/// The chip says the date as the When chip will say it (``DuePresentation``). VoiceOver
/// reads it with the full date and says that the title stays.
///
/// At the accessibility text sizes the chip's words wrap (four lines at the largest
/// size), and the chip is a rounded rectangle (``Chip``, issue #428). There its symbol is
/// part of the text, as large as the words, and its × follows the text size too; in a
/// column of their own the symbol and the × stopped growing at the first accessibility
/// size and looked lost beside four lines of text.
struct TaskDetailWhenSuggestionChip: View {
    let model: TaskDetailModel

    @AppStorage(QuickAddRecognitionPreference.key) private var isRecognitionOn =
        QuickAddRecognitionPreference.defaultValue
    @Environment(\.calendar) private var calendar
    @Environment(\.locale) private var locale
    /// The account's day start: "Today" is the Today list's.
    @Environment(\.accountDayStartMinutes) private var dayStartMinutes
    /// The snapshot tests' fixed time (issue #252); `nil` in the app.
    @Environment(\.fixedNow) private var fixedNow
    /// The accent the user chose (issue #296), as the When chip's tint.
    @Environment(\.accentColorChoice) private var accent
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private static let symbol = "calendar.badge.plus"

    var body: some View {
        if isRecognitionOn, let suggestion = model.whenSuggestion(calendar: calendar) {
            let presentation = DuePresentation(
                due: suggestion.due, now: fixedNow ?? Date(), calendar: calendar, locale: locale, isCompleted: false,
                dayStartMinutes: dayStartMinutes)
            let dismiss = ChipClear(
                label: Text("Dismiss suggestion", tableName: "TaskDetail"),
                identifier: "task-detail-when-suggestion-dismiss"
            ) {
                model.dismissWhenSuggestion(calendar: calendar)
            }
            // The × follows the text at every size; its column keeps its width.
            Chip(tint: accent.dynamicColor, clear: dismiss, clearSymbolLimit: .accessibility5) {
                Button {
                    Task { await model.applyWhenSuggestion(calendar: calendar) }
                } label: {
                    if dynamicTypeSize.isAccessibilitySize {
                        InlineSymbolChipLabel(title: inlineTitle(presentation.displayText))
                    } else {
                        ChipLabel(
                            title: Text("Set When: \(presentation.displayText)?", tableName: "TaskDetail"),
                            symbol: Self.symbol, symbolStyle: .tint)
                    }
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("Set When: \(presentation.accessibilityLabel)?", tableName: "TaskDetail"))
                // Voice Control: the chip's text as shown (issue #413).
                .accessibilityInputLabels([Text("Set When: \(presentation.displayText)?", tableName: "TaskDetail")])
                .accessibilityHint(
                    Text("Uses the date in the title. The title stays as it is.", tableName: "TaskDetail")
                )
                .accessibilityActions {
                    Button(action: dismiss.action) {
                        dismiss.label
                    }
                }
                .accessibilityIdentifier("task-detail-when-suggestion")
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// The chip's words with its symbol as their first character, in the accent the chip
    /// is tinted with ("Set When: Fri, 14:00?" after the calendar symbol).
    private func inlineTitle(_ when: String) -> Text {
        let symbol = Text(Image(systemName: Self.symbol)).foregroundStyle(accent.dynamicColor)
        return Text("\(symbol) Set When: \(when)?", tableName: "TaskDetail")
    }
}
