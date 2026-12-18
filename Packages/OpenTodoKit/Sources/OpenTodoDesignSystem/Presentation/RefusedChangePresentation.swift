import Foundation
import OpenTodoModel

/// The words of "Keep Server's Version" (issue #299; docs/design.md, "States every screen
/// must handle" › Conflict): what the server refused, field by field with the value the
/// user wanted, why, and the action that keeps the server's version. The iPhone task
/// detail and the Mac inspector show it in a sheet from the "Change refused" notice
/// (``SyncStatusBadge``). Pure, so it is tested on Linux in English and German.
public struct RefusedChangePresentation: Hashable, Sendable {
    /// One refused field: its name ("Title") and the user's value ("Buy oat milk").
    public struct Row: Hashable, Sendable, Identifiable {
        /// The row's place in the list.
        public var id: Int
        public var title: String
        public var value: String
    }

    /// "Refused Change".
    public var title: String
    /// Why the server refused it: the "Change refused" notice's reason.
    public var reason: String
    /// "The server kept its version of this task. …"
    public var explanation: String
    /// "Your Change": the heading of ``rows``.
    public var rowsTitle: String
    /// What the user wanted, field by field.
    public var rows: [Row]
    /// Said instead of ``rows`` when there are none: "What you changed can't be shown here."
    public var noRowsText: String?
    /// "Keep Server's Version".
    public var keepTitle: String
    /// What keeping the server's version does: "Your values are removed from this device. …"
    public var keepFooter: String
    /// "Cancel".
    public var cancelTitle: String
    /// Said when keeping the server's version did not work: "Your change couldn't be removed. Try again."
    public var keepFailedText: String

    /// - Parameters:
    ///   - items: What the user wanted (`RefusedChangeSummary.items`, OpenTodoFeatures).
    ///   - reason: The server's reason code of the latest refusal (`forbidden`, …).
    ///   - now: Today's date, for the years of dates.
    ///   - calendar: The user's calendar and time zone.
    ///   - locale: The language and formats.
    public init(
        items: [RefusedChangeItem], reason: String, now: Date, calendar: Calendar, locale: Locale = .current
    ) {
        let text = Localizer(locale: locale)
        title = text(.refusedChangeTitle)
        self.reason = SyncStatusPresentation(.rejected(reason: reason), locale: locale).detail ?? ""
        explanation = text(.refusedChangeExplanation)
        rowsTitle = text(.refusedChangeYours)
        rows = items.enumerated().map { index, item in
            Row(
                id: index, title: Self.title(of: item.field, locale: locale),
                value: Self.text(of: item.value, now: now, calendar: calendar, locale: locale))
        }
        noRowsText = items.isEmpty ? text(.refusedChangeUnavailable) : nil
        keepTitle = text(.keepServerVersion)
        keepFooter = text(.refusedChangeKeepFooter)
        cancelTitle = text(.cancel)
        keepFailedText = text(.refusedChangeKeepFailed)
    }

    /// The notice's action: "Keep Server's Version…" (it opens what was refused first).
    public static func actionTitle(locale: Locale = .current) -> String {
        Localizer(locale: locale)(.keepServerVersionEllipsis)
    }

    /// The name of a refused field, as the task detail names it.
    public static func title(of field: RefusedChangeItem.Field, locale: Locale = .current) -> String {
        let text = Localizer(locale: locale)
        return switch field {
        case .newTask: text(.refusedFieldNewTask)
        case .title: text(.refusedFieldTitle)
        case .notes: text(.refusedFieldNotes)
        case .when: text(.refusedFieldWhen)
        case .deadline: text(.deadline)
        case .priority: text(.refusedFieldPriority)
        case .project: text(.refusedFieldProject)
        case .section: text(.refusedFieldSection)
        case .labels: text(.refusedFieldLabels)
        case .location: text(.refusedFieldLocation)
        case .partOfDay: text(.refusedFieldPartOfDay)
        case .sector: text(.refusedFieldSector)
        case .completion, .deletion: text(.refusedFieldStatus)
        case .placement: text(.refusedFieldPlacement)
        case .reminder: text(.refusedFieldReminder)
        }
    }

