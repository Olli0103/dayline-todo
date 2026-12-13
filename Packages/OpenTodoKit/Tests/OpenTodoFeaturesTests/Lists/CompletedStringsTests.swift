import Foundation
import Testing

/// The Completed list's String Catalog (App/Shared/Completed/Completed.xcstrings, issue
/// #89), read from the repository: every string has English and German text with the
/// same placeholders.
@Suite("Completed strings")
struct CompletedStringsTests {
    /// `key → language → value`.
    private static let catalog = catalog("App/Shared/Completed/Completed.xcstrings")

    /// The String Catalog at `path` from the repository root, as `key → language → value`.
    private static func catalog(_ path: String) -> [String: [String: String]]? {
        // Tests/OpenTodoFeaturesTests/Lists/ → the repository root, five levels up.
        var url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        for _ in 0..<5 { url.deleteLastPathComponent() }
        let file = url.appendingPathComponent(path)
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
    }

    @Test("Every string has English and German text")
    func translated() throws {
        let catalog = try #require(Self.catalog, "App/Shared/Completed/Completed.xcstrings is readable")
        #expect(!catalog.isEmpty)
        for (key, values) in catalog {
            #expect(values["en"]?.isEmpty == false, "\(key) has English text")
            #expect(values["de"]?.isEmpty == false, "\(key) has German text")
        }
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

    @Test("German names of the list, its days and the menu switch")
    func german() throws {
        let catalog = try #require(Self.catalog)
        #expect(catalog["Completed"]?["de"] == "Erledigt")
        #expect(catalog["Yesterday"]?["de"] == "Gestern")
        #expect(catalog["Show Completed"]?["de"] == "Erledigte anzeigen")
        #expect(catalog["Show More"]?["de"] == "Mehr anzeigen", "The next page of the list (issue #168)")
    }

    @Test("The Mac's View menu names Completed and Show Completed as the lists do (issue #168)")
    func macViewMenu() throws {
        let catalog = try #require(Self.catalog)
        let mac = try #require(Self.catalog("App/macOS/Mac.xcstrings"), "App/macOS/Mac.xcstrings is readable")
        for key in ["Completed", "Show Completed"] {
            let menu = try #require(mac[key], "\(key) is in the Mac string table")
            #expect(menu["en"] == key)
            #expect(menu["de"] == catalog[key]?["de"], "\(key) in German")
        }
    }
}
