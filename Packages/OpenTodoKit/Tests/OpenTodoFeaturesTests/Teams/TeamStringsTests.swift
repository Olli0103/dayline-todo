import Foundation
import OpenTodoFeatures
import Testing

/// The teams' strings (issue #159): the app's `Teams` String Catalog
/// (App/Shared/Teams/Teams.xcstrings) holds English and German text for exactly the keys of
/// ``TeamStrings/localizationKeys``.
@Suite("Team strings")
struct TeamStringsTests {
    /// `key → language → value` of the catalog, from the repository root.
    private static let catalog: [String: [String: String]]? = {
        // Tests/OpenTodoFeaturesTests/Teams/ → the repository root, five levels up.
        var url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        for _ in 0..<5 { url.deleteLastPathComponent() }
        let file = url.appendingPathComponent("App/Shared/Teams/Teams.xcstrings")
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

    @Test("Every string has English and German text, with the key's placeholders")
    func translated() throws {
        let catalog = try #require(Self.catalog, "App/Shared/Teams/Teams.xcstrings is readable")
        func placeholders(_ text: String) -> [String] { ["%@", "%lld"].filter { text.contains($0) } }
        for (key, values) in catalog {
            #expect(values["en"] == key, "\(key) has its English text")
            #expect(values["de"]?.isEmpty == false, "\(key) has German text")
            #expect(placeholders(values["de"] ?? "") == placeholders(key), "\(key) in German")
        }
    }

    @Test("The catalog holds exactly the keys the app uses")
    func sameKeys() throws {
        let catalog = try #require(Self.catalog)
        let keys = Set(TeamStrings.localizationKeys)
        #expect(keys.count == TeamStrings.localizationKeys.count, "No key is listed twice")
        #expect(Set(catalog.keys) == keys)
    }

    @Test("The owner's wording: the viewer note and the switch")
    func ownerWording() throws {
        let catalog = try #require(Self.catalog)
        #expect(catalog["You can view this project"]?["de"] == "Du kannst dieses Projekt ansehen")
        #expect(catalog["Show tasks assigned to others"]?["de"] == "Aufgaben anderer anzeigen")
    }
}
