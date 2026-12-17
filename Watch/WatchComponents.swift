import OpenTodoDesignSystem
import OpenTodoModel
import OpenTodoWatchBridge
import SwiftUI

/// The due line of a task. Overdue is always said in words; the colour only repeats it.
struct WatchDueText: View {
    let due: WatchDueSummary
    /// The account's day, for a deadline's "today" and "yesterday".
    let today: CalendarDay

    @Environment(\.locale) private var locale
    @Environment(\.calendar) private var calendar
    @Environment(\.timeZone) private var timeZone
    @Environment(\.watchReferenceTime) private var referenceTime

    var body: some View {
        switch due {
        case let .overdue(days):
            Label {
                if days == 1 {
                    WatchText("Overdue since yesterday")
                } else {
                    WatchText("Overdue for \(days) days")
                }
            } icon: {
                Image(systemName: "exclamationmark.circle")
            }
            // The same overdue colour as on iPhone (system red on the Watch's dark
            // background).
            .foregroundStyle(StatusTint(.overdue))
        case .todayAllDay:
            Text("Today")
        case let .today(at: date):
            let time = WatchFormatting.shortTime(date, locale: locale, calendar: calendar, timeZone: timeZone)
            WatchText("Today at \(time)")
        case let .deadline(day):
            // The wording and the colours of the iPhone's deadline line.
            let deadline = DeadlinePresentation(deadline: day, today: today, calendar: calendar, locale: locale)
            Label {
                Text(verbatim: deadline.text)
                    .watchKeepsWordsWhole(deadline.text)
            } icon: {
                Image(systemName: deadline.symbolName)
            }
            .foregroundStyle(deadline.isPassed ? AnyShapeStyle(StatusTint(.overdue)) : AnyShapeStyle(.orange))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: deadline.accessibilityLabel))
        case .started:
            WatchText("Started")
        case .noDueDate:
            Text("Inbox")
        case let .dictated(due, dayStartMinutes):
            // The date the words named (audit G-8), as on the review page and the iPhone's
            // rows: "Friday, 09:30".
            let presentation = DuePresentation(
                due: due, now: referenceTime ?? Date(), calendar: calendar, locale: locale,
                dayStartMinutes: dayStartMinutes)
            Label {
                Text(verbatim: presentation.displayText)
                    .watchKeepsWordsWhole(presentation.displayText)
            } icon: {
                Image(systemName: "calendar")
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: presentation.accessibilityLabel))
        }
    }
}

/// One of the three Watch sync states, "Waiting to sync" for a change still queued (as
/// on iPhone, design review E-2) or "Not synced" for one that failed, as text with a symbol.
struct WatchSyncStatusLabel: View {
    let state: SyncState

    var body: some View {
        Label {
            WatchText(title)
        } icon: {
            Image(systemName: WatchSyncSymbol.name(for: state))
        }
    }

    private var title: LocalizedStringResource {
        switch state {
        case .savedOnWatch: "Saved on Watch"
        case .sentToPhone: "Sent to iPhone"
        case .synced: "Synced"
        case .notSynced: "Waiting to sync"
        case .failed, .rejected: "Not synced"
        }
    }
}

/// "Completed", as text with a symbol.
struct WatchCompletedLabel: View {
    var body: some View {
        WatchLabel("Completed", systemImage: "checkmark.circle.fill")
    }
}

/// A row of the Today list: the completion circle, then the task's text.
///
/// The circle shows the state and the priority, as on iPhone; completing happens in
/// the task (one large Complete button) or with the row's VoiceOver action, so the
/// circle is not a control of its own here.
struct WatchTaskRow: View {
    let row: WatchTodayContent.Row
    /// The account's day (``WatchTodayModel/day``).
    let today: CalendarDay

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            WatchCompletionCircle(isCompleted: row.isCompleted, priority: row.priority)
            WatchTaskSummary(row: row, today: today)
        }
    }
}