    /// The user's value in words: dates in the user's calendar ("Fri 13 Mar, 18:00"),
    /// with the year when it is not this year.
    public static func text(
        of value: RefusedChangeItem.Value, now: Date, calendar: Calendar, locale: Locale = .current
    ) -> String {
        let text = Localizer(locale: locale)
        let today = CalendarDay(now, in: calendar)
        func date(_ day: CalendarDay) -> String {
            DueFormatting.date(day, today: today, calendar: calendar, locale: locale)
        }
        switch value {
        case let .text(value): return value
        case .none: return text(.refusedValueNone)
        case .noDate: return text(.refusedValueNoDate)
        case .someday: return text(.refusedValueSomeday)
        case .thisEvening: return text(.refusedValueThisEvening)
        case let .due(due):
            let local = due.local(in: calendar)
            guard let time = local.time else { return date(local.date) }
            return text(.dateAtTime, date(local.date), DueFormatting.time(time, calendar: calendar, locale: locale))
        case let .starts(day): return text(.refusedValueStarts, date(day))
        case let .day(day): return date(day)
        case let .priority(level):
            return level == TaskItem.defaultPriority ? text(.refusedValueNoPriority) : text(.priorityAccessibility, level)
        case .morning: return text(.refusedValueMorning)
        case .afternoon: return text(.refusedValueAfternoon)
        case let .completed(isCompleted): return isCompleted ? text(.completed) : text(.refusedValueOpen)
        case let .deleted(isDeleted): return isDeleted ? text(.refusedValueDeleted) : text(.refusedValueRestored)
        case .changed: return text(.refusedValueChanged)
        case let .locationReminder(arrive, radius):
            let kind = arrive ? text(.refusedValueArrive) : text(.refusedValueLeave)
            guard let radius else { return kind }
            return kind + " · " + text(.refusedValueWithin, distance(radius, locale: locale))
        case let .reminderTime(instant):
            let day = CalendarDay(instant, in: calendar)
            let parts = calendar.dateComponents([.hour, .minute], from: instant)
            let time = WallTime(hour: parts.hour ?? 0, minute: parts.minute ?? 0)
            return text(.dateAtTime, date(day), DueFormatting.time(time, calendar: calendar, locale: locale))
        case .reminderRemoved: return text(.refusedValueRemoved)
        case let .reminderDismissed(isDismissed):
            return isDismissed ? text(.refusedValueDismissed) : text(.refusedValueArmed)
        }
    }

    /// "150 m", "1 km", "1,5 km": metres below a kilometre, else kilometres, as the
    /// location reminders say it.
    static func distance(_ meters: Int, locale: Locale) -> String {
        guard meters >= 1_000 else { return "\(meters) m" }
        let formatter = NumberFormatter()
        formatter.locale = locale
        formatter.numberStyle = .decimal
        formatter.maximumFractionDigits = 1
        let kilometres = formatter.string(from: NSNumber(value: Double(meters) / 1_000)) ?? "\(meters / 1_000)"
        return kilometres + " km"
    }
}

/// The words of the one-time notice that tasks with changes not sent yet were deleted on
/// the server (issue #299): the server purged them, or their shared project left the
/// account. Shown above the lists until the user dismisses it. Pure, tested on Linux.
public struct PurgeNoticePresentation: Hashable, Sendable {
    /// "A task with changes that weren't sent yet was deleted on the server."
    public var title: String
    /// Why, and that the changes are gone.
    public var detail: String
    /// "Dismiss".
    public var dismissTitle: String
    /// What VoiceOver reads: the title, then the detail.
    public var accessibilityLabel: String { title + " " + detail }

    /// - Parameter taskCount: How many tasks, at least 1.
    public init(taskCount: Int, locale: Locale = .current) {
        let text = Localizer(locale: locale)
        if taskCount > 1 {
            title = text(.purgedManyTitle, taskCount)
            detail = text(.purgedManyDetail)
        } else {
            title = text(.purgedOneTitle)
            detail = text(.purgedOneDetail)
        }
        dismissTitle = text(.dismiss)
    }
}

