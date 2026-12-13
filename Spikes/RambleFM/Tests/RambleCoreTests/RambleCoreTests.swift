import Testing

@testable import RambleCore

/// Friday 9 October 2026, the day upstream's quick-add guide uses in its examples.
private let friday = ResolveContext(today: CivilDate(2026, 10, 9), now: ClockTime(16, 5))

private func when(_ phrase: String, _ ctx: ResolveContext = Fixtures.context) -> WhenFields {
    WhenResolver.resolve(phrase, in: ctx).fields
}

@Suite("Fixtures")
struct FixtureTests {
    @Test("At least 20 utterances, in German and English")
    func coverage() {
        #expect(Fixtures.utterances.count >= 20)
        #expect(Fixtures.utterances.filter { $0.language == "de" }.count >= 10)
        #expect(Fixtures.utterances.filter { $0.language == "en" }.count >= 10)
        #expect(Set(Fixtures.utterances.map(\.id)).count == Fixtures.utterances.count)
    }

    @Test("Every gold phrase resolves to the expected fields, with no unread words")
    func goldPhrases() {
        for u in Fixtures.utterances {
            for e in u.expected {
                guard let gold = e.goldWhen else {
                    #expect(e.when == .none, "\(u.id): a task without a gold phrase has no date")
                    continue
                }
                let r = WhenResolver.resolve(gold, in: Fixtures.context)
                #expect(r.fields == e.when, "\(u.id) \"\(gold)\"")
                #expect(r.unread.isEmpty, "\(u.id) \"\(gold)\" left \(r.unread)")
            }
        }
    }

    @Test("Expected projects and labels exist in the fixtures")
    func idsExist() {
        let projects = Set(Fixtures.projects.map(\.id))
        let labels = Set(Fixtures.labels.map(\.id))
        for u in Fixtures.utterances {
            for e in u.expected {
                if let p = e.projectID { #expect(projects.contains(p), "\(u.id)") }
                #expect(e.labelIDs.isSubset(of: labels), "\(u.id)")
            }
        }
    }

    @Test("The long utterance is about five minutes of speech and holds every task")
    func longUtterance() {
        let text = Fixtures.longGermanRamble
        #expect(text.count >= 4_500)
        for k in ["Heizung", "Urlaubsantrag", "Book Club", "Katzenfutter", "Nebenkostenabrechnung", "Oma anrufen"] {
            #expect(text.contains(k))
        }
    }
}

@Suite("When resolver")
struct WhenResolverTests {
    @Test("Weekdays follow the documented examples (Friday 9 October)")
    func weekdays() {
        #expect(when("fri", friday).dueDate == CivilDate(2026, 10, 16))
        #expect(when("next Wed", friday).dueDate == CivilDate(2026, 10, 14))
        #expect(when("next Sat", friday).dueDate == CivilDate(2026, 10, 17))
        #expect(when("nächsten Samstag", friday).dueDate == CivilDate(2026, 10, 17))
    }

    @Test("A time without a date is today, or tomorrow once it has passed; today keeps today")
    func timeOnly() {
        #expect(when("at 4pm", friday) == WhenFields(dueDate: CivilDate(2026, 10, 10), dueTime: ClockTime(16)))
        #expect(when("at 5pm", friday) == WhenFields(dueDate: CivilDate(2026, 10, 9), dueTime: ClockTime(17)))
        #expect(when("today 4pm", friday) == WhenFields(dueDate: CivilDate(2026, 10, 9), dueTime: ClockTime(16)))
        #expect(when("um 15 Uhr", Fixtures.context).dueTime == ClockTime(15))
        // Upstream: "Without am/pm, hours are 24-hour (`at 3` is 03:00)".
        #expect(when("um 3", friday) == WhenFields(dueDate: CivilDate(2026, 10, 10), dueTime: ClockTime(3)))
        #expect(when("next Tuesday at 3pm").dueTime == ClockTime(15))
    }

