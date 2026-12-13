import Foundation

/// What the client knows when it resolves a phrase: the device's "today" and "now" and the
/// account's week start. The server's quick-add parse takes the same inputs (`today`,
/// `now`, and the account's `week_start`), see docs/server-contract.md ("Quick-add parse").
public struct ResolveContext: Sendable {
    public var today: CivilDate
    public var now: ClockTime
    /// ISO weekday the week starts on (1 = Monday, the server's default).
    public var weekStart: Int

    public init(today: CivilDate, now: ClockTime, weekStart: Int = 1) {
        self.today = today
        self.now = now
        self.weekStart = weekStart
    }
}

/// The fields a "when" phrase sets, in the server's terms: `due {date, time?}`, `deadline`,
/// `evening`, `start: "someday"`.
public struct WhenFields: Equatable, Sendable, CustomStringConvertible {
    public var dueDate: CivilDate?
    public var dueTime: ClockTime?
    public var deadline: CivilDate?
    public var evening = false
    public var someday = false

    public init(
        dueDate: CivilDate? = nil, dueTime: ClockTime? = nil, deadline: CivilDate? = nil,
        evening: Bool = false, someday: Bool = false
    ) {
        self.dueDate = dueDate
        self.dueTime = dueTime
        self.deadline = deadline
        self.evening = evening
        self.someday = someday
    }

    public static let none = WhenFields()

    public var description: String {
        var parts: [String] = []
        if let dueDate { parts.append("due " + dueDate.description + (dueTime.map { " " + $0.description } ?? "")) }
        if let deadline { parts.append("deadline \(deadline)") }
        if evening { parts.append("evening") }
        if someday { parts.append("someday") }
        return parts.isEmpty ? "-" : parts.joined(separator: ", ")
    }
}

/// The result of resolving one phrase: the fields plus the words that were not understood.
public struct WhenResolution: Sendable {
    public var fields: WhenFields
    public var unread: [String]
}

/// SPIKE ONLY. A small resolver for spoken "when" phrases in English and German, written
/// from the behaviour described in upstream's quick-add guide (docs/quick-add.md at v1.15.0,
/// "Dates and times"), not from its code. It covers what the fixtures need: today/tomorrow/
/// day after tomorrow, weekdays and "next <weekday>", next week/month, "in N days/weeks/
/// months", day-month dates, dotted dates, times, tonight, someday, and `by`/`bis` deadlines.
///
/// It exists to show that the model only has to copy words; turning words into dates stays
/// deterministic client code (or the server's `POST /api/v1/quick-add/parse`). It is not the
/// proposed production implementation; see docs/ramble-options.md, question 3.
/// A stretch of the note's tokens that holds a task's source words.
public struct NoteStretch: Sendable, Equatable {
    public let start: Int
    public let end: Int
    public let tokens: [String]
    /// Note words inside the stretch that the source left out.
    public let leftOut: Int
}

public enum WhenResolver {
    public static func resolve(_ phrase: String, in ctx: ResolveContext) -> WhenResolution {
        var p = Parser(tokens: tokenize(phrase), ctx: ctx)
        p.run()
        return WhenResolution(fields: p.finish(), unread: p.unread)
    }

    /// Spike v4: reads the date from a task's source words, the part of the note the task came
    /// from, copied verbatim by the model. Title words are simply left unread. A spoken
    /// correction ("nein", "ach nein", "no wait", "ich meine", "I mean") splits the words, and the
    /// last part that holds a date wins; within a part the first date wins, as in `resolve`.
    /// In the app the same would go to the server's `POST /api/v1/quick-add/parse`, one part at a
    /// time, after the client has split at the correction.
    public static func resolveSpan(_ span: String, in ctx: ResolveContext) -> WhenFields {
        resolveSpan(tokens: tokenize(span), in: ctx)
    }

