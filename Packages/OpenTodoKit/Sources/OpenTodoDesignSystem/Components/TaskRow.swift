#if canImport(SwiftUI)
import OpenTodoModel
import SwiftUI

/// One task in a list (docs/design.md "Task row"), on iPhone and Mac: the completion
/// circle, the full title (never truncated, at any text size), and one quiet metadata
/// line with due date, deadline, project, labels and sync status.
///
/// - A task with notes shows their start under the title: one muted line of plain text,
///   cut with "…" (``NotesPreview``, owner decision of 2026-12-11). Only when the task
///   has notes; the full notes are in the task's detail.
/// - Completing is its own control (``CompletionButton``), tinted for priority 1 and
///   2; opening details is the list's job (`NavigationLink` on iPhone, selection on
///   the Mac).
/// - Completing from the row (the circle or VoiceOver's "Complete") fills the circle,
///   strikes the title through and calls `onToggleCompletion` at once, so the completion
///   is saved on the tap (issue #36); the list animates the row out once it has it. The
///   success haptic is the list's, once the completion is stored: the row's circle plays
///   none, so a write that fails never sounds like success. With Reduce Motion the
///   circle cross-fades and the row leaves without motion. Reopening is immediate.
/// - The metadata line leaves out what the list already says (``TaskRowContext``):
///   in Today a due today shows only its time, inside a project its tasks show no
///   project, under an Upcoming day the date is left out.
/// - A task without a due date shows its time sector in the due date's place ("This
///   week", "Week 47", ``SectorPresentation``, issue #188). A carried-over sector ("From
///   week 43") is secondary text like any other: quiet, never the overdue colour. "This
///   week" follows the account's first day of the week (``EnvironmentValues/accountFirstWeekday``).
/// - "Today", "Yesterday" and "Overdue" count from the account's day start
///   (``EnvironmentValues/accountDayStartMinutes``), as the lists do.
/// - A deadline as `flag.checkered` with its day ("Deadline in 3 days",
///   ``DeadlinePresentation``): orange today and tomorrow, the overdue red once it has
///   passed. Under its own Upcoming day it only says "Deadline".
/// - Project as its colour dot (``ProjectColorDot``) and name; in a shared project, the
///   member the task is assigned to (not the user) with a person symbol (issue #159);
///   labels as at most two chips, then "+n". The dot keeps the user's colour on a selected row: it is
///   decoration next to the name, which says the same.
/// - Information text (project, labels, a due date or deadline that is not overdue,
///   priority text, a done title) is ``SecondaryText``, at least 4.5:1.
/// - Selection (the Mac list): every colour gives way to the selected-row foreground
///   on the selection fill, and on the grey fill of an inactive list's selection when
///   `isSelected` is set (``RowTint``); VoiceOver adds "selected".
/// - With Differentiate Without Color the metadata line also says "P1" / "P2".
/// - Content sits on the list's system background: no glass, no material.
/// - VoiceOver reads the row as one element in the order title, notes preview, due,
///   deadline, project, labels, priority, status (``TaskRowPresentation``); the notes
///   preview is left out when it only repeats the title. "Complete" / "Mark as not done"
///   and, for a failed change, "Retry" are named custom actions.
/// - Voice Control names the row by its title, and a long title also by its first words
///   ("Tap Renew passport"), not by the whole spoken label (``TaskRowPresentation/inputLabels``).
/// - The metadata items sit side by side while they fit; an item that doesn't fit
///   moves to the next line as a whole (``MetadataFlowLayout``), so no word is broken
///   (issue #187: "Thurs-day" on iPhone Duo's cover display). An item wider than the
///   row shows its short form ("Thu", "Passed yesterday") or wraps between words; when
///   it has to wrap, the short form wraps, as its words are shorter (issue #225:
///   "verstri-chen" at the largest text size). At accessibility text sizes every item
///   has a line of its own. Nothing is cut; VoiceOver reads the full texts.
public struct TaskRow: View {
    private let task: TaskItem
    private let projectName: String?
    private let projectColor: String?
    private let assigneeName: String?
    private let isAssignedToUser: Bool
    private let labelNames: [String]
    private let context: TaskRowContext
    private let now: Date
    private let showsSyncedStatus: Bool
    private let isSelected: Bool
    private let selectionMark: Bool?
    private let isCompletionEnabled: Bool
    private let onToggleCompletion: () -> Void
    private let onRetrySync: (() -> Void)?