/// The words of the notice and the sheet for a change to a project, a section or a label
/// that the server refused (issue #26): which item, why, what the user entered, and what
/// they can do with it. The entered name and the item's name are shown verbatim. Pure,
/// tested on Linux in English and German.
public struct RefusedStructurePresentation: Hashable, Sendable {
    /// "Your change to the project “Work” was refused."
    public var title: String
    /// Why the server refused it: the "Change refused" notice's reason.
    public var reason: String
    /// "Show…": opens the sheet.
    public var showTitle: String
    /// "Refused Change": the sheet's title.
    public var sheetTitle: String
    /// What the lists show now and where the entered value is.
    public var explanation: String
    /// "Your Change": the heading of the entered values.
    public var rowsTitle: String
    /// "Name".
    public var nameTitle: String
    /// "Colour".
    public var colorTitle: String
    /// Said when neither a name nor a colour was refused: that the project was not archived
    /// or restored, with the sub-projects refused along with it; else (a move, a deletion)
    /// that the change can't be shown.
    public var noValueText: String
    /// "Copy Name".
    public var copyTitle: String
    /// "Enter It Again": the heading of the correction.
    public var correctTitle: String
    /// "Saving sends it as a new change."
    public var correctFooter: String
    /// "Save".
    public var saveTitle: String
    /// Said in place of the correction when the user's role no longer allows the change;
    /// `nil` when it can be entered again or there is no value to enter.
    public var notAllowedText: String?
    /// "Discard My Change".
    public var discardTitle: String
    /// "Cancel".
    public var cancelTitle: String
    /// What VoiceOver reads for the notice: the title, then the reason.
    public var accessibilityLabel: String { title + " " + reason }

    /// - Parameters:
    ///   - change: The refused change.
    ///   - canCorrect: Whether the user's current role allows entering it again
    ///     (`StructureModel.canCorrect(_:)`, OpenTodoFeatures).
    ///   - locale: The language.
    public init(_ change: RefusedStructureChange, canCorrect: Bool, locale: Locale = .current) {
        let text = Localizer(locale: locale)
        let protectedRename = change.reason == RefusedStructureChange.protectedNameReason
        if protectedRename {
            title = text(.protectedRenameTitle)
            reason = text(.protectedRenameReason)
        } else {
            title = switch change.kind {
            case .project: text(.refusedProjectTitle, change.currentName)
            case .section: text(.refusedSectionTitle, change.currentName)
            case .label: text(.refusedLabelTitle, change.currentName)
            }
            reason = SyncStatusPresentation(.rejected(reason: change.reason), locale: locale).detail ?? ""
        }
        showTitle = text(.refusedStructureShow)
        sheetTitle = text(.refusedChangeTitle)
        explanation = change.isNew ? text(.refusedStructureNew) : text(.refusedStructureExplanation)
        rowsTitle = text(.refusedChangeYours)
        nameTitle = text(.refusedStructureName)
        colorTitle = text(.refusedStructureColor)
        noValueText = switch change.archived {
        case true? where change.otherNames.isEmpty: text(.refusedArchive)
        case true?:
            text(.refusedArchive) + " " + text(.refusedArchiveOthers, change.otherNames.joined(separator: ", "))
        case false?: text(.refusedRestore)
        case nil: text(.refusedChangeUnavailable)
        }
        copyTitle = text(.refusedStructureCopy)
        correctTitle = text(.refusedStructureCorrectTitle)
        correctFooter = text(.refusedStructureCorrectFooter)
        saveTitle = text(.refusedStructureSave)
        let hasValue = change.name != nil || change.color != nil
        notAllowedText = !canCorrect && hasValue && !change.isNew && !protectedRename
            ? text(.refusedStructureNotAllowed) : nil
        discardTitle = text(.refusedStructureDiscard)
        cancelTitle = text(.cancel)
    }
}
