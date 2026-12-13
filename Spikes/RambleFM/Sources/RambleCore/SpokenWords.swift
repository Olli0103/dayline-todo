import Foundation

// Spike v3: the client trusts only words the speaker said. Run 2 (notools) showed the model
// translating English date words into German ("next Tuesday at 3pm" became "nächsten Dienstag
// um 3", which the server reads as 03:00) and picking a priority for almost every task. So the
// model now copies the priority words too, and the client keeps date and priority words only
// when they occur in the note.

/// Checks and reads words the model copied from the note.
public enum SpokenWords {
    /// Folded (case and accents ignored), with every character other than letters, digits and
    /// ":" read as a space, and spaces collapsed.
    public static func normalize(_ s: String) -> String {
        let mapped = fold(s).map { c -> Character in c.isLetter || c.isNumber || c == ":" ? c : " " }
        return String(mapped).split(separator: " ").joined(separator: " ")
    }

    /// Whether the words occur in the note as whole words, in this order.
    public static func occur(_ words: String, in note: String) -> Bool {
        let w = normalize(words)
        guard !w.isEmpty else { return true }
        return (" " + normalize(note) + " ").contains(" " + w + " ")
    }

    /// The priority that spoken words name: 1 (highest) to 4, or nil when they name none.
    /// "Priorität 2" and "priority two" follow upstream's spoken form ("priority" followed by one
    /// to four, upstream docs/quick-add.md › Voice); "dringend", "urgent" and "hohe Priorität" are this
    /// spike's own words for p1.
    public static func priority(_ words: String) -> Int? {
        let t = normalize(words).split(separator: " ").map { $0.trimmingCharacters(in: CharacterSet(charactersIn: ":")) }
        let numbers = ["1": 1, "2": 2, "3": 3, "4": 4, "eins": 1, "zwei": 2, "drei": 3, "vier": 4,
                       "one": 1, "two": 2, "three": 3, "four": 4]
        for (i, w) in t.enumerated() {
            if w.count == 2, w.hasPrefix("p"), let n = numbers[String(w.dropFirst())] { return n }
            if ["prioritat", "prioritaet", "priority"].contains(w), i + 1 < t.count, let n = numbers[t[i + 1]] {
                return n
            }
        }
        let set = Set(t)
        if !set.isDisjoint(with: ["dringend", "urgent", "asap", "eilig"]) { return 1 }
        let named = !set.isDisjoint(with: ["prioritat", "prioritaet", "priority"])
        if named, !set.isDisjoint(with: ["hohe", "hoher", "hoch", "high", "highest", "hochste", "top"]) { return 1 }
        if named, !set.isDisjoint(with: ["mittlere", "mittel", "medium"]) { return 2 }
        if named, !set.isDisjoint(with: ["niedrige", "niedrig", "low"]) { return 3 }
        return nil
    }

    /// Priority from the copied words: 4 (none) unless the words occur in the note and name one.
    public static func priority(_ words: String, note: String) -> (priority: Int, notes: [String]) {
        let w = words.trimmingCharacters(in: .whitespacesAndNewlines)
        if w.isEmpty { return (4, []) }
        if !occur(w, in: note) { return (4, ["priority words not in the note: \"\(w)\""]) }
        guard let p = priority(w) else { return (4, ["unrecognised priority words: \"\(w)\""]) }
        return (p, [])
    }
}

extension Proposal {
    /// Drops the date when its words are not in the note (translated or made up by the model).
    public mutating func requireSpokenWhen(note: String) {
        guard !whenPhrase.isEmpty, !SpokenWords.occur(whenPhrase, in: note) else { return }
        when = .none
        notes.append("when-words not in the note: \"\(whenPhrase)\"")
    }

    /// Notes that mean the model wrote words the speaker did not say.
    public var unspokenWords: Int {
        notes.filter {
            $0.hasPrefix("when-words not in the note") || $0.hasPrefix("priority words not in the note")
                || $0.hasPrefix("source words not in the note")
        }.count
    }

