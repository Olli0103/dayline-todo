import Foundation

/// Finds dates that were stored in the user's own calendar instead of the Gregorian one,
/// and proposes the date that was meant.
///
/// Earlier builds had that fault: on a device with a non-Gregorian calendar, choosing Today on
/// 2026-12-16 wrote 2569-12-16 (Buddhist), 0008-12-16 (Japanese) or 1448-07-07 (Islamic).
/// New dates are right since ``Foundation/Calendar/storage``. A stored one that only one
/// date can mean is repaired once; the others stay as they are until someone decides
/// about them.
///
/// **This type only reads.** ``findings(in:now:)`` reports, and ``command(applying:to:id:)``
/// builds the ordinary ``Command`` for the dates chosen. Nothing is written unless that
/// command is performed. The account's repository performs it once per account for every
/// finding with exactly one candidate (``Finding/proposal``) and leaves the others as they
/// are (finding A-1, `LiveRepository.repairStoredDatesOnce()`). The whole plan, with what
/// it can't find, is in docs/architecture.md, "Repairing dates stored in another calendar".
public enum StoredDateRepair {
    /// The years a stored date is believed in. Every calendar an iPhone or a Mac offers
    /// writes 2026 outside of them, except Ethiopic (2019), which can't be told from a real
    /// date.
    public static let plausibleYears = 1970...2400

    /// Where the date is stored.
    public enum Field: String, Hashable, Sendable, CaseIterable {
        case due, deadline, start
        /// A time sector and the last day of a repeat rule are reported only. A week number
        /// counted in the wrong year names no single week, and changing a rule is an edit of
        /// the series: the user picks them again.
        case sector, repeatEnd
    }

    /// A Gregorian date that reads as the stored one in `calendars`.
    public struct Candidate: Hashable, Sendable {
        public var day: CalendarDay
        public var calendars: [Calendar.Identifier]
    }

    /// One stored value with an implausible year.
    public struct Finding: Hashable, Sendable {
        public var taskID: TaskID
        public var field: Field
        /// The value as stored: `2569-12-16`, `2569-W51`.
        public var stored: String
        /// What it can mean, earliest first. Empty when no known calendar explains it.
        /// Several when the Islamic calendars differ by a day.
        public var candidates: [Candidate]
        /// The one date it can mean, else `nil`: then the user has to choose.
        public var proposal: CalendarDay? { candidates.count == 1 ? candidates[0].day : nil }
    }

    /// The calendars a wrong date can come from. Not the Chinese one: its months repeat in a
    /// leap year and the old code did not store which one was meant, so such a date is
    /// reported without a candidate.
    static let calendars: [Calendar.Identifier] = [
        .buddhist, .japanese, .republicOfChina, .islamicUmmAlQura, .islamicCivil, .islamicTabular, .islamic, .persian,
        .indian, .hebrew, .coptic, .ethiopicAmeteAlem,
    ]

    /// The implausible dates of the open tasks in `tasks`, in their order. Completed and
    /// deleted tasks are left alone: no list places them by these dates.
    public static func findings(in tasks: some Sequence<TaskItem>, now: Date) -> [Finding] {
        tasks.flatMap { findings(in: $0, now: now) }
    }

    /// The change that stores the dates the user confirmed for `task`: every other part of
    /// it stays, a due time and its zone included. One command, so one undo step, and the
    /// repository moves the task's relative reminders with it as for any due change.
    ///
    /// `nil`, so nothing can be written, unless `task` is open, is neither a repeating series
    /// nor an occurrence of one (their dates belong together with the server's records), and
    /// every finding still describes it and lists the chosen day among its candidates. Pass
    /// the task as stored now, not the one the findings were made from.
    public static func command(
        applying choices: [Finding: CalendarDay], to task: TaskItem, id: CommandID = .generate()
    ) -> Command? {
        guard let repaired = repaired(task, applying: choices) else { return nil }
        return .update(task, to: repaired, id: id)
    }

    /// `task` with the dates the user confirmed (see ``command(applying:to:id:)``); `nil`
    /// when nothing may be written.
    public static func repaired(_ task: TaskItem, applying choices: [Finding: CalendarDay]) -> TaskItem? {
        guard !choices.isEmpty, mayRepair(task) else { return nil }
        var repaired = task
        for (finding, day) in choices {
            guard finding.taskID == task.id, finding.candidates.contains(where: { $0.day == day }),
                stored(finding.field, of: task) == finding.stored
            else { return nil }
            switch finding.field {
            case .due: repaired.due?.date = day
            case .deadline: repaired.deadline = day
            case .start: repaired.start = .date(day)
            case .sector, .repeatEnd: return nil
            }
        }
        return repaired
    }

    /// `true` when the dates of `task` may be repaired: it is open, and neither a repeating
    /// series nor an occurrence of one (their dates belong together with the server's
    /// records).
    public static func mayRepair(_ task: TaskItem) -> Bool {
        !task.isCompleted && !task.isDeleted && !task.isRecurring && !task.isOccurrence
    }

