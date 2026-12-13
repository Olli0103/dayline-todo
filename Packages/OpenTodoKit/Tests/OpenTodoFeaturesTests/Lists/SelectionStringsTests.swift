import Foundation
import Testing
import OpenTodoFeatures

/// The multi-selection's strings (issue #194): the app's `Selection` String Catalog
/// (App/Shared/Selection/Selection.xcstrings) holds English and German text for exactly
/// the keys of ``SelectionStrings/localizationKeys``.
@Suite("Selection strings")
struct SelectionStringsTests {
    /// `key → language → value` of the catalog, from the repository root.
    private static let catalog: [String: [String: String]]? = {
        // Tests/OpenTodoFeaturesTests/Lists/ → the repository root, five levels up.
        var url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        for _ in 0..<5 { url.deleteLastPathComponent() }
        let file = url.appendingPathComponent("App/Shared/Selection/Selection.xcstrings")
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
        let catalog = try #require(Self.catalog, "App/Shared/Selection/Selection.xcstrings is readable")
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
        let keys = Set(SelectionStrings.localizationKeys)
        #expect(keys.count == SelectionStrings.localizationKeys.count, "No key is listed twice")
        #expect(Set(catalog.keys) == keys)
    }

    @Test("German names the Task menu as the menu bar does")
    func taskMenu() throws {
        let catalog = try #require(Self.catalog)
        let key = "Choose an action in the Task menu or the context menu to apply it to all of them."
        let hint = try #require(catalog[key])
        #expect(hint["de"]?.contains("„Aufgabe“") == true)
    }
}