    static func resolveSpan(tokens: [String], in ctx: ResolveContext) -> WhenFields {
        var parts: [[String]] = [[]]
        var k = 0
        while k < tokens.count {
            let t = tokens[k]
            let next = k + 1 < tokens.count ? tokens[k + 1] : nil
            if t == "nein" || t == "korrektur" {
                parts.append([])
                k += 1
                continue
            }
            if (t == "no" && (next == "wait" || next == "sorry")) || (t == "ich" && next == "meine")
                || (t == "i" && next == "mean")
            {
                parts.append([])
                k += 2
                continue
            }
            parts[parts.count - 1].append(t)
            k += 1
        }
        for part in parts.reversed() {
            var p = Parser(tokens: part, ctx: ctx)
            p.run()
            let fields = p.finish()
            if fields != .none { return fields }
        }
        return .none
    }

    /// Spike v5: where the source words sit in the note. Run 4 showed the model leaving words out
    /// of a source, mostly the spoken correction ("Ich muss am Donnerstag die Hecke schneiden" for
    /// "Ich muss am Dienstag, nein, Donnerstag die Hecke schneiden"). So the source words count when
    /// they occur in the note in the same order, with at most `slack` note words left out in
    /// between; the date is then read from the note's own words over that stretch, correction
    /// included. A word the model added, changed or translated means no stretch, so no date.
    public static func noteStretch(for source: String, in note: String, slack: Int = 8) -> NoteStretch? {
        func key(_ t: String) -> String { t.hasSuffix(".") ? String(t.dropLast()) : t }
        let s = tokenize(source).map(key)
        let noteTokens = tokenize(note)
        let n = noteTokens.map(key)
        guard let first = s.first else { return nil }
        var best: NoteStretch?
        for start in n.indices where n[start] == first {
            var matched = 1
            var end = start
            var k = start + 1
            while matched < s.count, k < n.count, k - start + 1 - (matched + 1) <= slack {
                if n[k] == s[matched] {
                    matched += 1
                    end = k
                }
                k += 1
            }
            guard matched == s.count else { continue }
            let left = (end - start + 1) - s.count
            if left <= slack, best == nil || left < best!.leftOut {
                best = NoteStretch(start: start, end: end, tokens: Array(noteTokens[start...end]), leftOut: left)
            }
        }
        return best
    }

    /// Lowercases, removes accents (ü → u, ä → a), and splits on spaces and commas. Keeps
    /// dots and colons inside tokens, because "15." and "12.1." and "14:30" mean something.
    static func tokenize(_ phrase: String) -> [String] {
        let folded = phrase.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
        let separators = CharacterSet(charactersIn: " ,;!?\"'()\n\t")
        return folded.components(separatedBy: separators)
            .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "-")) }
            .map { token in
                // A sentence-final dot on a word goes; on a number it stays ("15.", "12.1.").
                if token.hasSuffix("."), token.dropLast().allSatisfy({ $0.isLetter }) { return String(token.dropLast()) }
                return token
            }
            .filter { !$0.isEmpty }
    }
}

// MARK: - Vocabulary (English and German, folded: no accents; "ue"/"ae" spellings listed too)

private let weekdays: [String: Int] = [
    "monday": 1, "mon": 1, "tuesday": 2, "tue": 2, "tues": 2, "wednesday": 3, "wed": 3, "thursday": 4,
    "thu": 4, "thurs": 4, "friday": 5, "fri": 5, "saturday": 6, "sat": 6, "sunday": 7, "sun": 7,
    "montag": 1, "dienstag": 2, "mittwoch": 3, "donnerstag": 4, "freitag": 5, "samstag": 6,
    "sonnabend": 6, "sonntag": 7,
]

private let months: [String: Int] = [
    "january": 1, "jan": 1, "february": 2, "feb": 2, "march": 3, "mar": 3, "april": 4, "apr": 4, "may": 5,
    "june": 6, "jun": 6, "july": 7, "jul": 7, "august": 8, "aug": 8, "september": 9, "sep": 9, "sept": 9,
    "october": 10, "oct": 10, "november": 11, "nov": 11, "december": 12, "dec": 12,
    "januar": 1, "janner": 1, "februar": 2, "marz": 3, "maerz": 3, "mai": 5, "juni": 6, "juli": 7,
    "oktober": 10, "dezember": 12,
]