    /// A stored `"YYYY-MM-DD"` as written, also when the Gregorian calendar has no such day
    /// (``CalendarDay/init(_:)`` refuses those): the Persian 1405-02-31 is the 31st day of
    /// the second month of 1405. `nil` for any other text, a month outside 1…13 (some
    /// calendars have 13) or a day outside 1…31.
    public static func storedDay(_ text: String) -> CalendarDay? {
        let parts = text.split(separator: "-", omittingEmptySubsequences: false)
        guard text.utf8.count == 10, parts.count == 3, parts[0].count == 4, parts[1].count == 2, parts[2].count == 2,
            parts.allSatisfy({ $0.allSatisfy(\.isASCII) && $0.allSatisfy(\.isNumber) }),
            let year = Int(parts[0]), let month = Int(parts[1]), let day = Int(parts[2]),
            (1...13).contains(month), (1...31).contains(day)
        else { return nil }
        return CalendarDay(year: year, month: month, day: day)
    }

    /// The finding for a value of a due date, deadline or start date that is stored as
    /// `stored` but could not be read into the task (a day the Gregorian calendar does not
    /// have, so ``findings(in:now:)`` can't see it); `createdAt` is the task's creation
    /// time. `nil` when `stored` is no day or its year is plausible.
    public static func finding(
        taskID: TaskID, field: Field, stored: String, createdAt: Date, now: Date
    ) -> Finding? {
        guard field == .due || field == .deadline || field == .start, let day = storedDay(stored),
            !plausibleYears.contains(day.year)
        else { return nil }
        return Finding(
            taskID: taskID, field: field, stored: stored,
            candidates: candidates(for: day, createdAt: createdAt, now: now))
    }

    // MARK: - Private

    private static func findings(in task: TaskItem, now: Date) -> [Finding] {
        guard !task.isCompleted, !task.isDeleted else { return [] }
        return Field.allCases.compactMap { field in
            guard let stored = stored(field, of: task), let year = year(field, of: task),
                !plausibleYears.contains(year)
            else { return nil }
            let day = CalendarDay(stored)
            let canRepair = field != .sector && field != .repeatEnd
            return Finding(
                taskID: task.id, field: field, stored: stored,
                candidates: canRepair ? day.map { candidates(for: $0, createdAt: task.createdAt, now: now) } ?? [] : [])
        }
    }

    private static func stored(_ field: Field, of task: TaskItem) -> String? {
        switch field {
        case .due: task.due?.date.description
        case .deadline: task.deadline?.description
        case .start: task.start?.day?.description
        case .sector: task.sector?.period?.wireValue
        case .repeatEnd: repeatEnd(of: task)?.description
        }
    }

    private static func year(_ field: Field, of task: TaskItem) -> Int? {
        switch field {
        case .due: task.due?.date.year
        case .deadline: task.deadline?.year
        case .start: task.start?.day?.year
        case .sector: task.sector?.period?.year
        case .repeatEnd: repeatEnd(of: task)?.year
        }
    }

    private static func repeatEnd(of task: TaskItem) -> CalendarDay? {
        guard let rule = task.serverFacts.recurrence.flatMap({ try? RepeatRule(parsing: $0) }), case let .until(day) = rule.end
        else { return nil }
        return day
    }

    /// The Gregorian days that `stored` names in one of ``calendars``, kept when they are
    /// near the task's life: from a year before it was created to twenty years from now.
    private static func candidates(for stored: CalendarDay, createdAt: Date, now: Date) -> [Candidate] {
        let first = CalendarDay(createdAt, in: .utcGregorian).adding(days: -366)
        let last = CalendarDay(max(createdAt, now), in: .utcGregorian).adding(days: 366 * 20)
        var found: [CalendarDay: [Calendar.Identifier]] = [:]
        for identifier in calendars {
            // Some Foundation runtimes return the local Amete Mihret year for Amete Alem.
            // Both use the same months and days, with Amete Alem 5,500 years ahead.
            let isAmeteAlem = identifier == .ethiopicAmeteAlem
            let year = isAmeteAlem ? stored.year - 5500 : stored.year
            guard year > 0 else { continue }
            var calendar = Calendar(identifier: isAmeteAlem ? .ethiopicAmeteMihret : identifier)
            calendar.timeZone = Calendar.utcGregorian.timeZone
            // The era is not stored (Reiwa 8 and Heisei 8 are both year 8): try those of the
            // task's creation and of now.
            let eras = Set([createdAt, now].map { calendar.component(.era, from: $0) })
            for era in eras {
                let parts = DateComponents(
                    era: era, year: year, month: stored.month, day: stored.day, hour: 12)
                guard let date = calendar.date(from: parts) else { continue }
                // Foundation rolls a date that does not exist over to the next one.
                let back = calendar.dateComponents([.year, .month, .day], from: date)
                guard back.year == year, back.month == stored.month, back.day == stored.day else { continue }
                let day = CalendarDay(date, in: .utcGregorian)
                guard first <= day, day <= last, found[day]?.contains(identifier) != true else { continue }
                found[day, default: []].append(identifier)
            }
        }
        return found.map { Candidate(day: $0.key, calendars: $0.value) }.sorted { $0.day < $1.day }
    }
}
