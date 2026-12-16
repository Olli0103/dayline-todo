import Foundation
import Testing

/// The String Catalog of the notifications bell (App/Shared/Notifications/NotificationBell.xcstrings):
/// English and German text for every string, and exactly the strings the view uses.
@Suite("Notification bell strings")
struct NotificationBellStringsTests {
    /// Tests/OpenTodoFeaturesTests/NotificationInbox/ → the repository root, five levels up.
    private static let folder: URL = {
        var url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        for _ in 0..<5 { url.deleteLastPathComponent() }
        return url.appendingPathComponent("App/Shared/Notifications")
    }()

    @Test("The catalog holds exactly the view's strings, in English and German with the same placeholders")
    func catalog() throws {
        let data = try Data(contentsOf: Self.folder.appendingPathComponent("NotificationBell.xcstrings"))
        let json = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let strings = try #require(json["strings"] as? [String: [String: Any]])
        for (key, entry) in strings {
            let localizations = entry["localizations"] as? [String: [String: Any]] ?? [:]
            for language in ["en", "de"] {
                let text = (localizations[language]?["stringUnit"] as? [String: Any])?["value"] as? String
                #expect(text?.isEmpty == false, "\(key) has \(language) text")
                #expect(text?.components(separatedBy: "%lld").count == key.components(separatedBy: "%lld").count)
            }
        }

        let source = try String(contentsOf: Self.folder.appendingPathComponent("NotificationBell.swift"), encoding: .utf8)
        let literal = try NSRegularExpression(
            pattern: #""((?:[^"\\]|\\.)*)",\s*(?:table|tableName): "NotificationBell""#)
        let keys = literal.matches(in: source, range: NSRange(source.startIndex..., in: source)).compactMap {
            Range($0.range(at: 1), in: source).map {
                source[$0].replacingOccurrences(of: #"\\\([^)]*\)"#, with: "%lld", options: .regularExpression)
            }
        }
        #expect(Set(keys) == Set(strings.keys))
    }
}