/// "next" in both languages (German inflections included).
private let nextWords: Set<String> = [
    "next", "nachsten", "nachster", "nachste", "nachstes", "nachstem", "naechsten", "naechster", "naechste",
]
/// "this" before a weekday: same as the bare weekday.
private let thisWords: Set<String> = ["this", "diesen", "diesem", "dieser", "diese"]
/// Words that may stand around a date without changing it.
private let fillers: Set<String> = [
    "on", "due", "the", "at", "of", "for", "am", "an", "den", "dem", "zum", "um", "fur", "ab", "ja", "also",
    "erst",  // "erst am Samstag" = "not before Saturday": the date is the same
]

private struct Parser {
    let tokens: [String]
    let ctx: ResolveContext
    var i = 0
    var date: CivilDate?
    var time: ClockTime?
    var dateIsDeadline = false
    var byPending = false
    var evening = false
    var someday = false
    var unread: [String] = []

    init(tokens: [String], ctx: ResolveContext) {
        self.tokens = tokens
        self.ctx = ctx
    }

    func at(_ k: Int) -> String? { k < tokens.count ? tokens[k] : nil }

    mutating func run() {
        while i < tokens.count {
            if step() { continue }
            let t = tokens[i]
            if fillers.contains(t) {
                i += 1
            } else {
                // "by"/"bis" counts only right before a date ("bis" in "bis dahin" or a title
                // word in between ends it), so a deadline never jumps over other words.
                byPending = false
                unread.append(t)
                i += 1
            }
        }
    }

    /// The first date wins; a later one stays unread, as on the server ("When a line has two
    /// dates, the first one counts").
    mutating func setDate(_ d: CivilDate, consumed: Int) {
        if date == nil {
            date = d
            if byPending {
                dateIsDeadline = true
                byPending = false
            }
        } else {
            unread.append(contentsOf: tokens[i..<min(i + consumed, tokens.count)])
        }
        i += consumed
    }

    mutating func setTime(_ t: ClockTime, consumed: Int) {
        if time == nil {
            time = t
            byPending = false
        } else {
            unread.append(contentsOf: tokens[i..<min(i + consumed, tokens.count)])
        }
        i += consumed
    }

