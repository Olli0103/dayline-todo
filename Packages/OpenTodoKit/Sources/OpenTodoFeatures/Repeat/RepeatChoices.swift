import Foundation
import OpenTodoModel

/// A preset of the Repeat menu (issue #312), as upstream's web app v1.15.0 offers them in
/// the task panel's Repeat segment: Every day, Every weekday, Every week on the due date's
/// weekday, Every month on its day, Every year on its date, then Custom… for any rule.
public enum RepeatPreset: String, Hashable, Sendable, CaseIterable, Identifiable {
    case daily
    case weekdays
    case weekly
    case monthly
    case yearly

    public var id: String { rawValue }
}

/// What the Repeat menu offers for one task or Quick Add draft (issue #312): the presets,
/// built from `base` (the due date, today without one), which of them is the current rule,
/// and the current rule in words.
///
/// The presets write the rule the web app writes for them (its Repeat segment: "A preset
/// writes the rule the editor would write for it; rules are English, the labels are
/// not"): `every day`, `every weekday`, `every <weekday>`, `every <day of month>` and
/// `every year`.
public struct RepeatChoices: Hashable, Sendable {
    /// One preset: its rule, and its label in words.
    public struct Choice: Hashable, Sendable, Identifiable {
        public let preset: RepeatPreset
        public let rule: RepeatRule
        /// The label: "Every week on Thursday", "Every year on 10 Dec".
        public let words: RepeatWords

        public var id: RepeatPreset { preset }
    }

    /// The presets, in menu order.
    public let choices: [Choice]
    /// The preset that is the stored rule; `nil` for none or a custom rule.
    public let current: RepeatPreset?
    /// The stored rule (`recurrence`), `nil` when the task does not repeat.
    public let stored: String?
    /// The stored rule in words; `nil` when there is none or this client cannot read it
    /// (it is then shown as stored, as the web app does).
    public let words: RepeatWords?

    /// - Parameters:
    ///   - stored: The task's `recurrence`, or the draft's rule.
    ///   - base: The due date's day, or today without one.
    public init(stored: String?, base: CalendarDay) {
        let presets: [(RepeatPreset, RepeatRule, RepeatWords.Phrase)] = [
            (.daily, RepeatRule(.interval(1, .day)), .every(1, .day)),
            (.weekdays, RepeatRule(.workdays), .workdays),
            (.weekly, RepeatRule(.weekdays([base.isoWeekday], weeks: 1)), .weekdays([base.isoWeekday], weeks: 1)),
            (.monthly, RepeatRule(.dayOfMonth(base.day)), .dayOfMonth(base.day)),
            (.yearly, RepeatRule(.interval(1, .year)), .yearlyOn(base)),
        ]
        let choices = presets.map { Choice(preset: $0.0, rule: $0.1, words: RepeatWords(phrase: $0.2)) }
        self.choices = choices
        self.stored = stored
        let rule = stored.flatMap(RepeatRule.parse)
        current = rule.flatMap { rule in choices.first { $0.rule == rule }?.preset }
        words = rule.map(RepeatWords.init(rule:))
    }

    /// `true` when there is a rule that no preset is: the menu marks Custom… instead.
    public var isCustom: Bool { stored != nil && current == nil }
}

/// A repeat rule in words (issue #312), as the web app shows it ("Every 2 weeks on
/// Saturday"; upstream web/src/lib/recurrenceWords.ts v1.15.0, which builds it from whole
/// messages, never from the stored English). The app turns it into text with the `Repeat`
/// String Catalog (App/Shared/Repeat/Repeat.xcstrings); ``key`` and ``localizationKeys``
/// are its keys, so a Linux test can check every one in English and German.
public struct RepeatWords: Hashable, Sendable {
    /// The pattern's words.
    public enum Phrase: Hashable, Sendable {
        /// "Every day", "Every 3 weeks".
        case every(Int, RepeatRule.Unit)
        /// "Every weekday".
        case workdays
        /// "Every week on Monday, Wednesday and Friday", "Every 2 weeks on Saturday": ISO
        /// weekdays, in week order.
        case weekdays([Int], weeks: Int)
        /// "Every month on day 15".
        case dayOfMonth(Int)
        /// "Every month on the last day".
        case lastDayOfMonth
        /// "Every month on the second weekday"; ordinal 1–4 or -1 (last).
        case workdayOfMonth(Int)
        /// "Every month on the last Friday", "Every year on the last Sunday of March".
        case weekdayOfMonth(Int, weekday: Int, month: Int?)
        /// "Every year on 10 Dec": the yearly preset's label, which names the date.
        case yearlyOn(CalendarDay)
    }

    public var phrase: Phrase
    /// "… after completion".
    public var afterCompletion: Bool
    /// "… until 31 Dec 2026", "…, 10 times".
    public var end: RepeatRule.End