    @Test("next/nächsten <weekday> skips a day still in the current week (upstream's rule)")
    func nextWeekday() {
        // Wednesday 9 December: Friday 11 December is still in this week, so 18 December.
        #expect(when("nächsten Freitag") == WhenFields(dueDate: CivilDate(2026, 12, 18)))
        #expect(when("Freitag") == WhenFields(dueDate: CivilDate(2026, 12, 11)))
        #expect(when("nächsten Montag") == WhenFields(dueDate: CivilDate(2026, 12, 14)))
    }

    @Test("A bare number is not a time")
    func bareNumber() {
        let r = WhenResolver.resolve("3", in: friday)
        #expect(r.fields == .none)
        #expect(r.unread == ["3"])
    }

    @Test("by/bis before a date is a deadline; with a time it stays a due time")
    func deadlines() {
        #expect(when("bis Freitag") == WhenFields(deadline: CivilDate(2026, 12, 11)))
        #expect(when("by Friday 5pm") == WhenFields(dueDate: CivilDate(2026, 12, 11), dueTime: ClockTime(17)))
        #expect(when("by 5pm") == WhenFields(dueDate: CivilDate(2026, 12, 9), dueTime: ClockTime(17)))
    }

    @Test("The first date wins; later date words stay unread")
    func firstDateWins() {
        let r = WhenResolver.resolve("tomorrow Friday", in: Fixtures.context)
        #expect(r.fields.dueDate == CivilDate(2026, 12, 10))
        #expect(r.unread == ["friday"])
    }

    @Test("someday parks only a task without a date")
    func someday() {
        #expect(when("irgendwann") == WhenFields(someday: true))
        #expect(when("someday friday").someday == false)
    }

    @Test("Dates without a year are the next occurrence, today included")
    func nextOccurrence() {
        #expect(when("9. Dezember").dueDate == CivilDate(2026, 12, 9))
        #expect(when("8. Dezember").dueDate == CivilDate(2027, 12, 8))
        #expect(when("Dec 24 2027").dueDate == CivilDate(2027, 12, 24))
        #expect(when("in a month").dueDate == CivilDate(2027, 1, 9))
    }

    @Test("Civil date arithmetic")
    func civilDates() {
        #expect(CivilDate(2026, 12, 9).weekday == 3)
        #expect(CivilDate(1970, 1, 1).dayNumber == 0)
        #expect(CivilDate(dayNumber: CivilDate(2028, 2, 29).dayNumber) == CivilDate(2028, 2, 29))
        #expect(CivilDate(2026, 1, 31).adding(months: 1) == CivilDate(2026, 2, 28))
        #expect(CivilDate(iso: "2026-02-30") == nil)
    }
}

@Suite("Catalog and scoring")
struct CatalogTests {
    @Test("Lookups find existing names and never invent one")
    func lookups() {
        #expect(Catalog.searchProjects("garten").map(\.id) == ["p-garten"])
        #expect(Catalog.searchProjects("website").map(\.id) == ["p-website"])
        #expect(Catalog.searchProjects("Lissabon Reise").map(\.id) == ["p-lissabon"])
        #expect(Catalog.searchProjects("Urlaub").isEmpty)
        #expect(Catalog.searchLabels("Errand").map(\.id) == ["l-errand"])
    }

    @Test("A proposal with an unknown project or label keeps the task and drops the name")
    func dropsUnknownNames() {
        let p = Proposal.fromPhrase(
            title: "Hecke schneiden", whenPhrase: "Donnerstag", projectName: "Gartenarbeit",
            labelNames: ["draußen", "errand"], priority: 4)
        #expect(p.projectID == nil)
        #expect(p.labelIDs == ["l-errand"])
        #expect(p.notes.count == 2)
        #expect(p.when.dueDate == CivilDate(2026, 12, 10))
    }

