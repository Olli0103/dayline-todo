import Foundation
import Testing

/// The String Catalog of the team notifications and their settings (issue #159,
/// App/Shared/Notifications/TeamNotifications.xcstrings), read from the repository: every
/// string has English and German text with the same placeholders, every string the app
/// code puts in the `TeamNotifications` table is in the catalog, and the catalog holds no
/// other.
@Suite("Team notification strings")
struct TeamNotificationStringsTests {
    /// Tests/OpenTodoFeaturesTests/TeamNotifications/ → the repository root, five levels up.
    private static let root: URL = {
        var url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        for _ in 0..<5 { url.deleteLastPathComponent() }
        return url
    }()

    private static let catalogPath = "App/Shared/Notifications/TeamNotifications.xcstrings"
    private static let sources = [
        "App/Shared/Notifications/UserNotificationTeamPoster.swift",
        "App/Shared/Notifications/TeamNotificationSettingsSection.swift",
    ]

    /// `key → language → value`.
    private static func catalog() -> [String: [String: String]]? {
        guard let data = try? Data(contentsOf: root.appendingPathComponent(catalogPath)),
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

    /// The string literals passed with `table: "TeamNotifications"` or `tableName:` after
    /// them, interpolations written as `%@`.
    private static func keys() -> Set<String> {
        var result: Set<String> = []
        for path in sources {
            let source = (try? String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)) ?? ""
            let pattern = #""((?:[^"\\]|\\.)*)",\s*(?:table|tableName): "TeamNotifications""#
            guard !source.isEmpty, let regex = try? NSRegularExpression(pattern: pattern) else { continue }
            for match in regex.matches(in: source, range: NSRange(source.startIndex..., in: source)) {
                guard let literal = Range(match.range(at: 1), in: source) else { continue }
                result.insert(
                    String(source[literal]).replacingOccurrences(
                        of: #"\\\([^)]*\)"#, with: "%@", options: .regularExpression))
            }
        }
        return result
    }

    @Test("Every string has English and German text with the same placeholders")
    func translated() throws {
        let catalog = try #require(Self.catalog())
        #expect(!catalog.isEmpty)
        for (key, values) in catalog {
            #expect(values["en"]?.isEmpty == false, "\(key) has English text")
            #expect(values["de"]?.isEmpty == false, "\(key) has German text")
            #expect(
                values["de"]?.components(separatedBy: "%@").count == key.components(separatedBy: "%@").count,
                "\(key) keeps its placeholders in German")
        }
    }

    @Test("The catalog holds exactly the strings the app code uses")
    func keysMatch() throws {
        let catalog = try #require(Self.catalog())
        let keys = Self.keys()
        #expect(keys.contains("Assigned to you"))
        #expect(keys.contains("%@: %@"))
        #expect(keys.contains { $0.hasPrefix("When someone else assigns you a task") })
        #expect(keys == Set(catalog.keys))
    }
}