    /// Spike v4, variant `phrase-span`: the model copies the task's source words, the part of
    /// the note it came from, and the client reads the date (and, failing priority words, the
    /// priority) from them. Source words that are not in the note give no date.
    /// - Parameter spokenNames: true when the project and label are spoken words that the client
    ///   matches (no tools), false when they are names returned by the lookup tools.
    public static func fromSpan(
        title: String, source: String, note: String, project: String, labels: [String], priorityWords: String,
        spokenNames: Bool, context: ResolveContext = Fixtures.context
    ) -> Proposal {
        var p =
            spokenNames
            ? fromSpoken(
                title: title, whenPhrase: "", projectWords: project, labelWords: labels, priority: 4, context: context)
            : fromPhrase(title: title, whenPhrase: "", projectName: project, labelNames: labels, priority: 4, context: context)
        let src = source.trimmingCharacters(in: .whitespacesAndNewlines)
        p.whenPhrase = src
        let stretch = src.isEmpty ? nil : WhenResolver.noteStretch(for: src, in: note)
        if let stretch {
            p.when = WhenResolver.resolveSpan(tokens: stretch.tokens, in: context)
            if stretch.leftOut > 0 {
                p.notes.append("read the note's words, \(stretch.leftOut) more than the source: \"\(stretch.tokens.joined(separator: " "))\"")
            }
        } else if !src.isEmpty {
            p.notes.append("source words not in the note: \"\(src)\"")
        }
        let (fromWords, wordNotes) = SpokenWords.priority(priorityWords, note: note)
        p.notes.append(contentsOf: wordNotes)
        if fromWords != 4 {
            p.priority = fromWords
        } else if let stretch, let fromSource = SpokenWords.priority(stretch.tokens.joined(separator: " ")) {
            p.priority = fromSource
        }
        return p
    }

    /// Spike v5: run 4 showed the model making a spoken correction its own task ("erst am Samstag
    /// um 11" after "Übermorgen das Fahrrad abholen"). A span task is merged into the task before
    /// it, as that task's corrected date, when its source words
    /// - start with a correction cue ("nein", "ach nein", "erst", "no wait", "I mean", ...), or
    /// - are only date words, or
    /// - it has the same title as the task before it (one contains the other, at least 3 words).
    /// The later date wins; the earlier task keeps its title, project and labels.
    public static func mergeCorrections(_ proposals: [Proposal], context: ResolveContext = Fixtures.context)
        -> [Proposal]
    {
        var out: [Proposal] = []
        for p in proposals {
            guard var previous = out.last, isCorrection(p, of: previous, context: context) else {
                out.append(p)
                continue
            }
            if p.when != .none { previous.when = p.when }
            if previous.priority == 4 { previous.priority = p.priority }
            previous.labelIDs.formUnion(p.labelIDs)
            if previous.projectID == nil { previous.projectID = p.projectID }
            previous.notes.append("merged the correction \"\(p.whenPhrase)\" into this task")
            out[out.count - 1] = previous
        }
        return out
    }

    static func isCorrection(_ p: Proposal, of previous: Proposal, context: ResolveContext) -> Bool {
        let tokens = WhenResolver.tokenize(p.whenPhrase)
        let cues: [[String]] = [
            ["nein"], ["ach", "nein"], ["erst"], ["doch"], ["korrektur"], ["no", "wait"], ["no", "sorry"],
            ["i", "mean"], ["ich", "meine"], ["sorry"], ["actually"],
        ]
        if cues.contains(where: { tokens.starts(with: $0) }) { return true }
        let r = WhenResolver.resolve(p.whenPhrase, in: context)
        if r.fields != .none, r.unread.isEmpty { return true }
        let a = SpokenWords.normalize(p.title)
        let b = SpokenWords.normalize(previous.title)
        if a.isEmpty || b.isEmpty { return false }
        if a == b { return true }
        let (short, long) = a.count < b.count ? (a, b) : (b, a)
        return short.split(separator: " ").count >= 3 && (" " + long + " ").contains(" " + short + " ")
    }
}
