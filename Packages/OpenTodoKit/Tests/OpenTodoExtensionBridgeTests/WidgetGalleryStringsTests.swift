import Foundation
import Testing

/// The widget gallery's sample tasks (`WidgetTodayContent.placeholder` in
/// Extensions/Widgets/TodayWidget.swift), read from the repository: each comes from the
/// "Widgets" String Catalog with English and German text, so German users see German
/// samples (December 2026 audit, G-4). Before, the titles were English literals.
@Suite("Today widget gallery strings")
struct WidgetGalleryStringsTests {
    /// Tests/OpenTodoExtensionBridgeTests/ → the repository root, four levels up.
    private static let root: URL = {
        var url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        for _ in 0..<4 { url.deleteLastPathComponent() }
        return url
    }()

    /// `key → language → value` of Extensions/Widgets/Widgets.xcstrings.
    private static func catalog() throws -> [String: [String: String]] {
        let data = try Data(contentsOf: root.appendingPathComponent("Extensions/Widgets/Widgets.xcstrings"))
        let json = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let strings = try #require(json["strings"] as? [String: [String: Any]])
        return strings.mapValues { entry in
            let localizations = entry["localizations"] as? [String: [String: Any]] ?? [:]
            return localizations.compactMapValues { localization in
                (localization["stringUnit"] as? [String: Any])?["value"] as? String
            }
        }
    }

    /// The source of the gallery's placeholder content.
    private static func placeholderSource() throws -> String {
        let source = try String(
            contentsOf: root.appendingPathComponent("Extensions/Widgets/TodayWidget.swift"), encoding: .utf8)
        let start = try #require(source.range(of: "static var placeholder: WidgetTodayContent"))
        let end = try #require(source.range(of: "\n    }\n", range: start.upperBound..<source.endIndex))
        return String(source[start.lowerBound..<end.upperBound])
    }

    /// The literals the placeholder resolves with `String(localized: "…", table: "Widgets"`.
    private static func sampleKeys(in source: String) throws -> [String] {
        let regex = try NSRegularExpression(pattern: #"String\(localized: "((?:[^"\\]|\\.)*)", table: "Widgets""#)
        return regex.matches(in: source, range: NSRange(source.startIndex..., in: source)).compactMap { match in
            Range(match.range(at: 1), in: source).map { String(source[$0]) }
        }
    }

    @Test("Every sample task is localized, in English and German")
    func samplesAreLocalized() throws {
        let source = try Self.placeholderSource()
        let keys = try Self.sampleKeys(in: source)
        #expect(keys.count == 4, "The gallery shows four sample tasks")
        let catalog = try Self.catalog()
        for key in keys {
            let values = try #require(catalog[key], "\(key) is in Widgets.xcstrings")
            #expect(values["en"] == key)
            let german = try #require(values["de"], "\(key) has German text")
            #expect(!german.isEmpty && german != key, "\(key) is translated")
        }
        // No title is left as a bare English literal.
        let bare = try NSRegularExpression(pattern: #"title: "[^"]*""#)
        #expect(bare.numberOfMatches(in: source, range: NSRange(source.startIndex..., in: source)) == 0)
    }
}