    @Test("notools: spoken project and label words resolve only to a single existing name")
    func spokenWords() {
        let p = Proposal.fromSpoken(
            title: "Mockups prüfen", whenPhrase: "", projectWords: "website relaunch", labelWords: ["Errand", "Büro"],
            priority: 4)
        #expect(p.projectID == "p-website")
        #expect(p.labelIDs == ["l-errand"])
        #expect(p.notes == ["unresolved label words \"Büro\" (0 matches)"])
        let none = Proposal.fromSpoken(
            title: "x", whenPhrase: "", projectWords: "Urlaub", labelWords: [], priority: 4)
        #expect(none.projectID == nil)
    }

    @Test("A placeholder instead of when-words means no date")
    func placeholderWhen() {
        let p = Proposal.fromPhrase(
            title: "Flüge buchen", whenPhrase: "nichts angegeben", projectName: "", labelNames: [], priority: 4)
        #expect(p.when == .none)
        #expect(p.notes == ["ignored when-words without a date: \"nichts angegeben\""])
        #expect(when("erst am Samstag um 11") == WhenFields(dueDate: CivilDate(2026, 12, 12), dueTime: ClockTime(11)))
    }

    @Test("Tool budget: repeats are answered from memory, and lookups stop after the limit")
    func toolBudget() {
        var b = ToolBudget(limit: 4)
        #expect(b.admit(kind: "label", name: "Milch") == .lookUp)
        #expect(b.admit(kind: "label", name: "milch") == .repeated)
        #expect(b.admit(kind: "project", name: "Milch") == .lookUp)
        #expect(b.admit(kind: "project", name: "Zahnarzt") == .lookUp)
        #expect(b.admit(kind: "label", name: "Zahnarzt") == .exhausted)
        #expect(b.admit(kind: "label", name: "errand") == .exhausted)
        #expect(b.calls == 6 && b.stops == 2)
        #expect(b.admit(kind: "label", name: "a") == .exhausted)
        #expect(b.admit(kind: "label", name: "b") == .exhausted)
        #expect(b.admit(kind: "label", name: "c") == .abort)
        #expect(ToolBudget.missText(kind: "project", name: "Milch").contains("do not look it up again"))
        #expect(!ToolBudget.hitText(kind: "label", names: ["errand"]).isEmpty)
    }

    @Test("inline: every existing name is listed while the lists are short")
    func inlineRules() throws {
        let rules = try #require(inlineCatalogRules())
        for name in Fixtures.projects.map(\.name) + Fixtures.labels.map(\.name) {
            #expect(rules.contains(name))
        }
        #expect(inlineCatalogRules(limit: 3) == nil)
    }

    @Test("Spoken words: dates and priorities only from words the speaker said")
    func copiedWords() {
        let note = "Next Tuesday at 3pm review the mockups for the Website Relaunch project, priority 2."
        #expect(SpokenWords.occur("next Tuesday at 3pm", in: note))
        #expect(!SpokenWords.occur("nächsten Dienstag um 3", in: note))
        #expect(SpokenWords.occur("am 12.1.", in: "und am 12.1. einen Termin"))
        #expect(SpokenWords.priority("priority 2", note: note) == (2, []))
        #expect(SpokenWords.priority("", note: note) == (4, []))
        #expect(SpokenWords.priority("hohe Priorität", note: note).priority == 4)
        #expect(SpokenWords.priority("hohe Priorität") == 1)
        #expect(SpokenWords.priority("Dringend") == 1)
        #expect(SpokenWords.priority("Priorität drei") == 3)
        #expect(SpokenWords.priority("p4") == 4)
        #expect(SpokenWords.priority("wichtig") == nil)
        var p = Proposal.fromPhrase(
            title: "Mockups prüfen", whenPhrase: "nächsten Dienstag um 3", projectName: "", labelNames: [],
            priority: 4)
        p.requireSpokenWhen(note: note)
        #expect(p.when == .none && p.unspokenWords == 1)
    }

