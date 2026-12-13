import Foundation
import Testing
import OpenTodoFeatures

/// Managing projects, sections and labels (issue #320) and Add to Note (issue #321): the
/// app's `Structure` String Catalog (App/Shared/Structure/Structure.xcstrings) holds
/// English and German text for exactly the keys of ``StructureStrings/localizationKeys``.
@Suite("Structure strings")
struct StructureStringsTests {
    /// `key → language → value` of the catalog, from the repository root.
    private static let catalog: [String: [String: String]]? = {
        // Tests/OpenTodoFeaturesTests/Structure/ → the repository root, five levels up.
        var url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        for _ in 0..<5 { url.deleteLastPathComponent() }
        let file = url.appendingPathComponent("App/Shared/Structure/Structure.xcstrings")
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
        let catalog = try #require(Self.catalog, "App/Shared/Structure/Structure.xcstrings is readable")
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
        let keys = Set(StructureStrings.localizationKeys)
        #expect(keys.count == StructureStrings.localizationKeys.count, "No key is listed twice")
        #expect(Set(catalog.keys) == keys)
    }

    @Test("Undo's texts are in the same table")
    func undoTable() {
        #expect(UndoActionText.structureTable == StructureStrings.table)
    }
}
