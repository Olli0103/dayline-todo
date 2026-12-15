import Foundation

/// A language Dayline Help is written in.
public enum HelpLanguage: String, CaseIterable, Sendable {
    case english = "en"
    case german = "de"

    /// The language for an interface in `locale`: German, else English.
    public init(locale: Locale) {
        self = locale.language.languageCode?.identifier == "de" ? .german : .english
    }
}

/// A device an article is about.
public enum HelpDevice: String, Codable, CaseIterable, Sendable {
    case iPhone = "iphone"
    case mac
    case watch
}

/// One block of an article. Texts keep their inline Markdown: bold, italics, code and links.
public enum HelpBlock: Hashable, Sendable {
    case heading(String)
    case paragraph(String)
    case bullets([String])
    /// A numbered list, in order.
    case steps([String])
    /// A two-column table: what happens, and the keys or the gesture for it.
    case shortcuts([Shortcut])
    case callout(Callout, String)

    public struct Shortcut: Hashable, Sendable {
        public var action: String
        public var keys: String

        public init(action: String, keys: String) {
            self.action = action
            self.keys = keys
        }
    }

    /// GitHub's alerts: `> [!TIP]` and so on.
    public enum Callout: String, CaseIterable, Sendable {
        case tip = "TIP"
        case note = "NOTE"
        case important = "IMPORTANT"
    }

    /// The block's texts with their inline Markdown, in reading order.
    public var texts: [String] {
        switch self {
        case let .heading(text), let .paragraph(text), let .callout(_, text): [text]
        case let .bullets(items), let .steps(items): items
        case let .shortcuts(rows): rows.flatMap { [$0.action, $0.keys] }
        }
    }
}

/// One help article in one language.
public struct HelpArticle: Identifiable, Hashable, Sendable {
    /// The file name without its extension, the same in every language.
    public let id: String
    public let symbol: String
    public let devices: [HelpDevice]
    public let title: String
    /// The first paragraph.
    public let summary: String
    /// Words people search for that the text itself may not use.
    public let keywords: [String]
    /// What follows the summary.
    public let blocks: [HelpBlock]
}

/// Articles that belong together, in reading order.
public struct HelpSection: Identifiable, Hashable, Sendable {
    public let id: String
    public let title: String
    public let articles: [HelpArticle]
}