    /// The source words a model should return for each expected task: a verbatim part of the note.
    static let spans: [(id: String, keyword: String, span: String)] = [
        ("de-01", "milch", "Morgen Milch kaufen"),
        ("de-01", "zahnarzt", "übermorgen den Zahnarzt anrufen"),
        ("de-02", "steuerberater", "Nächsten Freitag um 9 das Meeting mit dem Steuerberater vorbereiten, Projekt Steuern."),
        ("de-03", "hecke", "Ich muss am Dienstag, nein, Donnerstag die Hecke schneiden"),
        ("de-04", "rasenmaher", "Dringend den Rasenmäher zur Reparatur bringen."),
        ("de-04", "blumenzwiebeln", "nächste Woche Blumenzwiebeln für das Projekt Garten bestellen"),
        ("de-05", "steuererklarung", "Heute Abend die Steuererklärung abschicken, Priorität 1."),
        ("de-06", "backer", "Um 8 Uhr den Bäcker anrufen, mit dem Label anrufen."),
        ("de-07", "mietvertrag", "In 3 Tagen den alten Mietvertrag kündigen"),
        ("de-07", "kaution", "bis Freitag die Kaution zurückfordern"),
        ("de-08", "quartalsbericht", "Montag den Quartalsbericht fertig machen"),
        ("de-08", "prasentation", "Dienstag die Präsentation üben"),
        ("de-08", "teammeeting", "Mittwoch um 14:30 Uhr Teammeeting"),
        ("de-09", "fluge", "Fürs Projekt Lissabon-Reise: Flüge buchen"),
        ("de-10", "geschenk", "Am 15. Dezember ein Geschenk für Oma besorgen, Label einkaufen"),
        ("de-10", "weihnachtsbaum", "am 24. Dezember den Weihnachtsbaum schmücken"),
        ("de-11", "fahrrad", "Übermorgen das Fahrrad abholen, ach nein, erst am Samstag um 11."),
        ("de-12", "versicherung", "Am 3. Januar die Kfz-Versicherung vergleichen"),
        ("de-12", "tuv", "am 12.1. einen Termin beim TÜV machen, beides hohe Priorität."),
        ("en-01", "milk", "Buy milk tomorrow"),
        ("en-01", "dentist", "call the dentist the day after tomorrow."),
        ("en-02", "mockups", "Next Tuesday at 3pm review the mockups for the Website Relaunch project, priority 2."),
        ("en-03", "invoice", "send the invoice to the agency by Friday"),
        ("en-03", "meeting room", "book a meeting room for next Monday."),
        ("en-04", "plants", "Water the plants tonight"),
        ("en-04", "dry cleaning", "pick up the dry cleaning at 5pm with the label errand."),
        ("en-05", "passport", "Urgent: renew my passport."),
        ("en-05", "haircut", "Also in 2 weeks schedule a haircut."),
        ("en-06", "reading list", "On Thursday, no wait, Friday, I need to finish the reading list for the Book Club."),
        ("en-07", "tax return", "Next week start the tax return, put it in Steuern"),
        ("en-07", "garage", "on December 20th clean out the garage."),
        ("en-08", "mom", "Call mom at 9."),
        ("en-09", "spanish", "I should probably think about learning Spanish someday."),
        ("en-10", "tap", "fix the leaking tap"),
        ("en-12", "coffee", "Also buy coffee beans tomorrow."),
        ("mix-01", "plumber", "Morgen call the plumber"),
        ("mix-01", "rechnung", "am Freitag die Rechnung bezahlen."),
        ("de-long", "heizung", "Ach ja, morgen muss ich unbedingt die Heizung ablesen und den Zählerstand eintragen."),
        ("de-long", "urlaubsantrag", "nächsten Montag den Urlaubsantrag einreichen, das darf ich nicht vergessen."),
        ("de-long", "buch", "Und für den Book Club das Buch zu Ende lesen, am Freitag um 18 Uhr ist das Treffen."),
        ("de-long", "katzenfutter", "Katzenfutter kaufen, mit dem Label einkaufen, die letzte Dose ist fast leer."),
        ("de-long", "nebenkosten", "Bis nächsten Mittwoch die Nebenkostenabrechnung prüfen, da kam ein Brief von der Hausverwaltung."),
        ("de-long", "oma", "Übermorgen Oma anrufen, Label anrufen, sie hat nächste Woche Geburtstag."),
    ]

