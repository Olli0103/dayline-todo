import Foundation

/// Which text one item of a task row's metadata shows (docs/design.md "Task row"): the
/// full text or its short form (``DuePresentation/shortDisplayText``,
/// ``DeadlinePresentation/shortText``). Pure, so the choice is tested on Linux; the row
/// tries the forms in order and shows the first that fits (``MetadataText``).
///
/// 1. The full text on one line.
/// 2. The short form on one line.
/// 3. When neither fits on one line (accessibility text sizes), the item wraps, and it
///    wraps ``wrappingText``: the short form when there is one. Its words are shorter
///    ("1 day / overdue" rather than "Overdue since / yesterday", German "Gestern /
///    verpasst" rather than "Deadline gestern / verstrichen"), so no word ends up wider
///    than the text column and broken in two ("verstri-chen", issue #225).
///
/// VoiceOver always reads the full text; that is the presentations' job
/// (``DuePresentation/accessibilityLabel``, ``DeadlinePresentation/accessibilityLabel``).
public struct MetadataItemText: Hashable, Sendable {
    /// The full text, shown whenever it fits on one line.
    public var full: String
    /// A shorter form of ``full``, or `nil` when there is none (a project name, "Today").
    public var short: String?

    /// - Parameters:
    ///   - full: The full text.
    ///   - short: A shorter form; one that is empty or not shorter than `full` is ignored.
    public init(full: String, short: String?) {
        self.full = full
        self.short = short.flatMap { !$0.isEmpty && $0.count < full.count ? $0 : nil }
    }

    /// The forms to try on one line, in order: the full text, then the short form.
    public var oneLineTexts: [String] {
        [full] + (short.map { [$0] } ?? [])
    }

    /// The text that wraps when no form fits on one line: the short form when there is
    /// one, otherwise the full text.
    public var wrappingText: String {
        short ?? full
    }
}

extension DuePresentation {
    /// The due as a task row's metadata item: ``displayText``, or its short form
    /// ``shortDisplayText``.
    public var metadataText: MetadataItemText {
        MetadataItemText(full: displayText, short: shortDisplayText)
    }
}

extension DeadlinePresentation {
    /// The deadline as a task row's metadata item: ``text``, or its short form
    /// ``shortText``.
    public var metadataText: MetadataItemText {
        MetadataItemText(full: overdueGroupText ?? text, short: overdueGroupText == nil ? shortText : nil)
    }
}