/// The completion circle of a Watch row, from the design system's
/// ``CompletionPresentation``: an empty circle or a filled checkmark; priority 1 tints
/// it system red, priority 2 system orange, priority 3 and 4 stay neutral (owner
/// decision, docs/design.md "Task row"). Decorative for VoiceOver: the row says the
/// state and the priority in words.
struct WatchCompletionCircle: View {
    let isCompleted: Bool
    let priority: Int

    @Environment(\.locale) private var locale
    @Environment(\.isLuminanceReduced) private var isLuminanceReduced
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let presentation = CompletionPresentation(isCompleted: isCompleted, priority: priority, locale: locale)
        Image(systemName: presentation.symbolName)
            .font(.title3)
            .foregroundStyle(Self.style(tint: presentation.tint, isCompleted: isCompleted))
            .contentTransition(isLuminanceReduced ? .identity : (reduceMotion ? .opacity : .symbolEffect(.replace)))
            .animation(reduceMotion ? .easeInOut(duration: 0.2) : .snappy, value: isCompleted)
            .accessibilityHidden(true)
    }

    /// The colours of the iPhone's `CompletionButton`: the priority colour when
    /// tinted, otherwise neutral when open and the accent colour when done.
    static func style(tint: PriorityPresentation.Tint?, isCompleted: Bool) -> AnyShapeStyle {
        switch tint {
        case .red: AnyShapeStyle(Color.red)
        case .orange: AnyShapeStyle(Color.orange)
        case nil: isCompleted ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary)
        }
    }
}

/// The text block of a task: title, due, priority, status, in the order VoiceOver
/// reads them (as the iPhone row).
struct WatchTaskSummary: View {
    let row: WatchTodayContent.Row
    /// The account's day (``WatchTodayModel/day``).
    let today: CalendarDay
    var titleFont: Font = .body

    @Environment(\.locale) private var locale
    @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiateWithoutColor

    var body: some View {
        let priority = PriorityPresentation(priority: row.priority, locale: locale)
        // As on iPhone: with Differentiate Without Color the tinted levels also show
        // "P1" / "P2"; otherwise the priority is only read by VoiceOver.
        let shownPriority = differentiateWithoutColor && priority?.tint != nil ? priority : nil
        VStack(alignment: .leading, spacing: 2) {
            // Never the stored value of an encrypted title (``TaskTitlePresentation``). The
            // strikethrough after the whole-words modifier, as a view modifier: a title with
            // a word wider than the line is drawn word by word and still struck out.
            Text(taskTitle: row.item.title, locale: locale)
                .watchKeepsWordsWhole(TaskTitlePresentation.text(row.item.title, locale: locale))
                .strikethrough(row.isCompleted)
                .font(titleFont)
                // Hidden in Always On (`watchAppearance()`, audit G-5), as in the widget.
                .privacySensitive()
            Group {
                WatchDueText(due: row.due, today: today)
                    .accessibilityLabel { label in
                        label
                        if shownPriority == nil, let priority {
                            Text(verbatim: priority.accessibilityLabel)
                        }
                    }
                if let shownPriority {
                    Label(shownPriority.shortText, systemImage: "flag")
                        .accessibilityLabel(Text(verbatim: shownPriority.accessibilityLabel))
                }
                if row.isCompleted {
                    WatchCompletedLabel()
                }
                if row.unassignedCommandID != nil {
                    WatchLabel("Not assigned yet", systemImage: "person.crop.circle.badge.questionmark")
                        .foregroundStyle(.secondary)
                } else if let change = row.change {
                    WatchSyncStatusLabel(state: change)
                        .foregroundStyle(.secondary)
                }
            }
            .font(.footnote)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

/// Before the first snapshot from the iPhone: says so, instead of an empty Today.
struct WatchWaitingForPhoneView: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            WatchLabel("Waiting for iPhone", systemImage: "iphone")
                .font(.headline)
            WatchText("Open Dayline on your iPhone to see Today here.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }
}

/// The iPhone app is signed out (issue #149): the previous account's Today is gone, and
/// the Watch takes no changes until an account is open on the iPhone again.
struct WatchSignedOutView: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            WatchLabel("Signed out on iPhone", systemImage: "person.crop.circle.badge.xmark")
                .font(.headline)
            WatchText("Sign in to OpenTodo on your iPhone to see Today here.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }
}

/// Changes the Watch dropped without sending them, because the iPhone app signed out or
/// another account signed in (issue #149). Shown until dismissed, so nothing disappears
/// unsaid.
struct WatchDiscardedNoticeView: View {
    let count: Int

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Label {
                WatchText("\(count) changes not sent")
            } icon: {
                Image(systemName: "exclamationmark.icloud")
            }
            .font(.headline)
            WatchText("For an account that's no longer signed in on your iPhone.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }
}

/// What "Not assigned yet" means, above the tasks: they wait for an account, or for the
/// user's word that they go into the one open on the iPhone. They were saved before the Watch
/// knew an account, or for one the iPhone left before they reached it (audit G-12).
struct WatchUnassignedNoticeView: View {
    /// Whether the iPhone app has an account open to add them to.
    let canAssign: Bool

    var body: some View {
        Group {
            if canAssign {
                WatchText("Saved on this Watch, not in any account yet. Add them to the account that's open on your iPhone?")
            } else {
                WatchText("Saved on this Watch only. You can add them once an account is open on your iPhone.")
            }
        }
        .font(.footnote)
        .foregroundStyle(.secondary)
    }
}

/// Changes kept on the Watch could not be read. Their file is kept, and they come back if it
/// can be read later (``WatchCommandOutbox``).
struct WatchUnreadableNoticeView: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            WatchLabel("Saved changes can't be read", systemImage: "exclamationmark.triangle")
                .font(.headline)
            WatchText("Some changes on this Watch may not be sent. They're kept and tried again.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }
}

/// The snapshot is of an earlier day: it still covers today ("As of …"), or it is too old to
/// know today's tasks.
struct WatchStaleNoticeView: View {
    let updatedAt: Date
    let isOutdated: Bool

    @Environment(\.locale) private var locale
    @Environment(\.calendar) private var calendar
    @Environment(\.watchReferenceTime) private var referenceTime

    var body: some View {
        let time = WatchFormatting.updatedTime(
            updatedAt, now: referenceTime ?? Date(), locale: locale, calendar: calendar)
        VStack(alignment: .leading, spacing: 4) {
            WatchLabel("As of \(time)", systemImage: "clock.arrow.circlepath")
                .font(isOutdated ? .headline : .footnote)
            if isOutdated {
                WatchText("Tasks for today may be missing. Open Dayline on your iPhone to update.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// The two apps speak different message schemas: which one to update. In words and
/// with a symbol; changes stay queued on the Watch until then.
struct WatchUpdateNoticeView: View {
    let notice: WatchUpdateNotice

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Label {
                switch notice {
                case .updatePhone: WatchText("Update Dayline on iPhone")
                case .updateWatch: WatchText("Update Dayline on Apple Watch")
                }
            } icon: {
                Image(systemName: "arrow.down.circle")
            }
            .font(.headline)
            WatchText("Changes stay on this Watch until then.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }
}

/// The footer of the list: how fresh the data is, and whether the iPhone is reachable.
/// A section footer, so the system gives it the footer font and colour.
struct WatchFreshnessFooter: View {
    /// When the iPhone built the snapshot; `nil` before the first one.
    let updatedAt: Date?
    let hiddenCount: Int
    let isPhoneReachable: Bool

    @Environment(\.locale) private var locale
    @Environment(\.calendar) private var calendar
    @Environment(\.watchReferenceTime) private var referenceTime

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            if hiddenCount > 0 {
                WatchText("\(hiddenCount) more on iPhone")
            }
            if let updatedAt {
                // Time only today; with the date when the snapshot is from an earlier day.
                let time = WatchFormatting.updatedTime(
                    updatedAt, now: referenceTime ?? Date(), locale: locale, calendar: calendar)
                WatchText("Updated \(time)")
            }
            if !isPhoneReachable {
                WatchLabel("iPhone not reachable", systemImage: "iphone.slash")
            }
        }
        .accessibilityElement(children: .combine)
    }
}

extension EnvironmentValues {
    @Entry var watchReferenceTime: Date? = nil
}
