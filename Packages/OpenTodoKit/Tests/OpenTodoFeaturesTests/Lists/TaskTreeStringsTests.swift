import Foundation
import Testing
import OpenTodoFeatures

/// The task-tree strings (issue #148): the app's `TaskTrees` String Catalog
/// (App/Shared/TaskTrees/TaskTrees.xcstrings) holds English and German text for exactly
/// the keys of ``TaskTreeStrings/localizationKeys``, and the task detail's "Task not
/// available" description no longer says the task may have been completed (completed
/// tasks open since issue #136).
@Suite("Task tree strings")
struct TaskTreeStringsTests {
    /// `key → language → value` of the catalog at `path`, from the repository root.
    private static func catalog(_ path: String) -> [String: [String: String]]? {
        // Tests/OpenTodoFeaturesTests/Lists/ → the repository root, five levels up.
        var url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        for _ in 0..<5 { url.deleteLastPathComponent() }
        guard let data = try? Data(contentsOf: url.appendingPathComponent(path)),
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

    private static let taskTrees = catalog("App/Shared/TaskTrees/TaskTrees.xcstrings")

    @Test("Every string has English and German text, with the key's placeholders")
    func translated() throws {
        let catalog = try #require(Self.taskTrees, "App/Shared/TaskTrees/TaskTrees.xcstrings is readable")
        func placeholders(_ text: String) -> [String] { ["%@", "%lld"].filter { text.contains($0) } }
        for (key, values) in catalog {
            #expect(values["en"] == key, "\(key) has its English text")
            #expect(values["de"]?.isEmpty == false, "\(key) has German text")
            #expect(placeholders(values["de"] ?? "") == placeholders(key), "\(key) in German")
        }
    }

    @Test("The catalog holds exactly the keys the app uses")
    func sameKeys() throws {
        let catalog = try #require(Self.taskTrees)
        let keys = Set(TaskTreeStrings.localizationKeys)
        #expect(keys.count == TaskTreeStrings.localizationKeys.count, "No key is listed twice")
        #expect(Set(catalog.keys) == keys)
    }

    @Test("German names match the other menus")
    func german() throws {
        let catalog = try #require(Self.taskTrees)
        #expect(catalog["Delete"]?["de"] == "Löschen")
        #expect(catalog["Complete"]?["de"] == "Erledigen", "As the row actions' Complete")
    }

    @Test("\"Task not available\" says deleted, not completed, on iPhone and Mac")
    func taskNotAvailable() throws {
        let phone = try #require(Self.catalog("App/Shared/Localizable.xcstrings"))
        let mac = try #require(Self.catalog("App/macOS/Mac.xcstrings"))
        let phoneText = try #require(phone["It may have been deleted on another device."])
        let macText = try #require(mac["Task Deleted Elsewhere"])
        for text in [phoneText, macText] {
            #expect(text["en"] == "It may have been deleted on another device.")
            #expect(text["de"] == "Sie wurde vielleicht auf einem anderen Gerät gelöscht.")
        }
        for catalog in [phone, mac] {
            #expect(!catalog.keys.contains { $0.contains("completed or deleted") })
        }
    }
}