    public init(phrase: Phrase, afterCompletion: Bool = false, end: RepeatRule.End = .never) {
        self.phrase = phrase
        self.afterCompletion = afterCompletion
        self.end = end
    }

    /// `rule` in words.
    public init(rule: RepeatRule) {
        let phrase: Phrase =
            switch rule.pattern {
            case let .interval(count, unit): .every(count, unit)
            case .workdays: .workdays
            case let .weekdays(days, weeks): .weekdays(days.sorted(), weeks: weeks)
            case let .dayOfMonth(day): .dayOfMonth(day)
            case .lastDayOfMonth: .lastDayOfMonth
            case let .workdayOfMonth(ordinal): .workdayOfMonth(ordinal)
            case let .weekdayOfMonth(ordinal, weekday, month): .weekdayOfMonth(ordinal, weekday: weekday, month: month)
            }
        self.init(phrase: phrase, afterCompletion: rule.afterCompletion, end: rule.end)
    }

    /// The catalog key of the pattern's words. `%lld` is a count or a day of the month,
    /// `%@` weekday names (a list), a month's name or a date.
    public var key: String { Self.key(of: phrase) }

    /// The catalog key of `phrase`.
    public static func key(of phrase: Phrase) -> String {
        switch phrase {
        case .every(1, .day): "Every day"
        case .every(1, .week): "Every week"
        case .every(1, .month): "Every month"
        case .every(1, .year): "Every year"
        case .every(_, .day): "Every %lld days"
        case .every(_, .week): "Every %lld weeks"
        case .every(_, .month): "Every %lld months"
        case .every(_, .year): "Every %lld years"
        case .workdays: "Every weekday"
        case .weekdays(_, weeks: 1): "Every week on %@"
        case .weekdays: "Every %lld weeks on %@"
        case .dayOfMonth: "Every month on day %lld"
        case .lastDayOfMonth: "Every month on the last day"
        case let .workdayOfMonth(ordinal): "Every month on the \(ordinalWord(ordinal)) weekday"
        case let .weekdayOfMonth(ordinal, _, nil): "Every month on the \(ordinalWord(ordinal)) %@"
        case let .weekdayOfMonth(ordinal, _, _?): "Every year on the \(ordinalWord(ordinal)) %@ of %@"
        case .yearlyOn: "Every year on %@"
        }
    }

    /// The catalog keys of the endings: the pattern's words go into the first `%@`.
    public static let afterCompletionKey = "%@ after completion"
    public static let untilKey = "%@ until %@"
    public static let onceKey = "%@, 1 time"
    public static let timesKey = "%@, %lld times"
    /// The catalog key that joins the last two weekdays of a list ("Monday and Friday");
    /// the others are joined with ", ".
    public static let listKey = "%@ and %@"

