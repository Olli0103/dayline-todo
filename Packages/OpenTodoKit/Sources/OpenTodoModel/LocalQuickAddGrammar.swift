import Foundation

/// The local phrase grammar. Each result still points to the original input, including its
/// case and spacing. Quotes, URLs and hash/label references shield their contents.
///
/// It lives in OpenTodoModel, with package access, so that Quick Add's on-device parser
/// (`LocalQuickAddParser`, OpenTodoFeatures) and the Watch's dictation
/// (``LocalDuePhrase``, used by OpenTodoWatchBridge, which links no feature code) read
/// the same phrases (issue #350).
package struct LocalQuickAddGrammar {
    package struct Phrase<Value> {
        package let value: Value
        package let range: Range<String.Index>
    }

    package struct Phrases {
        package let dates: [Phrase<CalendarDay>]
        package let times: [Phrase<WallTime>]
        package let repeats: [Phrase<RepeatRule>]
        package let priorities: [Phrase<Int>]
        package let projects: [Phrase<String>]
    }

    package let line: String
    package let today: CalendarDay

    package init(line: String, today: CalendarDay) {
        self.line = line
        self.today = today
    }

    /// The day a time without a date means: the next occurrence of that wall-clock minute.
    /// A time before the day start still belongs to the account's today, on the next
    /// calendar day.
    package static func day(
        forTimeAlone time: WallTime, today: CalendarDay, dayStart: DayStart, now: Date, calendar: Calendar
    ) -> CalendarDay {
        let day = time < dayStart.wallTime ? today.adding(days: 1) : today
        let instant = Due(date: day, time: time, timeZoneIdentifier: calendar.timeZone.identifier).zonedInstant
        let currentMinute = calendar.dateInterval(of: .minute, for: now)?.start ?? now
        return instant.map { $0 < currentMinute } == true ? day.adding(days: 1) : day
    }

    package func phrases() -> Phrases? {
        let protected = matches(Self.protected).map(\.range)
        let references = matches(Self.references, excluding: protected)
        let projects = references.filter { $0[0].hasPrefix("#") }.map {
            Phrase(value: String($0[0].dropFirst()), range: $0.range)
        }
        let literal = protected + references.map(\.range)
        guard let repeats = repeatPhrases(excluding: literal), repeats.count <= 1 else { return nil }

        let reserved = literal + repeats.map(\.range)
        let dateMatches = matches(Self.dates, excluding: reserved)
        // A slash date that could be swapped would depend on the date-order preference.
        guard !dateMatches.contains(where: Self.hasAmbiguousDateOrder) else { return nil }
        let dates = dateMatches.compactMap { match in
            date(match).map { Phrase(value: $0, range: match.range) }
        }
        let times = matches(Self.times, excluding: reserved).compactMap { match in
            Self.time(match).map { Phrase(value: $0, range: match.range) }
        }
        let priorities = matches(Self.priorities, excluding: reserved).compactMap { match in
            Int(match[1]).map { Phrase(value: $0, range: match.range) }
        }
        guard dates.count <= 1, times.count <= 1, priorities.count <= 1 else { return nil }
        if let date = dates.first, let time = times.first, date.range.overlaps(time.range) { return nil }
        return Phrases(dates: dates, times: times, repeats: repeats, priorities: priorities, projects: projects)
    }

    // MARK: - Dates and times

    private func date(_ match: Match) -> CalendarDay? {
        switch match["relative"] {
        case "today", "heute": return today
        case "tomorrow", "morgen": return today.adding(days: 1)
        case "übermorgen", "uebermorgen": return today.adding(days: 2)
        case _ where !match["relative"].isEmpty: return today.adding(days: 2)  // (the) day after tomorrow
        default: break
        }
        if let weekday = Self.weekdays[match["weekday"]] {
            let days = (weekday - today.isoWeekday + 7) % 7
            return today.adding(days: days == 0 ? 7 : days)
        }
        if let count = Int(match["count"]), count > 0 {
            let days = match["weeks"].isEmpty ? count : count * 7
            let result = today.adding(days: days)
            return result.year <= 9999 ? result : nil
        }
        if let month = Int(match["slashMonth"]), let day = Int(match["slashDay"]) {
            return explicitDate(month: month, day: day, year: nil)
        }
        if let day = Int(match["dotDay"]), let month = Int(match["dotMonth"]) {
            return explicitDate(month: month, day: day, year: Int(match["dotYear"]))
        }
        if let month = Self.months[match["monthFirst"]], let day = Int(match["dayAfterMonth"]) {
            return explicitDate(month: month, day: day, year: Int(match["yearAfterDay"]))
        }
        if let day = Int(match["dayFirst"]), let month = Self.months[match["monthAfterDay"]] {
            return explicitDate(month: month, day: day, year: Int(match["yearAfterMonth"]))
        }
        return nil
    }

    private static func hasAmbiguousDateOrder(_ match: Match) -> Bool {
        guard let month = Int(match["slashMonth"]), let day = Int(match["slashDay"]) else { return false }
        return (1...12).contains(month) && (1...12).contains(day) && month != day
    }

    private func explicitDate(month: Int, day: Int, year: Int?) -> CalendarDay? {
        if let year {
            let date = CalendarDay(year: year, month: month, day: day)
            return year > 0 && date.isValid ? date : nil
        }
        // Check a leap year first so impossible month/day pairs never roll forward.
        guard CalendarDay(year: 2000, month: month, day: day).isValid else { return nil }
        var date = CalendarDay(year: today.year, month: month, day: day)
        while date < today || !date.isValid { date.year += 1 }
        return date.year <= 9999 ? date : nil
    }

    private static func time(_ match: Match) -> WallTime? {
        switch match["namedTime"] + match["partOfDay"] {
        case "morning", "morgens": return WallTime(hour: 9)
        case "noon", "mittags": return WallTime(hour: 12)
        case "evening", "abends": return WallTime(hour: 18)
        default: break
        }
        guard let hour = Int(match["hour"]) else { return nil }
        let minute = Int(match["minute"]) ?? 0
        let suffix = match["suffix"]
        guard minute < 60 else { return nil }
        if suffix == "am" || suffix == "pm" {
            guard (1...12).contains(hour) else { return nil }
            return WallTime(hour: hour % 12 + (suffix == "pm" ? 12 : 0), minute: minute)
        }
        guard hour < 24, !match["minute"].isEmpty || suffix == "uhr" else { return nil }
        return WallTime(hour: hour, minute: minute)
    }

    // MARK: - Repetition

    private func repeatPhrases(excluding reserved: [Range<String.Index>]) -> [Phrase<RepeatRule>]? {
        var phrases: [Phrase<RepeatRule>] = []
        let starts = matches(Self.repeatStart, excluding: reserved)
        for start in starts {
            let lower = start.range.lowerBound
            let limit =
                line.index(lower, offsetBy: RepeatRule.maximumLength + 1, limitedBy: line.endIndex)
                ?? line.endIndex
            let boundary = reserved.lazy.map(\.lowerBound).filter { $0 > lower }.min() ?? line.endIndex
            let words = matches(Self.repeatWord, in: lower..<min(limit, boundary))
            let german = start[0] != "every"
            let normalized = words.map { word in
                german ? Self.germanRepeatWords[word[0]] ?? word[0] : word[0]
            }

            // Only RepeatRule decides whether a phrase is complete. Try its longest prefix
            // first so modifiers like "after completion" and "for 3 times" stay with the rule.
            let prefix = normalized.indices.dropFirst().reversed().first { end in
                let length = line.distance(from: lower, to: words[end].range.upperBound)
                guard length <= RepeatRule.maximumLength else { return false }
                return RepeatRule.parse(normalized[...end].joined(separator: " ")) != nil
            }
            if let prefix, let rule = RepeatRule.parse(normalized[...prefix].joined(separator: " ")) {
                var remainder = normalized.dropFirst(prefix + 1)
                if remainder.first == "," {
                    remainder = remainder.dropFirst()
                    if let next = remainder.first, Self.weekdays[next] != nil { return nil }
                }
                if let next = remainder.first, Self.repeatContinuation.contains(next) {
                    // "in 2 days" and "in the morning" can follow a complete rule as due phrases.
                    // A month after "in" belongs to the rule and was consumed if valid.
                    let following = remainder.dropFirst().first
                    let duePhrase = next == "in" && (following.flatMap(Int.init) != nil || following == "the")
                    if !duePhrase { return nil }
                }
                phrases.append(Phrase(value: rule, range: lower..<words[prefix].range.upperBound))
            } else if let next = normalized.dropFirst().first,
                Int(next) != nil || Self.weekdays[words[1][0]] != nil || Self.repeatUnits.contains(next)
            {
                // Incomplete rules must not turn a weekday in the same phrase into a due date.
                return nil
            }
        }
        return phrases
    }

    private static let repeatContinuation: Set<String> = ["after", "until", "for", "on", "and", "of", "in"]
    private static let repeatUnits: Set<String> = ["day", "week", "month", "year", "weekday", "first", "last"]
    private static let germanRepeatWords: [String: String] = {
        var words = [
            "jede": "every", "jeden": "every", "jedes": "every", "alle": "every",
            "tag": "day", "tage": "days", "tagen": "days", "woche": "week", "wochen": "weeks",
            "monat": "month", "monate": "months", "jahr": "year", "jahre": "years",
            "werktag": "weekday", "werktage": "weekdays",
            "am": "on", "und": "and", "nach": "after", "erledigung": "completion",
            "bis": "until", "für": "for", "mal": "times", "im": "in",
            "ersten": "first", "zweiten": "second", "dritten": "third", "vierten": "fourth", "letzten": "last",
        ]
        for (name, day) in weekdays { words[name] = englishWeekdays[day - 1] }
        for (name, month) in months { words[name] = englishMonths[month - 1] }
        return words
    }()

    // MARK: - Phrase patterns

    private static let englishWeekdays = [
        "monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday",
    ]
    private static let germanWeekdays = [
        "montag", "dienstag", "mittwoch", "donnerstag", "freitag", "samstag", "sonntag",
    ]
    private static let englishMonths = [
        "january", "february", "march", "april", "may", "june",
        "july", "august", "september", "october", "november", "december",
    ]
    private static let germanMonths = [
        "januar", "februar", "märz", "april", "mai", "juni",
        "juli", "august", "september", "oktober", "november", "dezember",
    ]

    private static let weekdays: [String: Int] = {
        var result = ["sonnabend": 6]
        for (index, name) in englishWeekdays.enumerated() {
            let german = germanWeekdays[index]
            for spelling in [name, String(name.prefix(3)), german, String(german.prefix(2))] {
                result[spelling] = index + 1
            }
        }
        return result
    }()

    private static let months: [String: Int] = {
        var result = ["sept": 9, "maerz": 3]
        for (index, name) in englishMonths.enumerated() {
            let german = germanMonths[index]
            for spelling in [name, String(name.prefix(3)), german, String(german.prefix(3))] {
                result[spelling] = index + 1
            }
        }
        return result
    }()

    private static let protected = pattern(#""[^"]*(?:"|$)|https?://\S+|[\p{L}\p{M}\p{N}_.+-]+@[\p{L}\p{M}\p{N}.-]+"#)
    private static let references = bounded(##"[#@][\p{L}\p{M}\p{N}_/-]+"##)
    private static let priorities = bounded(#"p([1-4])"#)
    private static let repeatStart = bounded("every|jede[ns]?|alle")
    private static let repeatWord = pattern(#"[\p{L}\p{M}\p{N}]+(?:-[\p{L}\p{M}\p{N}]+)*|[^\s]"#)

    private static let dates: NSRegularExpression = {
        let weekday = weekdays.keys.sorted().joined(separator: "|")
        let month = months.keys.sorted().joined(separator: "|")
        return bounded(
            [
                #"(?<relative>today|heute|(?:the\h+)?day\h+after\h+tomorrow|tomorrow|morgen|übermorgen|uebermorgen)"#,
                #"(?:(?:next|nächste[nrsm]?|naechste[nrsm]?)\h+)?(?<weekday>\#(weekday))"#,
                #"in\h+(?<count>[0-9]{1,6})\h+(?:days?|tag|tagen?|(?<weeks>weeks?|wochen?))"#,
                #"(?<![0-9][./:-])(?<slashMonth>[0-9]{1,2})/(?<slashDay>[0-9]{1,2})(?![./:-][0-9]|/)"#,
                #"(?<![0-9][./:-])(?<dotDay>[0-9]{1,2})\.(?<dotMonth>[0-9]{1,2})\.(?<dotYear>[0-9]{4})?(?![./:-][0-9])"#,
                #"(?<monthFirst>\#(month))\.?\h+(?<dayAfterMonth>[0-9]{1,2})(?:\h+(?<yearAfterDay>[0-9]{4}))?(?![./:-][0-9])"#,
                #"(?<![0-9][./:-])(?<dayFirst>[0-9]{1,2})\.?\h+(?<monthAfterDay>\#(month))(?:\.?\h+(?<yearAfterMonth>[0-9]{4}))?"#,
            ].joined(separator: "|"))
    }()

    private static let times = bounded(
        [
            #"(?:at\h+)?(?<namedTime>noon|mittags|morgens|abends)"#,
            #"in\h+the\h+(?<partOfDay>morning|evening)"#,
            #"(?:(?:at|um)\h+)?(?<![0-9][.:/+-])(?=[0-9]{1,2}(?::|\h*(?:am|pm|uhr)))"#
                + #"(?<hour>[0-9]{1,2})(?::(?<minute>[0-9]{2}))?(?:\h*(?<suffix>am|pm|uhr))?(?![.:/+-][0-9])"#,
        ].joined(separator: "|"))

    private static func bounded(_ source: String) -> NSRegularExpression {
        let word = #"[\p{L}\p{M}\p{N}_]"#
        return pattern("(?<!\(word))(?:\(source))(?!\(word))")
    }

    private static func pattern(_ source: String) -> NSRegularExpression {
        do {
            return try NSRegularExpression(pattern: source, options: .caseInsensitive)
        } catch {
            preconditionFailure("Invalid local Quick Add grammar: \(error)")
        }
    }

    private struct Match {
        let range: Range<String.Index>
        let line: String
        let result: NSTextCheckingResult

        subscript(_ index: Int) -> String { text(in: result.range(at: index)) }
        subscript(_ name: String) -> String { text(in: result.range(withName: name)) }

        private func text(in range: NSRange) -> String {
            Range(range, in: line).map { String(line[$0]).lowercased() } ?? ""
        }
    }

    private func matches(
        _ pattern: NSRegularExpression, in region: Range<String.Index>? = nil,
        excluding reserved: [Range<String.Index>] = []
    ) -> [Match] {
        let range = NSRange(region ?? line.startIndex..<line.endIndex, in: line)
        return pattern.matches(in: line, range: range).compactMap { match in
            guard let span = Range(match.range, in: line), !reserved.contains(where: { $0.overlaps(span) }) else {
                return nil
            }
            return Match(range: span, line: line, result: match)
        }
    }
}
