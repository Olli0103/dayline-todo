import Foundation
import Testing
@testable import OpenTodoFeatures

/// The app's `CalendarEvents` String Catalog (App/Shared/CalendarEvents/CalendarEvents.xcstrings,
/// issue #322), read from the repository: every string has English and German text, and
/// every key the calendar events' views use is in it.
@Suite("Calendar event strings")
struct CalendarEventStringsTests {
    /// `key → language → value`.
    private static let catalog: [String: [String: String]]? = {
        // Tests/OpenTodoFeaturesTests/CalendarEvents/ → the repository root, five levels up.
        var url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        for _ in 0..<5 { url.deleteLastPathComponent() }
        let file = url.appendingPathComponent("App/Shared/CalendarEvents/CalendarEvents.xcstrings")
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

    @Test("Every key the views use has English and German text, and nothing else is in the catalog")
    func everyKeyIsTranslated() throws {
        let catalog = try #require(Self.catalog, "App/Shared/CalendarEvents/CalendarEvents.xcstrings is readable")
        for key in CalendarEventText.localizationKeys {
            #expect(catalog[key]?["en"]?.isEmpty == false, "\(key) has English text")
            #expect(catalog[key]?["de"]?.isEmpty == false, "\(key) has German text")
        }
        #expect(Set(catalog.keys) == Set(CalendarEventText.localizationKeys), "No stale strings")
    }

    @Test("Placeholders keep their count and kind in both languages")
    func placeholders() throws {
        let catalog = try #require(Self.catalog)
        for key in CalendarEventText.localizationKeys {
            let expected = Self.placeholders(in: key)
            for language in ["en", "de"] {
                let value = try #require(catalog[key]?[language])
                #expect(Self.placeholders(in: value) == expected, "\(key) in \(language): \(value)")
            }
        }
    }

    @Test("German wording")
    func german() throws {
        let catalog = try #require(Self.catalog)
        #expect(catalog["Show Calendar Events"]?["de"] == "Kalendertermine zeigen")
        #expect(catalog["All day"]?["de"] == "Ganztägig")
        #expect(catalog["All day · Day %lld of %lld"]?["de"] == "Ganztägig · Tag %1$lld von %2$lld")
        #expect(catalog["Open Settings"]?["de"] == "Einstellungen öffnen")
        #expect(catalog["Only on this device"]?["de"] == "Nur auf diesem Gerät")
    }

    /// The kinds of a string's placeholders in order (`%lld`, `%1$lld` → `lld`; `%@` → `@`).
    private static func placeholders(in string: String) -> [String] {
        let pattern = /%(?:\d+\$)?(lld|@)/
        return string.matches(of: pattern).map { String($0.output.1) }
    }
}
