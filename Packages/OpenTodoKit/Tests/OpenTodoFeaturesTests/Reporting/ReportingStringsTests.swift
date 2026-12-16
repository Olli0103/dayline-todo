import Foundation
import Testing

/// App/Shared/Reporting/Reporting.xcstrings, read from the repository.
@Suite("Reporting strings")
struct ReportingStringsTests {
    private static let folder: URL = {
        // Tests/OpenTodoFeaturesTests/Reporting/ → the repository root, five levels up.
        var url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        for _ in 0..<5 { url.deleteLastPathComponent() }
        return url.appendingPathComponent("App/Shared/Reporting")
    }()

    private static func strings() throws -> [String: [String: Any]] {
        let data = try Data(contentsOf: folder.appendingPathComponent("Reporting.xcstrings"))
        let json = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        return try #require(json?["strings"] as? [String: [String: Any]])
    }

    private static func values(_ entry: [String: Any], _ language: String) -> [String] {
        guard let localization = (entry["localizations"] as? [String: [String: Any]])?[language] else { return [] }
        let plural = (localization["variations"] as? [String: Any])?["plural"] as? [String: [String: Any]]
        let units = plural.map { Array($0.values) } ?? [localization]
        return units.compactMap { ($0["stringUnit"] as? [String: Any])?["value"] as? String }
    }

    @Test("Every string has English and German text with the same placeholders")
    func translated() throws {
        let strings = try Self.strings()
        #expect(strings.count > 50)
        for (key, entry) in strings {
            for language in ["en", "de"] {
                let values = Self.values(entry, language)
                #expect(!values.isEmpty && values.allSatisfy { !$0.isEmpty }, "\(key) in \(language)")
                for placeholder in ["%@", "%lld"] {
                    #expect(
                        values.allSatisfy { $0.contains(placeholder) == key.contains(placeholder) },
                        "\(placeholder) of \(key) in \(language)")
                }
            }
        }
    }

    @Test("Every text without a placeholder in the views is in the catalog")
    func used() throws {
        let strings = try Self.strings()
        let pattern = try NSRegularExpression(
            pattern: #"(?:Text\(\s*|localized: )"((?:[^"\\])+)",\s*(?:tableName|table): "Reporting""#)
        var found = 0
        for name in ["ReportingText.swift", "ReportingView.swift"] {
            let source = try String(contentsOf: Self.folder.appendingPathComponent(name), encoding: .utf8)
            for match in pattern.matches(in: source, range: NSRange(source.startIndex..., in: source)) {
                let key = String(source[try #require(Range(match.range(at: 1), in: source))])
                found += 1
                #expect(strings[key] != nil, "\(key)")
            }
        }
        #expect(found > 50)
    }
}