    @Environment(\.taskRowScale) private var scale
    @Environment(\.calendar) private var calendar
    @Environment(\.locale) private var locale
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiateWithoutColor
    @Environment(\.accountFirstWeekday) private var accountFirstWeekday
    @Environment(\.accountDayStartMinutes) private var accountDayStartMinutes
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// The filled circle and struck-through title between the tap and the list's answer,
    /// one attempt at a time (``RowCompletionAttempts``). From the tap on, the row shows
    /// the task's own state again as soon as the task changes.
    @State private var completion = RowCompletionAttempts()

    /// How long the row shows a completion the list has neither stored nor answered (a
    /// failed write, explained by the list's failure banner) before it shows the task's
    /// own state again, so the task stays actionable.
    static let unansweredCompletionTimeout = Duration.seconds(1)

    /// - Parameters:
    ///   - task: The task to show.
    ///   - projectName: The project's name, or `nil` to show none (for example for
    ///     tasks without a project).
    ///   - projectColor: The project's `color` exactly as the server sends it, for the
    ///     dot before its name (``ProjectColorDot``); `nil` or a value it can't read
    ///     shows a neutral dot.
    ///   - labelNames: The names of the task's labels, in display order; the caller
    ///     resolves `task.labelIDs`. Empty shows no chips.
    ///   - assigneeName: Who the task is assigned to, when it is someone other than the
    ///     user (issue #159): after the project, with a person symbol. `nil` shows none.
    ///   - isAssignedToUser: The task is in a shared project and assigned to the user
    ///     (issue #397): the list shows their picture beside the row, and VoiceOver reads
    ///     "Assigned to you". Nothing is drawn for it here.
    ///   - context: What the list already says (``TaskRowContext/today``,
    ///     ``TaskRowContext/project(_:)``, ``TaskRowContext/upcoming(_:)``).
    ///   - now: The current instant, for due texts.
    ///   - showsSyncedStatus: Also show "Synced" (Watch). Otherwise only unsynced,
    ///     failed and refused changes show a status.
    ///   - isSelected: Whether the row is its list's selection (Mac, active or inactive
    ///     list). The row's colours then give way to the selected-row foreground.
    ///   - selectionMark: In iPhone Select mode, whether to draw a checked or empty
    ///     selection circle in place of the completion control.
    ///   - isCompletionEnabled: `false` turns the completion circle and its VoiceOver
    ///     action off: a task in a project the user may only view (issue #159).
    ///   - onToggleCompletion: Completes or reopens the task, called on the tap. The
    ///     list plays the completion haptic once the completion is stored; the row plays
    ///     none (issue #36).
    ///   - onRetrySync: Retries a failed change. `nil` hides Retry.
    public init(
        task: TaskItem,
        projectName: String? = nil,
        projectColor: String? = nil,
        labelNames: [String] = [],
        assigneeName: String? = nil,
        isAssignedToUser: Bool = false,
        context: TaskRowContext = .standard,
        now: Date = Date(),
        showsSyncedStatus: Bool = false,
        isSelected: Bool = false,
        selectionMark: Bool? = nil,
        isCompletionEnabled: Bool = true,
        onToggleCompletion: @escaping () -> Void,
        onRetrySync: (() -> Void)? = nil
    ) {
        self.task = task
        self.projectName = projectName
        self.projectColor = projectColor
        self.assigneeName = assigneeName
        self.isAssignedToUser = isAssignedToUser
        self.labelNames = labelNames
        self.context = context
        self.now = now
        self.showsSyncedStatus = showsSyncedStatus
        self.isSelected = isSelected
        self.selectionMark = selectionMark
        self.isCompletionEnabled = isCompletionEnabled
        self.onToggleCompletion = onToggleCompletion
        self.onRetrySync = onRetrySync
    }