    mutating func step() -> Bool {
        let t = tokens[i]
        let t1 = at(i + 1)
        let t2 = at(i + 2)
        let today = ctx.today

        // Deadline markers.
        if t == "by" || t == "bis" || t == "deadline" || t == "frist" {
            byPending = true
            i += 1
            return true
        }
        // Someday.
        if t == "someday" || t == "irgendwann" {
            someday = true
            i += 1
            return true
        }
        if t == "some", t1 == "day" {
            someday = true
            i += 2
            return true
        }
        // Tonight / this evening / heute Abend.
        if t == "tonight" {
            evening = true
            setDate(today, consumed: 1)
            return true
        }
        if (t == "this" && t1 == "evening") || (t == "heute" && t1 == "abend") {
            evening = true
            setDate(today, consumed: 2)
            return true
        }
        // Relative days.
        if t == "today" || t == "heute" {
            setDate(today, consumed: 1)
            return true
        }
        if t == "day", t1 == "after", t2 == "tomorrow" {
            setDate(today.adding(days: 2), consumed: 3)
            return true
        }
        if t == "ubermorgen" || t == "uebermorgen" {
            setDate(today.adding(days: 2), consumed: 1)
            return true
        }
        if t == "tomorrow" || t == "morgen" {
            setDate(today.adding(days: 1), consumed: 1)
            return true
        }
        // next week / next month / next <weekday>.
        if nextWords.contains(t), let t1 {
            if t1 == "week" || t1 == "woche" {
                setDate(startOfWeek(today).adding(days: 7), consumed: 2)
                return true
            }
            if t1 == "month" || t1 == "monat" {
                setDate(CivilDate(today.year, today.month, 1).adding(months: 1), consumed: 2)
                return true
            }
            if let wd = weekdays[t1] {
                setDate(nextWeekday(wd), consumed: 2)
                return true
            }
        }
        if thisWords.contains(t), let t1, let wd = weekdays[t1] {
            setDate(bareWeekday(wd), consumed: 2)
            return true
        }
        if let wd = weekdays[t] {
            setDate(bareWeekday(wd), consumed: 1)
            return true
        }
        // in N days / weeks / months.
        if t == "in", let t1, let t2, let n = count(t1) {
            switch t2 {
            case "day", "days", "tag", "tagen", "tage":
                setDate(today.adding(days: n), consumed: 3)
                return true
            case "week", "weeks", "woche", "wochen":
                setDate(today.adding(days: 7 * n), consumed: 3)
                return true
            case "month", "months", "monat", "monaten", "monate":
                setDate(today.adding(months: n), consumed: 3)
                return true
            default: break
            }
        }
        // Dates: "15. dezember", "15 december", "15th of december", "december 20th", "12.1.", "12.1.2027".
        if let d = dayNumber(t) {
            var k = i + 1
            if at(k) == "of" { k += 1 }
            if let m = at(k).flatMap({ months[$0] }) {
                let (date, used) = dated(day: d, month: m, yearToken: at(k + 1))
                if let date {
                    setDate(date, consumed: k - i + 1 + used)
                    return true
                }
            }
        }
        if let m = months[t], let t1, let d = dayNumber(t1) {
            let (date, used) = dated(day: d, month: m, yearToken: t2)
            if let date {
                setDate(date, consumed: 2 + used)
                return true
            }
        }
        if let date = dottedDate(t) {
            setDate(date, consumed: 1)
            return true
        }
        // Times.
        if t == "noon" || t == "mittags" {
            setTime(ClockTime(12, 0), consumed: 1)
            return true
        }
        if t == "midnight" || t == "mitternacht" {
            setTime(ClockTime(0, 0), consumed: 1)
            return true
        }
        if let (time, used) = clockTime(at: i, afterMarker: false) {
            setTime(time, consumed: used)
            return true
        }
        if t == "at" || t == "um", let (time, used) = clockTime(at: i + 1, afterMarker: true) {
            setTime(time, consumed: used + 1)
            return true
        }
        return false
    }

    // MARK: Pieces

    /// "2", "a", "one", "ein", "einer", "einem", "zwei" … : small counts after "in".
    func count(_ s: String) -> Int? {
        if let n = Int(s), n > 0 { return n }
        let words: [String: Int] = [
            "a": 1, "an": 1, "one": 1, "ein": 1, "eine": 1, "einer": 1, "einem": 1, "einen": 1,
        ]
        return words[s]
    }

    /// "15", "15.", "15th", "1st", "2nd", "3rd".
    func dayNumber(_ s: String) -> Int? {
        var core = s
        for suffix in ["st", "nd", "rd", "th", "."] where core.hasSuffix(suffix) {
            core = String(core.dropLast(suffix.count))
            break
        }
        guard let n = Int(core), (1...31).contains(n) else { return nil }
        return n
    }

    /// A day and month, with an optional year token right after; without a year the next
    /// time it comes round, today included.
    func dated(day: Int, month: Int, yearToken: String?) -> (CivilDate?, Int) {
        if let yt = yearToken, yt.count == 4, let y = Int(yt) {
            return (CivilDate.isValid(year: y, month: month, day: day) ? CivilDate(y, month, day) : nil, 1)
        }
        return (nextOccurrence(day: day, month: month), 0)
    }

    func nextOccurrence(day: Int, month: Int) -> CivilDate? {
        for y in ctx.today.year...(ctx.today.year + 4) where CivilDate.isValid(year: y, month: month, day: day) {
            let d = CivilDate(y, month, day)
            if d >= ctx.today { return d }
        }
        return nil
    }

