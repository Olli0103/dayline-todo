import Foundation
import OpenTodoFixtures
import OpenTodoModel
import Testing
@testable import OpenTodoFeatures

/// Search, accessibility identifiers and the string catalog of Filters & Labels.
@Suite("Filters & Labels: search, identifiers and strings")
struct FiltersContractTests {
    @Test("Search needs every word, in any order, ignoring case and diacritics")
    func search() {
        let created = Fixtures.referenceDate
        let tasks = [
            TaskItem(id: "a", title: "Buy milk at the Café", createdAt: created),
            TaskItem(id: "b", title: "Buy bread", createdAt: created),
            TaskItem(id: "c", title: "enc:v1:milk", createdAt: created),
        ]
        #expect(FiltersSearch.tasks(tasks, matching: "CAFE buy").map(\.id) == ["a"])
        #expect(FiltersSearch.tasks(tasks, matching: "milk").map(\.id) == ["a"], "Never an encrypted title")
        #expect(FiltersSearch.tasks(tasks, matching: " \n ").map(\.id) == ["a", "b", "c"])
        #expect(FiltersSearch.tasks(tasks, matching: "milk bread").isEmpty)
        let labels = [TaskLabel(id: "l1", name: "Über"), TaskLabel(id: "l2", name: "Phone")]
        #expect(FiltersSearch.labels(labels, matching: "uber").map(\.id) == ["l1"])
        #expect(FiltersSearch.labels(labels, matching: "").count == 2)
    }

    @Test("The accessibility identifiers UI tests use are stable and distinct")
    func identifiers() {
        #expect(
            TaskFilter.allCases.map(FiltersIdentifiers.filter) == [
                "filters-filter-overdue", "filters-filter-due-today", "filters-filter-high-priority",
                "filters-filter-unassigned",
            ])
        #expect(FiltersIdentifiers.label("x") == "filters-label-x")
        #expect(FiltersIdentifiers.labelActions("x") == "filters-label-actions-x")
        #expect(Set(FiltersIdentifiers.all).count == FiltersIdentifiers.all.count)
        #expect(FiltersIdentifiers.all.allSatisfy { $0.hasPrefix("filters-") })
    }

    @Test("The catalog has English and German text, with the same placeholders, for exactly the keys")
    func strings() throws {
        // Tests/OpenTodoFeaturesTests/Filters/ → the repository root, five levels up.
        var root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        for _ in 0..<5 { root.deleteLastPathComponent() }
        let file = root.appendingPathComponent("App/Shared/Filters/\(FiltersStrings.table).xcstrings")
        let json = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        let catalog = try #require(json["strings"] as? [String: [String: Any]])
        #expect(Set(catalog.keys) == Set(FiltersStrings.localizationKeys))
        #expect(Set(FiltersStrings.localizationKeys).count == FiltersStrings.localizationKeys.count)
        // CountStringsTests checks the plural forms of the one string with a number.
        for (key, entry) in catalog where !key.contains("%lld") {
            let languages = entry["localizations"] as? [String: [String: Any]] ?? [:]
            let text = { (language: String) in
                (languages[language]?["stringUnit"] as? [String: Any])?["value"] as? String ?? ""
            }
            #expect(text("en") == key)
            #expect(!text("de").isEmpty, "\(key) in German")
            #expect(text("de").contains("%@") == key.contains("%@"), "\(key) in German")
        }
    }
}
