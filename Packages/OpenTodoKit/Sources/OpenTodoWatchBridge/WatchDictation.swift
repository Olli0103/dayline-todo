import Foundation
import OpenTodoModel

/// What was dictated on the Watch, with the date and time its words name (issue #350).
/// The review page shows it before anything is saved; the user can keep the words as
/// text (``keepingWordsAsText``).
///
/// The words are read on the Watch by the grammar of Quick Add's offline parser
/// (``LocalDuePhrase``; English and German), with the Watch's time zone and the account's
/// day start from the iPhone's snapshot. The Watch asks no server and needs no iPhone
/// for it. Only a date and a time are read: no priority, project or repeat rule.
public struct WatchDictation: Hashable, Sendable {
    /// The date and time found in a dictated line, and the title without those words.
    public struct Recognised: Hashable, Sendable, Codable {
        /// The line without the recognised words.
        public let title: String
        /// The due date they name: all-day, or a floating time.
        public let due: Due

        public init(title: String, due: Due) {
            self.title = title
            self.due = due
        }

        /// `true` when a receiver can use it: a title that can be saved and fits the wire
        /// limit, a real calendar day and, with a time, a real floating wall time.
        var isUsable: Bool {
            guard TaskDraft(title: title).canSave, WatchSchema.permitsTitle(title), due.date.isValid,
                due.date.year > 0, due.date.year <= 9999, due.timeZoneIdentifier == nil
            else { return false }
            guard let time = due.time else { return true }
            return (0..<24).contains(time.hour) && (0..<60).contains(time.minute)
        }
    }

    /// Everything that was dictated, trimmed.
    public let line: String
    /// What its words name; `nil` when they name no date or time, or the user kept them
    /// as text.
    public let recognised: Recognised?

    public init(line: String, recognised: Recognised? = nil) {
        self.line = TaskDraft(title: line).trimmedTitle
        self.recognised = recognised.flatMap { $0.isUsable ? $0 : nil }
    }

    /// Reads `text` at `now`.
    /// - Parameters:
    ///   - calendar: The Watch's calendar; its time zone decides today.
    ///   - dayStartMinutes: The account's day start (``TodaySnapshot/dayStartMinutes``).
    public init(_ text: String, now: Date, calendar: Calendar, dayStartMinutes: Int = 0) {
        let line = TaskDraft(title: text).trimmedTitle
        let phrase = LocalDuePhrase(
            in: line, now: now, calendar: calendar, dayStart: DayStart(minutes: dayStartMinutes))
        self.init(line: line, recognised: phrase.map { Recognised(title: $0.title, due: $0.due) })
    }

    /// The title the task gets.
    public var title: String { recognised?.title ?? line }

    /// The due date the task gets; `nil` for none.
    public var due: Due? { recognised?.due }

    /// The same dictation with every word in the title and no date.
    public var keepingWordsAsText: WatchDictation { WatchDictation(line: line) }
}