    /// Day-month order with dots: "12.1." or "12.1.2027" (the account's order is day/month for
    /// German; month/day numeric forms are not in the fixtures).
    func dottedDate(_ s: String) -> CivilDate? {
        let parts = s.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3 || (parts.count == 4 && parts[3].isEmpty) else { return nil }
        guard let d = Int(parts[0]), let m = Int(parts[1]) else { return nil }
        if parts[2].isEmpty { return nextOccurrence(day: d, month: m) }
        guard let y = Int(parts[2]), parts[2].count == 4, CivilDate.isValid(year: y, month: m, day: d) else { return nil }
        return CivilDate(y, m, d)
    }

    /// "14:30", "14:30 uhr", "9 uhr", "3pm", "3 pm", "3:30pm"; a bare hour only after "at"/"um"
    /// (bare numbers are never times on the server: "Buy 3 apples"). Without am/pm, 24-hour.
    func clockTime(at k: Int, afterMarker: Bool) -> (ClockTime, Int)? {
        guard let s = at(k) else { return nil }
        // A sentence-final dot after a time ("Call mom at 9.") is punctuation here: dates such
        // as "15." are read before times.
        var core = s.hasSuffix(".") ? String(s.dropLast()) : s
        var meridiem: String?
        for m in ["am", "pm"] where core.hasSuffix(m) && core.count > 2 {
            meridiem = m
            core = String(core.dropLast(2))
        }
        var used = 1
        if meridiem == nil, let next = at(k + 1), next == "am" || next == "pm" || next == "a.m" || next == "p.m" {
            meridiem = next.hasPrefix("a") ? "am" : "pm"
            used = 2
        }
        let hm = core.split(separator: ":")
        guard hm.count == 1 || hm.count == 2, let h = Int(hm[0]) else { return nil }
        let minute = hm.count == 2 ? Int(hm[1]) : 0
        guard let minute, (0...59).contains(minute) else { return nil }
        var hour = h
        if let meridiem {
            guard (1...12).contains(hour) else { return nil }
            if meridiem == "pm", hour != 12 { hour += 12 }
            if meridiem == "am", hour == 12 { hour = 0 }
        } else {
            guard (0...23).contains(hour) else { return nil }
        }
        let hasUhr = at(k + used) == "uhr"
        if hasUhr { used += 1 }
        // A plain number is a time only after "at"/"um", or with ":", "uhr", am or pm.
        guard afterMarker || meridiem != nil || hasUhr || hm.count == 2 else { return nil }
        return (ClockTime(hour, minute), used)
    }

    func startOfWeek(_ d: CivilDate) -> CivilDate {
        d.adding(days: -((d.weekday - ctx.weekStart + 7) % 7))
    }

    /// The next such weekday after today ("on a Friday, fri means next Friday").
    func bareWeekday(_ wd: Int) -> CivilDate {
        let delta = (wd - ctx.today.weekday + 7) % 7
        return ctx.today.adding(days: delta == 0 ? 7 : delta)
    }

    /// "next Monday": the bare weekday, unless that day is still in the current week; then
    /// the one a week later.
    func nextWeekday(_ wd: Int) -> CivilDate {
        let bare = bareWeekday(wd)
        let endOfWeek = startOfWeek(ctx.today).adding(days: 6)
        return bare <= endOfWeek ? bare.adding(days: 7) : bare
    }

    // MARK: Result

    func finish() -> WhenFields {
        var f = WhenFields(evening: evening)
        if dateIsDeadline, let date, time == nil {
            // "by Friday" / "bis Freitag": a deadline, which has no time. "by Friday 5pm" and
            // "by 5pm" stay due times, as on the server.
            f.deadline = date
            return f
        }
        if let date {
            f.dueDate = date
            f.dueTime = time
        } else if let time {
            f.dueDate = resolveTimeOnly(time)
            f.dueTime = time
        }
        // "someday" with a date stays text on the server; with no date it parks the task.
        if someday, f.dueDate == nil, f.deadline == nil { f.someday = true }
        return f
    }

    /// A time without a date: today, or tomorrow once that time has passed at `now`.
    func resolveTimeOnly(_ time: ClockTime) -> CivilDate {
        time < ctx.now ? ctx.today.adding(days: 1) : ctx.today
    }
}
