import Foundation
import OpenTodoAPI
import OpenTodoModel
import OpenTodoRepository

/// Quick Add's live parser (issue #313): the server's `POST /api/v1/quick-add/parse`
/// through the account's repository (``Repository/parseQuickAdd(_:today:now:)``), which
/// keeps to the route's 60 requests a minute. `today` and `now` are the device's
/// calendar date and wall-clock time in `calendar`, as upstream asks ("send `today` and
/// `now` from the device", docs/api.md v1.15.0, "Quick-add parse").
///
/// The answer is mapped to Quick Add's tokens by ``QuickAddParseMapping``. A failure throws
/// so ``FallbackQuickAddParser`` can use the local parser when appropriate.
public struct ServerQuickAddParser: QuickAddParsing {
    /// Asks the server about one line, with the device's date and wall time.
    public typealias Ask = @Sendable (_ line: String, _ today: CalendarDay, _ now: WallTime) async throws
        -> QuickAddParseAnswer?

    private let ask: Ask
    private let calendar: Calendar
    private let now: @Sendable () -> Date

    /// The app's parser, on the account's repository.
    public init(
        repository: any Repository, calendar: Calendar = .current, now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.init(calendar: calendar, now: now) { line, today, wallTime in
            try await repository.parseQuickAdd(line, today: today, now: wallTime)
        }
    }

    /// A parser that asks `ask` (tests and previews).
    public init(calendar: Calendar = .current, now: @escaping @Sendable () -> Date = { Date() }, ask: @escaping Ask) {
        self.ask = ask
        self.calendar = calendar
        self.now = now
    }

    public func parse(_ line: String) async throws -> QuickAddParseResult? {
        let moment = now()
        let clock = calendar.dateComponents([.hour, .minute], from: moment)
        let wallTime = WallTime(hour: clock.hour ?? 0, minute: clock.minute ?? 0)
        guard let answer = try await ask(line, CalendarDay(moment, in: calendar), wallTime) else { return nil }
        return QuickAddParseMapping.result(for: answer, line: line)
    }
}

/// How an answer of the parse route becomes Quick Add's tokens (issue #313).
///
/// - **Chips carry the positions.** Each chip names the part of the line it comes from in
///   UTF-16 code units (upstream internal/httpapi/quickadd.go v1.15.0, `utf16Index`); they
///   are converted to the `Character` offsets of ``QuickAddToken/range``. A `due` chip
///   becomes a due token with `fields.due`, a `priority` chip a priority token with
///   `fields.priority`, a `project` chip a project token with `fields.project_id`, a
///   `recurrence` chip a repeat token with `fields.recurrence` (issue #312), and, when no
///   due chip names a date, `fields.due` as the rule's first date. A chip whose field is
///   missing, or whose span is not in the line, is left out. Other kinds (deadline,
///   evening, day part, someday, sector, labels, energy, estimate, reminders, links,
///   unmatched) are not mapped yet: their words stay in the title.
/// - **One recognised part has no chip.** When a line has a date *and* a time ("tomorrow
///   3pm"), the server writes one due chip on the date's words and none for the time's
///   ("the date chip already shows the time", upstream `chipsOf`), yet the time leaves the
///   answer's `title`. The time's words are found as upstream's web client knows them
///   from its own parser: the words the line has and `title` lacks. The line's words are
///   matched with the title's from the end, so a repeated word ("3pm 3pm") is taken where
///   the parser took it, at its first occurrence; words under a chip and `~energy` words
///   are not counted. Those words become due tokens as well. When the words cannot be
///   matched with the title, only the chips are used.
public enum QuickAddParseMapping {
    /// The tokens `answer` recognises in `line`, the line that was sent.
    public static func result(for answer: QuickAddParseAnswer, line: String) -> QuickAddParseResult {
        let offsets = UTF16Offsets(line)
        var tokens: [QuickAddToken] = []
        var dueChip = false
        let datedWords = answer.chips.contains { $0.kind == "due" }
        for chip in answer.chips {
            guard let value = value(of: chip, fields: answer.fields, datedWords: datedWords),
                let range = offsets.characters(chip)
            else {
                continue
            }
            if case .due = value { dueChip = true }
            if let token = QuickAddToken(value: value, range: range, in: line) { tokens.append(token) }
        }
        if dueChip, let due = answer.fields.due, due.time != nil {
            let covered = answer.chips.filter { $0.kind != "unmatched" }.compactMap(offsets.characters)
            for range in unchippedWords(in: line, title: answer.title, covered: covered) {
                if let token = QuickAddToken(value: .due(due), range: range, in: line) { tokens.append(token) }
            }
        }
        return QuickAddParseResult(tokens: tokens.sorted { $0.range.lowerBound < $1.range.lowerBound })
    }

    /// What `chip` sets. A `recurrence` chip carries `fields.due` as the rule's first date
    /// when no due chip names a date (`datedWords`): the route then dates the task by the
    /// rule alone ("Water plants every Monday" is due on the next Monday).
    private static func value(of chip: QuickAddParseAnswer.Chip, fields: QuickAddParseAnswer.Fields, datedWords: Bool)
        -> QuickAddToken.Value?
    {
        switch chip.kind {
        case "due": fields.due.map { .due($0) }
        case "priority": fields.priority.map { .priority($0) }
        case "project": fields.projectID.map { .project($0) }
        case "recurrence": fields.recurrence.map { .recurrence($0, firstDue: datedWords ? nil : fields.due) }
        default: nil
        }
    }

    /// The words of `line` (as `Character` ranges) that `title` lacks and no chip covers.
    /// Empty when the line's other words do not spell out `title`.
    static func unchippedWords(in line: String, title: String, covered: [Range<Int>]) -> [Range<Int>] {
        let characters = Array(line)
        var words: [(range: Range<Int>, text: String)] = []
        var start: Int?
        for index in 0...characters.count {
            let isSpace = index == characters.count || characters[index].isWhitespace
            if isSpace, let begin = start {
                // The quote characters leave the title (upstream `stripSpans`).
                let text = String(characters[begin..<index].filter { $0 != "\"" })
                if !text.isEmpty { words.append((begin..<index, text)) }
                start = nil
            } else if !isSpace, start == nil {
                start = index
            }
        }
        var titleWords = title.split(whereSeparator: \.isWhitespace).map(String.init)
        var removed: [Range<Int>] = []
        for word in words.reversed() {
            if covered.contains(where: { $0.overlaps(word.range) }) { continue }
            if titleWords.last == word.text {
                titleWords.removeLast()
            } else if !word.text.hasPrefix("~") {
                removed.append(word.range)
            }
        }
        guard titleWords.isEmpty else { return [] }
        return removed.reversed()
    }

    /// Converts UTF-16 offsets of a line to `Character` offsets.
    private struct UTF16Offsets {
        /// The UTF-16 offset each `Character` starts at, and the line's length last.
        private let starts: [Int]

        init(_ line: String) {
            var starts: [Int] = []
            var offset = 0
            for character in line {
                starts.append(offset)
                offset += character.utf16.count
            }
            starts.append(offset)
            self.starts = starts
        }

        /// The characters `chip` spans: from the one its start falls in to the one its
        /// end falls in. `nil` for an empty or reversed span, or one outside the line.
        func characters(_ chip: QuickAddParseAnswer.Chip) -> Range<Int>? {
            guard chip.start >= 0, chip.end > chip.start, let total = starts.last, chip.end <= total,
                let lower = starts.lastIndex(where: { $0 <= chip.start }),
                let upper = starts.firstIndex(where: { $0 >= chip.end })
            else { return nil }
            return lower..<upper
        }
    }
}