    @Test("phrase-span: dates and priorities read from verbatim source words match the gold")
    func sourceSpans() throws {
        for s in Self.spans {
            let u = try #require(Fixtures.utterances.first { $0.id == s.id })
            let e = try #require(u.expected.first { $0.keywords.contains(s.keyword) }, "\(s.id) \(s.keyword)")
            #expect(SpokenWords.occur(s.span, in: u.text), "\(s.id): span is not verbatim")
            let p = Proposal.fromSpan(
                title: s.keyword, source: s.span, note: u.text, project: "", labels: [], priorityWords: "",
                spokenNames: true)
            #expect(p.when == e.when, "\(s.id) \(s.keyword): got \(p.when), want \(e.when)")
            // "beides hohe Priorität" names both tasks of de-12; only the second span holds it.
            if s.id != "de-12" || s.keyword == "tuv" {
                #expect(p.priority == e.priority, "\(s.id) \(s.keyword): priority \(p.priority), want \(e.priority)")
            }
        }
        let dated = Fixtures.utterances.flatMap(\.expected).filter { $0.when != .none }.count
        #expect(Self.spans.filter { s in
            Fixtures.utterances.first { $0.id == s.id }?.expected.first { $0.keywords.contains(s.keyword) }?.when != WhenFields.none
        }.count == dated)
    }

    @Test("Spans: a weekday inside a sentence or after a comma is read")
    func weekdayInSentence() {
        let ctx = Fixtures.context
        #expect(
            WhenResolver.resolveSpan("Ich muss am Donnerstag die Hecke schneiden, das gehört ins Projekt Garten.", in: ctx)
                == WhenFields(dueDate: CivilDate(2026, 12, 10)))
        #expect(
            WhenResolver.resolveSpan("On Thursday, I need to finish the reading list for the Book Club.", in: ctx)
                == WhenFields(dueDate: CivilDate(2026, 12, 10)))
    }

    @Test("Spans: source words with the correction left out are read from the note's own words")
    func correctionLeftOut() throws {
        // Run 4: the model left the spoken correction out of the source, so the words were not
        // verbatim and gave no date. The note's stretch holds the correction, and its last date wins.
        let de03 = try #require(Fixtures.utterances.first { $0.id == "de-03" })
        let hecke = Proposal.fromSpan(
            title: "Hecke schneiden", source: "Ich muss am Donnerstag die Hecke schneiden, das gehört ins Projekt Garten.",
            note: de03.text, project: "Garten", labels: [], priorityWords: "", spokenNames: true)
        #expect(hecke.when == WhenFields(dueDate: CivilDate(2026, 12, 10)))
        let en06 = try #require(Fixtures.utterances.first { $0.id == "en-06" })
        let reading = Proposal.fromSpan(
            title: "finish the reading list", source: "On Thursday, I need to finish the reading list for the Book Club.",
            note: en06.text, project: "", labels: [], priorityWords: "", spokenNames: true)
        #expect(reading.when == WhenFields(dueDate: CivilDate(2026, 12, 11)))
        // Too many words left out, or a word added: no stretch.
        #expect(WhenResolver.noteStretch(for: "Ich muss am Mittwoch die Hecke schneiden", in: de03.text) == nil)
        #expect(WhenResolver.noteStretch(for: "Ich die Garten", in: de03.text, slack: 2) == nil)
    }

    @Test("Corrections the model made a task of are merged into the task before")
    func mergeCorrections() throws {
        let de11 = try #require(Fixtures.utterances.first { $0.id == "de-11" })
        let merged = Proposal.mergeCorrections([
            Proposal.fromSpan(
                title: "das Fahrrad abholen", source: "Übermorgen das Fahrrad abholen", note: de11.text, project: "",
                labels: [], priorityWords: "", spokenNames: true),
            Proposal.fromSpan(
                title: "erst am Samstag um 11", source: "erst am Samstag um 11", note: de11.text, project: "",
                labels: [], priorityWords: "", spokenNames: true),
        ])
        #expect(merged.count == 1)
        #expect(merged.first?.when == WhenFields(dueDate: CivilDate(2026, 12, 12), dueTime: ClockTime(11)))

        let en06 = try #require(Fixtures.utterances.first { $0.id == "en-06" })
        let reading = Proposal.mergeCorrections([
            Proposal.fromSpan(
                title: "finish the reading list", source: "On Thursday, I need to finish the reading list",
                note: en06.text, project: "", labels: [], priorityWords: "", spokenNames: true),
            Proposal.fromSpan(
                title: "finish the reading list for the Book Club",
                source: "On Friday, I need to finish the reading list for the Book Club", note: en06.text,
                project: "Book Club", labels: [], priorityWords: "", spokenNames: true),
        ])
        #expect(reading.count == 1)
        #expect(reading.first?.when == WhenFields(dueDate: CivilDate(2026, 12, 11)))
        #expect(reading.first?.projectID == "p-bookclub")

        // Tasks that share only their lead-in are not merged.
        let de09 = try #require(Fixtures.utterances.first { $0.id == "de-09" })
        let trip = Proposal.mergeCorrections([
            Proposal.fromSpan(
                title: "Flüge buchen", source: "Fürs Projekt Lissabon-Reise: Flüge buchen", note: de09.text,
                project: "", labels: [], priorityWords: "", spokenNames: true),
            Proposal.fromSpan(
                title: "ein Hotel reservieren", source: "Fürs Projekt Lissabon-Reise: ein Hotel reservieren",
                note: de09.text, project: "", labels: [], priorityWords: "", spokenNames: true),
        ])
        #expect(trip.count == 2)
    }

    @Test("phrase-span: a paraphrased or translated source gives no date")
    func paraphrasedSpan() {
        let note = "Next Tuesday at 3pm review the mockups for the Website Relaunch project, priority 2."
        let p = Proposal.fromSpan(
            title: "Mockups prüfen", source: "nächsten Dienstag um 3 die Mockups prüfen", note: note, project: "",
            labels: [], priorityWords: "", spokenNames: true)
        #expect(p.when == .none && p.unspokenWords == 1)
    }

    @Test("Scoring pairs tasks by keywords and checks every field")
    func scoring() throws {
        let u = try #require(Fixtures.utterances.first { $0.id == "de-07" })
        let good = [
            Proposal.fromPhrase(
                title: "Mietvertrag kündigen", whenPhrase: "in 3 Tagen", projectName: "", labelNames: [], priority: 4),
            Proposal.fromPhrase(
                title: "Kaution zurückfordern", whenPhrase: "bis Freitag", projectName: "", labelNames: [], priority: 4),
        ]
        let s = Scorer.score(u, good)
        #expect(s.matched == 2 && s.allCorrect == 2 && s.findings.isEmpty)
        let wrong = [
            Proposal.fromISO(
                title: "Kaution zurückfordern", dueDate: "2026-12-11", dueTime: "", deadline: "", projectName: "",
                labelNames: [], priority: 4)
        ]
        let w = Scorer.score(u, wrong)
        #expect(w.matched == 1 && w.whenCorrect == 0 && w.allCorrect == 0)
    }
}
