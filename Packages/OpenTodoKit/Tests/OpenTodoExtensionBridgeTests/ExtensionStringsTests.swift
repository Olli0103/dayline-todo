import Foundation
import Testing

/// The String Catalogs of the Share extension (`Extensions/Share/Share.xcstrings`, table
/// `Share`), the Watch complication (`Extensions/WatchComplication/WatchComplication.xcstrings`,
/// table `WatchComplication`) and the New Task control (`Extensions/Shared/Extensions.xcstrings`,
/// table `Extensions`), read from the repository: every string has English and German text, and
/// every string the extension's code names is in its catalog (WP-51).
@Suite("Share extension and Watch complication strings")
struct ExtensionStringsTests {
    /// Tests/OpenTodoExtensionBridgeTests/ → the repository root, four levels up.
    private static let root: URL = {
        var url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        for _ in 0..<4 { url.deleteLastPathComponent() }
        return url
    }()

    /// `key → language → value`.
    private static func catalog(_ path: String) -> [String: [String: String]]? {
        guard let data = try? Data(contentsOf: root.appendingPathComponent(path)),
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

    /// The string literals the Swift files of `folder` pass with `tableName: "<table>"` or
    /// `table: "<table>"` after them.
    private static func keys(inFolder folder: String, table: String) -> Set<String> {
        let directory = root.appendingPathComponent(folder)
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        var result: Set<String> = []
        for file in files where file.pathExtension == "swift" {
            let source = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
            let pattern = #""((?:[^"\\]|\\.)*)",\s*(?:tableName|table): ""# + table + #"""#
            guard let regex = try? NSRegularExpression(pattern: pattern) else { continue }
            for match in regex.matches(in: source, range: NSRange(source.startIndex..., in: source)) {
                guard let literal = Range(match.range(at: 1), in: source) else { continue }
                result.insert(String(source[literal]))
            }
        }
        return result
    }

    @Test(
        "Every string is in English and German, and every string the code names is in its catalog",
        arguments: [
            ("Extensions/Share", "Share", "Save as Task"),
            ("Extensions/WatchComplication", "WatchComplication", "New Task"),
            // The New Task control's intent and its error (audit R4).
            ("Extensions/Shared", "Extensions", "Couldn't open a new task. Open Dayline and add it there."),
        ])
    func catalogs(folder: String, table: String, expected: String) throws {
        let catalog = try #require(Self.catalog("\(folder)/\(table).xcstrings"))
        for (key, values) in catalog {
            #expect(values["en"]?.isEmpty == false, "\(key) has English text")
            #expect(values["de"]?.isEmpty == false, "\(key) has German text")
        }
        let keys = Self.keys(inFolder: folder, table: table)
        #expect(keys.contains(expected))
        for key in keys {
            #expect(catalog[key] != nil, "\(key) is in \(table).xcstrings")
        }
        for key in catalog.keys {
            #expect(keys.contains(key), "\(key) is used by the code")
        }
    }
}
