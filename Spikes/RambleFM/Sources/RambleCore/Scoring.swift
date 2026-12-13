import Foundation

/// Lowercase without accents, for comparing names and titles.
public func fold(_ s: String) -> String {
    s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
        .trimmingCharacters(in: .whitespacesAndNewlines)
}

/// Looks up the fixture projects and labels. The model's tools use `search`; the client uses
/// `exact` to turn a returned name back into an id, so an invented name is never saved.
public enum Catalog {
    /// Exact name (accents, case, spaces, "-" and "_" ignored), then a unique prefix, then names
    /// that contain the query or are contained in it. At most three.
    public static func searchProjects(_ query: String) -> [FixtureProject] {
        search(query, in: Fixtures.projects, name: \.name)
    }

    public static func searchLabels(_ query: String) -> [FixtureLabel] {
        search(query, in: Fixtures.labels, name: \.name)
    }

    public static func project(named name: String) -> FixtureProject? {
        let key = squash(name)
        return Fixtures.projects.first { squash($0.name) == key }
    }

    public static func label(named name: String) -> FixtureLabel? {
        let key = squash(name)
        return Fixtures.labels.first { squash($0.name) == key }
    }

    static func squash(_ s: String) -> String {
        fold(s).filter { !" -_".contains($0) }
    }

    static func search<T>(_ query: String, in items: [T], name: KeyPath<T, String>) -> [T] {
        let q = squash(query)
        guard !q.isEmpty else { return [] }
        let exact = items.filter { squash($0[keyPath: name]) == q }
        if !exact.isEmpty { return exact }
        let prefix = items.filter { squash($0[keyPath: name]).hasPrefix(q) }
        if prefix.count == 1 { return prefix }
        let loose = items.filter {
            let n = squash($0[keyPath: name])
            return n.contains(q) || q.contains(n)
        }
        return Array(loose.prefix(3))
    }
}

/// One proposed task after the client has checked it: the model's words, the resolved
/// fields, and the ids the client found for the names the model returned.
public struct Proposal: Sendable {
    public var title: String
    public var whenPhrase: String
    public var when: WhenFields
    public var projectName: String
    public var projectID: String?
    public var labelNames: [String]
    public var labelIDs: Set<String>
    public var priority: Int
    /// What the client had to drop or could not read (an unknown project, unread date words).
    public var notes: [String]

    public init(
        title: String, whenPhrase: String, when: WhenFields, projectName: String, labelNames: [String],
        priority: Int, extraNotes: [String] = []
    ) {
        self.title = title
        self.whenPhrase = whenPhrase
        self.when = when
        self.projectName = projectName
        self.labelNames = labelNames
        self.priority = (1...4).contains(priority) ? priority : 4
        var notes = extraNotes
        let trimmedProject = projectName.trimmingCharacters(in: .whitespaces)
        if trimmedProject.isEmpty {
            projectID = nil
        } else if let p = Catalog.project(named: trimmedProject) {
            projectID = p.id
        } else {
            projectID = nil
            notes.append("dropped unknown project \"\(trimmedProject)\"")
        }
        var ids = Set<String>()
        for name in labelNames where !name.trimmingCharacters(in: .whitespaces).isEmpty {
            if let l = Catalog.label(named: name) {
                ids.insert(l.id)
            } else {
                notes.append("dropped unknown label \"\(name)\"")
            }
        }
        labelIDs = ids
        self.notes = notes
    }

    /// The notools variant: the model copied the spoken words for when, project and labels;
    /// the client resolves all three. A project or label counts only when the spoken words
    /// match exactly one existing name (exact, unique prefix, or containment).
    public static func fromSpoken(
        title: String, whenPhrase: String, projectWords: String, labelWords: [String], priority: Int,
        context: ResolveContext = Fixtures.context
    ) -> Proposal {
        var notes: [String] = []
        var projectName = ""
        let pw = projectWords.trimmingCharacters(in: .whitespaces)
        if !pw.isEmpty {
            let hits = Catalog.searchProjects(pw)
            if hits.count == 1 {
                projectName = hits[0].name
            } else {
                notes.append("unresolved project words \"\(pw)\" (\(hits.count) matches)")
            }
        }
        var labelNames: [String] = []
        for lw in labelWords.map({ $0.trimmingCharacters(in: .whitespaces) }) where !lw.isEmpty {
            let hits = Catalog.searchLabels(lw)
            if hits.count == 1 {
                labelNames.append(hits[0].name)
            } else {
                notes.append("unresolved label words \"\(lw)\" (\(hits.count) matches)")
            }
        }
        var p = fromPhrase(
            title: title, whenPhrase: whenPhrase, projectName: projectName, labelNames: labelNames,
            priority: priority, context: context)
        p.notes.insert(contentsOf: notes, at: 0)
        return p
    }

