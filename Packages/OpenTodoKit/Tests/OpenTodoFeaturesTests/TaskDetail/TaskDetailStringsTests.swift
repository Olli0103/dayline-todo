import Foundation
import Testing
import OpenTodoFeatures

/// The iPhone task detail's String Catalog (App/iOS/TaskDetail/TaskDetail.xcstrings),
/// read from the repository: every string has English and German text, and the
/// catalog holds exactly the keys the detail uses (``TaskDetailRows/localizationKeys``).
@Suite("Task detail strings")
struct TaskDetailStringsTests {
    /// `key → language → value`.
    private static let catalog: [String: [String: String]]? = {
        // Tests/OpenTodoFeaturesTests/TaskDetail/ → the repository root, five levels up.
        var url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        for _ in 0..<5 { url.deleteLastPathComponent() }
        let file = url.appendingPathComponent("App/iOS/TaskDetail/TaskDetail.xcstrings")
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
        let catalog = try #require(Self.catalog, "App/iOS/TaskDetail/TaskDetail.xcstrings is readable")
        for (key, values) in catalog {
            #expect(values["en"]?.isEmpty == false, "\(key) has English text")
            #expect(values["de"]?.isEmpty == false, "\(key) has German text")
        }
    }

    @Test("The catalog holds exactly the keys the detail uses")
    func sameKeys() throws {
        let catalog = try #require(Self.catalog)
        let keys = Set(TaskDetailRows.localizationKeys)
        #expect(keys.count == TaskDetailRows.localizationKeys.count, "No key is listed twice")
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

    @Test("German names of the priority levels")
    func german() throws {
        let catalog = try #require(Self.catalog)
        #expect(catalog["Priority %lld"]?["de"] == "Priorität %lld")
        #expect(catalog["No Priority"]?["de"] == "Keine Priorität")
        #expect(catalog["When"]?["de"] == "Wann")
    }
}