    public var body: some View {
        let presentation = TaskRowPresentation(
            task: task, projectName: projectName, labelNames: labelNames, context: context, now: now,
            calendar: calendar, locale: locale, showsSyncedStatus: showsSyncedStatus,
            differentiateWithoutColor: differentiateWithoutColor, firstWeekday: accountFirstWeekday,
            dayStartMinutes: accountDayStartMinutes, assigneeName: assigneeName,
            isAssignedToUser: isAssignedToUser)
        // The circle's leading edge sits on the list's margin, the title 12 pt after it
        // (design review L-2; ``CompletionButton/titleSpacing``).
        HStack(alignment: .firstTextBaseline, spacing: CompletionButton.titleSpacing) {
            if let selectionMark {
                Image(systemName: selectionMark ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(selectionMark ? AnyShapeStyle(.accentText) : AnyShapeStyle(.secondaryText))
                    .frame(minWidth: CompletionButton.minimumHitSize, minHeight: CompletionButton.minimumHitSize)
                    .accessibilityHidden(true)
            } else {
                // The circle fills on the tap, before the write is stored: its own haptic
                // would confirm a success that may not come (issue #36).
                CompletionButton(
                    isCompleted: task.isCompleted || completion.isPending, isSkipped: task.isSkippedOccurrence,
                    priority: task.priority, playsHaptic: false, action: toggleCompletion)
                    .disabled(!isCompletionEnabled)
            }

            VStack(alignment: .leading, spacing: scale < 1 ? 2 : 4) {
                // Done from the tap on (``completion``), not only once the list has it.
                let showsDone = task.isCompleted || completion.isPending
                Text(taskTitle: task.title, locale: locale)
                    .taskRowFont(.body)
                    .foregroundStyle(showsDone ? AnyShapeStyle(.secondaryText) : AnyShapeStyle(.primary))
                    // A skipped occurrence was not done: muted, but not struck through.
                    .strikethrough(showsDone && !task.isSkippedOccurrence)
                    .fixedSize(horizontal: false, vertical: true)

                if let notes = presentation.notesPreview {
                    // One line, cut at its end: a preview, the notes are in the detail.
                    Text(verbatim: notes)
                        .taskRowFont(.subheadline)
                        .foregroundStyle(.secondaryText)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }

                if presentation.hasMetadata {
                    MetadataFlowLayout(stacked: dynamicTypeSize.isAccessibilitySize) {
                        metadata(presentation)
                    }
                    // Not the list's label style: in a List it left every title blank.
                    .labelStyle(MetadataLabelStyle())
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        // Hyphenation and line breaking follow the language the row is shown in.
        .typesettingLanguage(locale.language)
        .environment(\.isTaskRowSelected, isSelected)
        .contentShape(.rect)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: presentation.accessibilityLabel))
        // Voice Control: "Tap" and the title, or its first words (audit H-3).
        .accessibilityInputLabels(presentation.inputLabels.map { Text(verbatim: $0) })
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .modifier(TaskArrival(id: task.id))
        // The list answered the completion but kept the row: a repeating task moved on to
        // its next date, or a list that shows done tasks has it completed now. The row
        // shows that at once instead of staying struck through until the timeout below
        // runs out.
        .onChange(of: task) {
            showTaskState()
        }
        // The list normally takes the row out once the completion is stored, or changes
        // its task (above). Should neither happen (a failed write), the row shows its real
        // state again and the task can be completed again. The timer belongs to one attempt:
        // a newer attempt, the list's answer or the row leaving the screen cancels it, and
        // it never ends an attempt other than its own (plan U2).
        .task(id: completion.pending) { [attempt = completion.pending] in
            guard let attempt else { return }
            let timeout = Self.unansweredCompletionTimeout
            guard await RowCompletionAttempts.timeoutRunsOut({ try await Task.sleep(for: timeout) }) else { return }
            changeLook { $0.timeOut(attempt) }
        }
        .accessibilityActions {
            if selectionMark == nil, isCompletionEnabled {
                Button(presentation.completion.actionName, action: toggleCompletion)
            }
            if selectionMark == nil, let retryName = presentation.retryActionName, let onRetrySync {
                Button(retryName, action: onRetrySync)
            }
        }
    }

    /// Reopens at once. Completes at once too (issue #36): the circle fills and the
    /// completion goes to the list on the tap, whatever storage or the network take; a
    /// second tap meanwhile does nothing.
    private func toggleCompletion() {
        guard !task.isCompleted else {
            // A row that was completed a moment ago and stayed (a list with done tasks)
            // shows the reopened task, and takes the next tap.
            showTaskState()
            onToggleCompletion()
            return
        }
        guard changeLook({ $0.begin() }) else { return }
        onToggleCompletion()
    }

    /// Ends the row's own "done" look: the circle and the title follow the task again.
    private func showTaskState() {
        changeLook { $0.end() }
    }

    /// Changes the row's own "done" look when `change` says it changed: with a short
    /// ease-out, or at once with Reduce Motion (a cross-fade of the circle, no motion).
    /// - Returns: What `change` returned.
    @discardableResult
    private func changeLook(_ change: (inout RowCompletionAttempts) -> Bool) -> Bool {
        var next = completion
        guard change(&next) else { return false }
        if reduceMotion {
            completion = next
        } else {
            withAnimation(.easeOut(duration: 0.15)) { completion = next }
        }
        return true
    }

    @ViewBuilder
    private func metadata(_ presentation: TaskRowPresentation) -> some View {
        if let skipped = presentation.skippedText {
            // The state of a skipped occurrence, in words and with Skip's symbol (issue #417).
            Label(skipped, systemImage: CompletionPresentation.skippedStatusSymbolName)
                .taskRowFont(.subheadline)
                .foregroundStyle(.secondaryText)
                .accessibilityIdentifier("task-row-skipped")
        }
        if let due = presentation.due {
            MetadataText(text: due.metadataText) { text in
                DueLabel(presentation: due, text: text)
            }
        }
        if let sector = presentation.sector, presentation.showsSector {
            SectorLabel(presentation: sector)
                .fixedSize(horizontal: false, vertical: true)
        }
        if let deadline = presentation.deadline {
            MetadataText(text: deadline.metadataText) { text in
                DeadlineLabel(presentation: deadline, text: text)
            }
        }
        if let projectName = presentation.projectName {
            // A project name is the user's own: no short form, it wraps between words.
            MetadataText(text: MetadataItemText(full: projectName, short: nil)) { text in
                Label {
                    Text(verbatim: text)
                } icon: {
                    // The user's project colour, only as a small dot next to the name. Its
                    // leading edge lines up with the title's, like the other metadata
                    // symbols (design review L-10).
                    ProjectColorDot(projectColor, alignment: .leading)
                }
                .taskRowFont(.subheadline)
                .foregroundStyle(.secondaryText)
            }
        }
        if let assigneeName = presentation.assigneeName {
            // A member's name is theirs: no short form, it wraps between words.
            MetadataText(text: MetadataItemText(full: assigneeName, short: nil)) { text in
                Label {
                    Text(verbatim: text)
                } icon: {
                    Image(systemName: "person.crop.circle")
                }
                .taskRowFont(.subheadline)
                .foregroundStyle(.secondaryText)
            }
        }
        if !presentation.labelChips.isEmpty {
            // Side by side when they fit, otherwise one under the other: a squeezed
            // HStack would break label names mid-word at large text sizes.
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    labelChips(presentation)
                }
                VStack(alignment: .leading, spacing: 4) {
                    labelChips(presentation)
                }
            }
        }
        if let priorityText = presentation.priorityText {
            Label(priorityText, systemImage: "flag")
                .taskRowFont(.subheadline)
                .foregroundStyle(.secondaryText)
        }
        if presentation.syncStatus != nil {
            SyncStatusBadge(state: task.syncState, onRetry: onRetrySync)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

extension TaskRow {
    @ViewBuilder
    fileprivate func labelChips(_ presentation: TaskRowPresentation) -> some View {
        ForEach(Array(presentation.labelChips.enumerated()), id: \.offset) { _, name in
            LabelChip(text: name)
        }
        if let overflow = presentation.labelOverflow {
            LabelChip(text: overflow)
        }
    }
}

/// A label name as a small outlined chip. Outlined, not filled: a fill behind the
/// secondary text would lower its contrast (also on a selection fill), and colours
/// belong to the user's data.
private struct LabelChip: View {
    let text: String

    var body: some View {
        Text(verbatim: text)
            .taskRowFont(.footnote)
            .foregroundStyle(.secondaryText)
            .padding(.horizontal, 6)
            .padding(.vertical, 1)
            .overlay {
                RoundedRectangle(cornerRadius: Radius.small, style: .continuous)
                    .strokeBorder(.tertiary, lineWidth: 1)
            }
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// A time sector in the due date's place (``SectorPresentation``): secondary text, also
/// when carried over ("shown quietly, never in the overdue colour", upstream
/// docs/time-sectors.md).
private struct SectorLabel: View {
    let presentation: SectorPresentation

    var body: some View {
        Label {
            Text(verbatim: presentation.text)
        } icon: {
            Image(systemName: presentation.symbolName)
        }
        .taskRowFont(.subheadline)
        .foregroundStyle(.secondaryText)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: presentation.accessibilityLabel))
    }
}

/// A deadline with `flag.checkered` (``DeadlinePresentation``): orange today and
/// tomorrow, the overdue red and semibold once it has passed, otherwise secondary text.
/// Never truncated (docs/ux-concept.md §8, F1). `text` is the presentation's text or
/// its short form.
private struct DeadlineLabel: View {
    let presentation: DeadlinePresentation
    let text: String

    var body: some View {
        Label {
            Text(verbatim: text)
                .fontWeight(presentation.overdueGroupText != nil ? .medium : (presentation.isPassed ? .semibold : nil))
        } icon: {
            Image(systemName: presentation.symbolName)
        }
        .taskRowFont(.subheadline)
        .foregroundStyle(style)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: presentation.accessibilityLabel))
    }

    private var style: AnyShapeStyle {
        switch presentation.tone {
        case .neutral: AnyShapeStyle(.secondaryText)
        case .soon: AnyShapeStyle(RowTint(.deadlineSoon))
        case .passed: AnyShapeStyle(RowTint(.overdue))
        }
    }
}

extension EnvironmentValues {
    /// The account's first day of the week (`user_prefs.week_start`, ``WeekStart``) in
    /// `Calendar` numbering, for the time sectors' "This week" in task rows; `nil` uses
    /// the environment calendar's `firstWeekday`. The app sets it at its root.
    @Entry public var accountFirstWeekday: Int? = nil

    /// The account's day start (`user_prefs.day_start`, ``DayStart``) in minutes after
    /// midnight, for the "Today", "Yesterday" and "Overdue" of task rows and due labels:
    /// before it, today is still the previous day, as in the lists. 0 (midnight) until the
    /// app sets it at its root.
    @Entry public var accountDayStartMinutes: Int = 0
}
#endif