    /// The phrase variant: the model copied the words, the client resolves them.
    public static func fromPhrase(
        title: String, whenPhrase: String, projectName: String, labelNames: [String], priority: Int,
        context: ResolveContext = Fixtures.context
    ) -> Proposal {
        let phrase = whenPhrase.trimmingCharacters(in: .whitespacesAndNewlines)
        var notes: [String] = []
        var fields = WhenFields.none
        if !phrase.isEmpty {
            let r = WhenResolver.resolve(phrase, in: context)
            fields = r.fields
            if fields == .none {
                // A placeholder such as "nichts angegeben" or "none": treated as no date.
                notes.append("ignored when-words without a date: \"\(phrase)\"")
            } else if !r.unread.isEmpty {
                notes.append("unread when-words: \(r.unread.joined(separator: " "))")
            }
        }
        return Proposal(
            title: title, whenPhrase: phrase, when: fields, projectName: projectName, labelNames: labelNames,
            priority: priority, extraNotes: notes)
    }

    /// The ISO variant: the model computed the dates itself (for comparison only).
    public static func fromISO(
        title: String, dueDate: String, dueTime: String, deadline: String, projectName: String,
        labelNames: [String], priority: Int
    ) -> Proposal {
        var notes: [String] = []
        let date = CivilDate(iso: dueDate.trimmingCharacters(in: .whitespaces))
        let time = ClockTime(hhmm: dueTime.trimmingCharacters(in: .whitespaces))
        let dl = CivilDate(iso: deadline.trimmingCharacters(in: .whitespaces))
        if !dueDate.isEmpty, date == nil { notes.append("unreadable dueDate \"\(dueDate)\"") }
        if !dueTime.isEmpty, time == nil { notes.append("unreadable dueTime \"\(dueTime)\"") }
        if !deadline.isEmpty, dl == nil { notes.append("unreadable deadline \"\(deadline)\"") }
        let fields = WhenFields(dueDate: date, dueTime: date == nil ? nil : time, deadline: dl)
        return Proposal(
            title: title, whenPhrase: [dueDate, dueTime, deadline].filter { !$0.isEmpty }.joined(separator: " "),
            when: fields, projectName: projectName, labelNames: labelNames, priority: priority,
            extraNotes: notes)
    }
}

/// How one utterance came out.
public struct UtteranceScore: Sendable {
    public var expected = 0
    public var proposed = 0
    public var matched = 0
    public var whenCorrect = 0
    public var projectCorrect = 0
    public var labelsCorrect = 0
    public var priorityCorrect = 0
    public var allCorrect = 0
    public var droppedNames = 0
    public var findings: [String] = []

    public init() {}
}

public enum Scorer {
    /// Pairs each expected task with the first unused proposal whose title holds all its
    /// keywords, then compares the fields of each pair. A `when` that differs in any field
    /// (date, time, deadline, evening, someday) counts as wrong.
    public static func score(_ u: Utterance, _ proposals: [Proposal]) -> UtteranceScore {
        var s = UtteranceScore()
        s.expected = u.expected.count
        s.proposed = proposals.count
        s.droppedNames = proposals.reduce(0) { $0 + $1.notes.filter { $0.hasPrefix("dropped") }.count }
        var used = Set<Int>()
        for (n, e) in u.expected.enumerated() {
            let hit = proposals.indices.first { k in
                !used.contains(k) && e.keywords.allSatisfy { fold(proposals[k].title).contains(fold($0)) }
            }
            guard let k = hit else {
                s.findings.append("missing task \(n + 1) (\(e.keywords.joined(separator: ", ")))")
                continue
            }
            used.insert(k)
            s.matched += 1
            let p = proposals[k]
            var ok = true
            if p.when == e.when {
                s.whenCorrect += 1
            } else {
                ok = false
                s.findings.append("task \(n + 1) when: got \(p.when) from \"\(p.whenPhrase)\", want \(e.when)")
            }
            if p.projectID == e.projectID {
                s.projectCorrect += 1
            } else {
                ok = false
                s.findings.append("task \(n + 1) project: got \(p.projectID ?? "-"), want \(e.projectID ?? "-")")
            }
            if p.labelIDs == e.labelIDs {
                s.labelsCorrect += 1
            } else {
                ok = false
                s.findings.append(
                    "task \(n + 1) labels: got \(p.labelIDs.sorted()), want \(e.labelIDs.sorted())")
            }
            if p.priority == e.priority {
                s.priorityCorrect += 1
            } else {
                ok = false
                s.findings.append("task \(n + 1) priority: got \(p.priority), want \(e.priority)")
            }
            if ok { s.allCorrect += 1 }
        }
        for k in proposals.indices where !used.contains(k) {
            s.findings.append("extra task \"\(proposals[k].title)\"")
        }
        return s
    }
}

