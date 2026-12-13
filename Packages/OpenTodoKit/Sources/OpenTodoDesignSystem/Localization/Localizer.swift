import Foundation

/// Resolves ``DesignString`` keys from the module's String Catalog for a locale.
///
/// Why not `String(localized:bundle:)`: that API does not exist in Foundation on
/// Linux, and the text logic of this module is tested there too. This type does what
/// `String(localized:bundle: .module)` does, with the same catalog:
///
/// 1. When Xcode (or SwiftPM on macOS) has compiled the catalog, the bundle contains
///    `en.lproj` and `de.lproj`. The `.lproj` of the locale's language is used, so a
///    SwiftUI `\.locale` override (previews, snapshots) also switches the language.
/// 2. When the catalog was copied uncompiled (SwiftPM on Linux), the JSON is read
///    directly, with the same keys and values.
/// 3. Otherwise the bundle's own language choice applies (the app's language), and
///    a missing key falls back to the English text (``DesignString/defaultValue``).
///
/// Arguments are formatted with `locale`, so numbers follow the user's region.
struct Localizer: Sendable {
    var locale: Locale

    func callAsFunction(_ key: DesignString, _ arguments: any CVarArg...) -> String {
        let format = Self.format(for: key, language: locale.language.languageCode?.identifier)
        guard !arguments.isEmpty else { return format }
        return String(format: format, locale: locale, arguments: arguments)
    }

    /// The unformatted text of `key` in `language` (a language code such as `de`).
    static func format(for key: DesignString, language: String?) -> String {
        let bundle = Bundle.module
        if let language {
            if let path = bundle.path(forResource: language, ofType: "lproj"),
               let localized = Bundle(path: path)
            {
                let value = localized.localizedString(forKey: key.rawValue, value: missing, table: nil)
                if value != missing { return value }
            }
            if let value = SourceCatalog.shared?.value(for: key.rawValue, language: language) {
                return value
            }
        }
        return bundle.localizedString(forKey: key.rawValue, value: key.defaultValue, table: nil)
    }

    private static let missing = "\u{1}missing\u{1}"
}

/// The String Catalog as JSON, for platforms where SwiftPM copies it uncompiled.
struct SourceCatalog: Sendable {
    /// `key → language → value`.
    let values: [String: [String: String]]

    static let shared: SourceCatalog? = {
        guard let url = Bundle.module.url(forResource: "Localizable", withExtension: "xcstrings"),
              let data = try? Data(contentsOf: url)
        else { return nil }
        return try? SourceCatalog(json: data)
    }()

    init(json data: Data) throws {
        let file = try JSONDecoder().decode(File.self, from: data)
        values = file.strings.mapValues { entry in
            (entry.localizations ?? [:]).compactMapValues { $0.stringUnit?.value }
        }
    }

    func value(for key: String, language: String) -> String? {
        values[key]?[language]
    }

    struct File: Decodable {
        var sourceLanguage: String
        var strings: [String: Entry]
    }

    struct Entry: Decodable {
        var localizations: [String: Localization]?
    }

    struct Localization: Decodable {
        var stringUnit: StringUnit?
    }

    struct StringUnit: Decodable {
        var state: String
        var value: String
    }
}
