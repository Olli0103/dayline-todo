import Foundation
import Testing
import OpenTodoFeatures

/// The iPhone row actions' String Catalog (App/iOS/RowActions/RowActions.xcstrings),
/// read from the repository: every string has English and German text, and the
/// catalog holds exactly the keys the row actions use (``TaskRowAction/localizationKeys``).
@Suite("Task row action strings")
struct TaskRowActionsStringsTests {
    /// `key → language → value`.
    private static let catalog: [String: [String: String]]? = {
        // Tests/OpenTodoFeaturesTests/RowActions/ → the repository root, five levels up.
        var url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        for _ in 0..<5 { url.deleteLastPathComponent() }
        let file = url.appendingPathComponent("App/iOS/RowActions/RowActions.xcstrings")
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
    func translated() throws {
        let catalog = try #require(Self.catalog, "App/iOS/RowActions/RowActions.xcstrings is readable")
        for (key, values) in catalog {
            #expect(values["en"]?.isEmpty == false, "\(key) has English text")
            #expect(values["de"]?.isEmpty == false, "\(key) has German text")
        }
    }

    @Test("The catalog holds exactly the keys the row actions use")
    func sameKeys() throws {
        let catalog = try #require(Self.catalog)
        let keys = Set(TaskRowAction.localizationKeys)
        #expect(keys.count == TaskRowAction.localizationKeys.count, "No key is listed twice")
        #expect(Set(catalog.keys).subtracting(keys).isEmpty, "Unused: \(Set(catalog.keys).subtracting(keys))")
        #expect(keys.subtracting(catalog.keys).isEmpty, "Missing: \(keys.subtracting(catalog.keys))")
    }

    @Test("Placeholders match in both languages")
    func placeholders() throws {
        let catalog = try #require(Self.catalog)
        func placeholders(_ text: String) -> [String] {
            ["%@", "%lld"].filter { text.contains($0) }
        }
        for (key, values) in catalog {
            #expect(placeholders(values["en"] ?? "") == placeholders(key), "\(key) in English")
            #expect(placeholders(values["de"] ?? "") == placeholders(key), "\(key) in German")
        }
    }

    @Test("German names match the Mac's context menu")
    func german() throws {
        let catalog = try #require(Self.catalog)
        #expect(catalog["Schedule"]?["de"] == "Planen")
        #expect(catalog["Move to Project"]?["de"] == "In Projekt verschieben")
        #expect(catalog["Priority %lld"]?["de"] == "Priorität %lld")
        #expect(catalog["No Priority"]?["de"] == "Keine Priorität")
    }
}