/// Totals over a run, printed as one row of the results table.
public struct RunSummary: Sendable {
    public var utterances = 0
    public var errors = 0
    public var total = UtteranceScore()
    public var seconds: [Double] = []
    public var toolCalls = 0
    /// Requests retried once after a context-window error.
    public var retries = 0
    /// Responses cut off at `maximumResponseTokens`.
    public var capHits = 0
    /// Requests in which a tool answered "budget used up" at least once.
    public var budgetStops = 0
    /// Date or priority words the model wrote that the speaker did not say (dropped by the client).
    public var unspokenWords = 0
    /// Per request, when the OS reports them (macOS 27 or later).
    public var inputTokens: [Int] = []
    public var outputTokens: [Int] = []

    public init() {}

    public mutating func add(_ s: UtteranceScore, seconds t: Double, toolCalls c: Int) {
        utterances += 1
        total.expected += s.expected
        total.proposed += s.proposed
        total.matched += s.matched
        total.whenCorrect += s.whenCorrect
        total.projectCorrect += s.projectCorrect
        total.labelsCorrect += s.labelsCorrect
        total.priorityCorrect += s.priorityCorrect
        total.allCorrect += s.allCorrect
        total.droppedNames += s.droppedNames
        seconds.append(t)
        toolCalls += c
    }

    public mutating func addError(seconds t: Double) {
        utterances += 1
        errors += 1
        seconds.append(t)
    }

    static func pct(_ a: Int, _ b: Int) -> String {
        b == 0 ? "n/a" : String(format: "%d/%d (%.0f%%)", a, b, Double(a) * 100 / Double(b))
    }

    public static let tokenHeader = """
        | Variant | Retries | Cut off at max tokens | Tool budget used up | Words not in the note | Input tokens median / max | Output tokens median / max |
        |---|---|---|---|---|---|---|
        """

    public func tokenRow(_ variant: String) -> String {
        func mm(_ xs: [Int]) -> String {
            guard !xs.isEmpty else { return "n/a" }
            let s = xs.sorted()
            return "\(s[s.count / 2]) / \(s[s.count - 1])"
        }
        return "| \(variant) | \(retries) | \(capHits) | \(budgetStops) | \(unspokenWords) | \(mm(inputTokens)) | \(mm(outputTokens)) |"
    }

    static func quantile(_ xs: [Double], _ q: Double) -> String {
        guard !xs.isEmpty else { return "n/a" }
        let sorted = xs.sorted()
        let idx = min(sorted.count - 1, Int((Double(sorted.count - 1) * q).rounded()))
        return String(format: "%.1f s", sorted[idx])
    }

    public static let header = """
        | Variant | Utterances (errors) | Task precision | Task recall | When correct | Project correct \
        | Labels correct | Priority correct | All fields correct | Names dropped | Tool calls \
        | Latency median / p90 / max |
        |---|---|---|---|---|---|---|---|---|---|---|---|
        """

    public func row(_ variant: String) -> String {
        let t = total
        let cells = [
            variant, "\(utterances) (\(errors))", Self.pct(t.matched, t.proposed), Self.pct(t.matched, t.expected),
            Self.pct(t.whenCorrect, t.matched), Self.pct(t.projectCorrect, t.matched),
            Self.pct(t.labelsCorrect, t.matched), Self.pct(t.priorityCorrect, t.matched),
            Self.pct(t.allCorrect, t.expected), "\(t.droppedNames)", "\(toolCalls)",
            "\(Self.quantile(seconds, 0.5)) / \(Self.quantile(seconds, 0.9)) / \(Self.quantile(seconds, 1))",
        ]
        return "| " + cells.joined(separator: " | ") + " |"
    }
}