    /// The words in the language of `locale`: `localized` looks a key up in the `Repeat`
    /// table (the app's bundle; the catalog file in tests). Weekday and month names and
    /// dates come from `locale`.
    public func text(locale: Locale, localized: (String) -> String) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = locale
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .current
        func weekday(_ iso: Int) -> String {
            let names = calendar.weekdaySymbols
            return names.indices.contains(iso % 7) ? names[iso % 7] : "\(iso)"
        }
        func date(_ day: CalendarDay, year: Bool) -> String {
            guard let date = calendar.date(from: DateComponents(year: day.year, month: day.month, day: day.day, hour: 12))
            else { return day.description }
            var style = Date.FormatStyle(date: .omitted, time: .omitted, locale: locale, calendar: calendar,
                                         timeZone: calendar.timeZone).day().month(.abbreviated)
            if year { style = style.year() }
            return date.formatted(style)
        }
        func list(_ days: [Int]) -> String {
            let names = days.map(weekday)
            guard names.count > 1 else { return names.first ?? "" }
            let last = Self.fill(localized(Self.listKey), [.text(names[names.count - 2]), .text(names[names.count - 1])])
            return (names.dropLast(2) + [last]).joined(separator: ", ")
        }
        let arguments: [Argument] =
            switch phrase {
            case let .every(count, _): count == 1 ? [] : [.number(count)]
            case .workdays, .lastDayOfMonth, .workdayOfMonth: []
            case let .weekdays(days, weeks): weeks == 1 ? [.text(list(days))] : [.number(weeks), .text(list(days))]
            case let .dayOfMonth(day): [.number(day)]
            case let .weekdayOfMonth(_, day, nil): [.text(weekday(day))]
            case let .weekdayOfMonth(_, day, month?):
                [.text(weekday(day)), .text(calendar.monthSymbols.indices.contains(month - 1) ? calendar.monthSymbols[month - 1] : "\(month)")]
            case let .yearlyOn(day): [.text(date(day, year: false))]
            }
        var words = Self.fill(localized(key), arguments)
        if afterCompletion { words = Self.fill(localized(Self.afterCompletionKey), [.text(words)]) }
        switch end {
        case .never: break
        case let .until(day): words = Self.fill(localized(Self.untilKey), [.text(words), .text(date(day, year: true))])
        case .count(1): words = Self.fill(localized(Self.onceKey), [.text(words)])
        case let .count(count): words = Self.fill(localized(Self.timesKey), [.text(words), .number(count)])
        }
        return words
    }

    /// A value for a placeholder of a catalog text.
    enum Argument {
        case text(String)
        case number(Int)
    }

    /// `format` with its placeholders (`%@`, `%lld`, or positional: `%2$@`, `%1$lld`)
    /// replaced by `arguments`. Replaced rather than formatted: Foundation on Linux has no
    /// `%@` for a Swift string.
    static func fill(_ format: String, _ arguments: [Argument]) -> String {
        var result = ""
        var next = 0
        var rest = Substring(format)
        while let percent = rest.firstIndex(of: "%") {
            result += rest[..<percent]
            var cursor = rest.index(after: percent)
            var digits = ""
            while cursor < rest.endIndex, rest[cursor].isASCII, rest[cursor].isNumber {
                digits.append(rest[cursor])
                cursor = rest.index(after: cursor)
            }
            var position: Int?
            if !digits.isEmpty, cursor < rest.endIndex, rest[cursor] == "$" {
                position = Int(digits).map { $0 - 1 }
                cursor = rest.index(after: cursor)
            } else if !digits.isEmpty {
                // Not a positional placeholder: keep the text as it is.
                result += rest[percent..<cursor]
                rest = rest[cursor...]
                continue
            }
            let tail = rest[cursor...]
            let length = tail.hasPrefix("lld") ? 3 : tail.hasPrefix("@") ? 1 : 0
            guard length > 0 else {
                result.append("%")
                rest = rest[rest.index(after: percent)...]
                continue
            }
            let index = position ?? next
            next += 1
            if arguments.indices.contains(index) {
                switch arguments[index] {
                case let .text(text): result += text
                case let .number(number): result += String(number)
                }
            }
            rest = tail.dropFirst(length)
        }
        return result + rest
    }

    /// "first" … "fourth", "last" (-1): the ordinals of upstream's words.
    private static func ordinalWord(_ ordinal: Int) -> String {
        switch ordinal {
        case 1: "first"
        case 2: "second"
        case 3: "third"
        case 4: "fourth"
        default: "last"
        }
    }

    /// Every key of the words, for the String Catalog test.
    public static let localizationKeys: [String] = {
        var phrases: [Phrase] = [
            .every(1, .day), .every(1, .week), .every(1, .month), .every(1, .year),
            .every(2, .day), .every(2, .week), .every(2, .month), .every(2, .year),
            .workdays, .weekdays([1], weeks: 1), .weekdays([1], weeks: 2), .dayOfMonth(1), .lastDayOfMonth,
            .yearlyOn(CalendarDay(year: 2026, month: 1, day: 1)),
        ]
        for ordinal in [1, 2, 3, 4, -1] {
            phrases += [
                .workdayOfMonth(ordinal), .weekdayOfMonth(ordinal, weekday: 1, month: nil),
                .weekdayOfMonth(ordinal, weekday: 1, month: 1),
            ]
        }
        return phrases.map(key(of:)) + [afterCompletionKey, untilKey, onceKey, timesKey, listKey]
    }()
}

/// The `Repeat` String Catalog (App/Shared/Repeat/Repeat.xcstrings): the Repeat row of the
/// task detail (iPhone and Mac), Quick Add's Repeat chip and the custom rule editor
/// (issue #312).
public enum RepeatStrings {
    /// The table's name.
    public static let table = "Repeat"

    /// Every key of the catalog.
    public static let localizationKeys: [String] =
        RepeatWords.localizationKeys + [
            // The row, the chip and the menu
            "Repeat", "Never", "Custom…", "Stop Repeating", "Repeat: %@", "Opens the repeat choices",
            "Remove repetition",
            // The custom rule editor
            "Custom Repeat", "Rule", "every 2 weeks on monday", "Not a rule I understand", "Cancel", "Done",
            "Rules are written in English, as in the web app: every day, every 2 weeks on monday, every 15th, every last friday, every 3 days after completion, every week for 10 times.",
            // Undo: the toast and VoiceOver (iPhone), Edit › Undo (Mac)
            "Repeat changed", "Repeat stopped", "Repeat Change",
            // Undo: an occurrence completed, with the next one (issue #410)
            UndoActionText.nextOccurrenceKey, UndoActionText.lastOccurrenceKey,
        ]
}
