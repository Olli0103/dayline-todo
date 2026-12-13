import Foundation
import Testing
import OpenTodoFeatures
import OpenTodoModel

/// The app's `When` String Catalog (App/Shared/When/When.xcstrings), read from the
/// repository: every choice has an English and a German name, and VoiceOver's German
/// label is built from it (WP-37b: "Morgen, Dienstag, 8. Dezember").
@Suite("When strings")
struct WhenStringsTests {
    /// `key → language → value`.
    private static let catalog: [String: [String: String]]? = {
        // Tests/OpenTodoFeaturesTests/When/ → the repository root, five levels up.
        var url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        for _ in 0..<5 { url.deleteLastPathComponent() }
        let file = url.appendingPathComponent("App/Shared/When/When.xcstrings")
        guard let data = try? Data(contentsOf: file),
            let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let strings = json["strings"] as? [String: [String: Any]]
        else { return nil }
        return strings.mapValues { entry in
            let localizations = entry["localizations"] as? [String: [String: Any]] ?? [:]
            return localizations.compactMapValues { localization in
                (localization["stringUnit"] as? [String: Any])?["value"] as? String
            }
        }
    }()

    @Test("Every string has English and German text")
    func everyStringIsTranslated() throws {
        let catalog = try #require(Self.catalog, "App/Shared/When/When.xcstrings is readable")
        #expect(!catalog.isEmpty)
        for (key, values) in catalog {
            #expect(values["en"]?.isEmpty == false, "\(key) has English text")
            #expect(values["de"]?.isEmpty == false, "\(key) has German text")
        }
    }

    @Test("Every choice's name is in the catalog")
    func choiceNamesExist() throws {
        let catalog = try #require(Self.catalog)
        let choices = WhenChoice.taskQuickChoices + [.noDate]
        for choice in choices {
            let key = try #require(choice.titleKey)
            #expect(catalog[key]?["de"] != nil, "\(key)")
        }
        #expect(WhenChoice.date(CalendarDay(year: 2026, month: 12, day: 8)).titleKey == nil)
    }

    @Test("Every choice has an undo text and a Mac undo action name, in English and German")
    func undoTexts() throws {
        let catalog = try #require(Self.catalog)
        let choices = WhenChoice.taskQuickChoices + [.noDate, .date(CalendarDay(year: 2026, month: 12, day: 8))]
        for choice in choices {
            #expect(catalog[choice.undoTextKey]?["en"]?.isEmpty == false, "\(choice.undoTextKey)")
            #expect(catalog[choice.undoTextKey]?["de"]?.isEmpty == false, "\(choice.undoTextKey)")
            #expect(catalog[choice.undoActionNameKey]?["en"]?.isEmpty == false, "\(choice.undoActionNameKey)")
            #expect(catalog[choice.undoActionNameKey]?["de"]?.isEmpty == false, "\(choice.undoActionNameKey)")
        }
        // Each choice says what it did, instead of "Due date changed" for all of them.
        #expect(Set(choices.map(\.undoTextKey)).count == choices.count)
        #expect(Set(choices.map(\.undoActionNameKey)).count == choices.count)
        #expect(catalog["Moved to Tomorrow"]?["de"] == "Auf morgen verschoben")
        #expect(catalog["Moved to Someday"]?["de"] == "Nach Irgendwann verschoben")
        #expect(catalog["Move to Tomorrow"]?["de"] == "Auf morgen verschieben")
    }

    @Test("A calendar date's undo text takes the date, in German")
    func undoTextForDate() throws {
        let catalog = try #require(Self.catalog)
        let format = try #require(catalog["Moved to %@"]?["de"])
        let planner = planner(on: 7, locale: "de_DE")
        let date = planner.shortDate(CalendarDay(year: 2026, month: 12, day: 8), locale: Locale(identifier: "de_DE"))
        #expect(String(format: format, date) == "Auf Di. 8. Dez. verschoben")
        #expect(UndoAction.scheduled(.tomorrow) != UndoAction.dueChanged)
    }

    @Test("VoiceOver names each choice with its date, in German")
    func germanLabels() throws {
        let catalog = try #require(Self.catalog)
        let planner = planner(on: 7, locale: "de_DE")
        let german = Locale(identifier: "de_DE")
        func label(_ choice: WhenChoice) throws -> String {
            let option = try #require(planner.options().first { $0.choice == choice })
            let key = try #require(choice.titleKey)
            let title = try #require(catalog[key]?["de"])
            return planner.accessibilityLabel(for: option, title: title, locale: german)
        }
        #expect(try label(.tomorrow) == "Morgen, Dienstag, 8. Dezember")
        #expect(try label(.today) == "Heute, Montag, 7. Dezember")
        #expect(try label(.thisEvening) == "Heute Abend, Montag, 7. Dezember")
        #expect(try label(.weekend) == "Wochenende, Samstag, 12. Dezember")
        #expect(try label(.nextWeek) == "Nächste Woche, Montag, 14. Dezember")
        #expect(try label(.someday) == "Irgendwann")
    }

    @Test("VoiceOver names each choice with its date, in English from the catalog")
    func englishLabelsFromCatalog() throws {
        let catalog = try #require(Self.catalog)
        let planner = planner(on: 7, locale: "en_GB")
        let option = try #require(planner.options().first { $0.choice == .tomorrow })
        let title = try #require(catalog["Tomorrow"]?["en"])
        #expect(
            planner.accessibilityLabel(for: option, title: title, locale: Locale(identifier: "en_GB"))
                == "Tomorrow, Tuesday 8 December")
    }

    private func planner(on date: Int, locale: String) -> WhenPlanner {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = Locale(identifier: locale)
        calendar.timeZone = TimeZone(identifier: "Europe/Berlin")!
        let now = calendar.date(from: DateComponents(year: 2026, month: 12, day: date, hour: 10))!
        return WhenPlanner(now: now, calendar: calendar)
    }
}
