import Foundation

/// Why a help file can't be read. Every file is checked by `HelpGuideTests`.
public enum HelpFormatError: Error, Equatable {
    case missingFile(String)
    case missingTitle
    case missingSummary
    case unsupported(String)
}

/// Reads the part of GitHub's Markdown that Dayline Help uses (docs/help/README.md). Anything
/// else is an error, so an article never looks right on GitHub and wrong in the app.
enum HelpMarkdown {
    struct Document: Equatable {
        var title: String
        var summary: String
        var keywords: [String]
        var blocks: [HelpBlock]
    }

    static func parse(_ source: String) throws -> Document {
        var keywords: [String] = []
        var title: String?
        var blocks: [HelpBlock] = []

        for chunk in chunks(of: source) {
            if let words = keywordList(chunk) {
                keywords = words
            } else if chunk[0].hasPrefix("# "), chunk.count == 1, title == nil {
                title = String(chunk[0].dropFirst(2))
            } else {
                blocks.append(try block(chunk))
            }
        }

        guard let title, !title.isEmpty else { throw HelpFormatError.missingTitle }
        guard case let .paragraph(summary)? = blocks.first else { throw HelpFormatError.missingSummary }
        return Document(title: title, summary: summary, keywords: keywords, blocks: Array(blocks.dropFirst()))
    }

    /// Runs of lines between blank lines.
    private static func chunks(of source: String) -> [[String]] {
        source.split(omittingEmptySubsequences: false) { $0.isNewline }
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .split(whereSeparator: \.isEmpty)
            .map(Array.init)
    }

    /// `<!-- keywords: token, login -->`, which GitHub doesn't show.
    private static func keywordList(_ chunk: [String]) -> [String]? {
        let (start, end) = ("<!-- keywords:", "-->")
        guard chunk.count == 1, chunk[0].hasPrefix(start), chunk[0].hasSuffix(end) else { return nil }
        return chunk[0].dropFirst(start.count).dropLast(end.count).split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespaces) }
    }

    private static func block(_ lines: [String]) throws -> HelpBlock {
        let first = lines[0]
        if first.hasPrefix("## "), lines.count == 1 { return .heading(String(first.dropFirst(3))) }
        if first.hasPrefix("- ") { return .bullets(try items(lines) { $0.hasPrefix("- ") ? 2 : nil }) }
        if numberWidth(first) != nil { return .steps(try items(lines, marker: numberWidth)) }
        if first.hasPrefix("|") { return try table(lines) }
        if first.hasPrefix(">") { return try callout(lines) }
        // Headings of other levels, HTML, images and code fences.
        if let start = ["#", "<", "!", "~", "```"].first(where: { first.hasPrefix($0) }) {
            throw HelpFormatError.unsupported(start)
        }
        return .paragraph(lines.joined(separator: " "))
    }

    /// The length of "1. " at the start of a line, else `nil`.
    private static func numberWidth(_ line: String) -> Int? {
        let digits = line.prefix { $0.isASCII && $0.isNumber }
        guard !digits.isEmpty, line.dropFirst(digits.count).hasPrefix(". ") else { return nil }
        return digits.count + 2
    }

    /// The items of a flat list. A line without a marker continues the item before it.
    private static func items(_ lines: [String], marker: (String) -> Int?) throws -> [String] {
        var items: [String] = []
        for line in lines {
            if let width = marker(line) {
                items.append(String(line.dropFirst(width)))
            } else if line.hasPrefix("- ") || numberWidth(line) != nil {
                throw HelpFormatError.unsupported(line)
            } else {
                items[items.count - 1] += " " + line
            }
        }
        return items
    }

    private static func table(_ lines: [String]) throws -> HelpBlock {
        let rows = lines.map { line in
            line.split(separator: "|", omittingEmptySubsequences: false).dropFirst().dropLast()
                .map { $0.trimmingCharacters(in: .whitespaces) }
        }
        if let index = rows.firstIndex(where: { $0.count != 2 || $0.contains("") }) {
            throw HelpFormatError.unsupported(lines[index])
        }
        guard rows.count > 2, rows[1].allSatisfy({ $0.allSatisfy { $0 == "-" } }) else {
            throw HelpFormatError.unsupported(lines[0])
        }
        return .shortcuts(rows.dropFirst(2).map { HelpBlock.Shortcut(action: $0[0], keys: $0[1]) })
    }

    private static func callout(_ lines: [String]) throws -> HelpBlock {
        guard lines.count > 1, lines.allSatisfy({ $0.hasPrefix(">") }),
            let kind = HelpBlock.Callout.allCases.first(where: { lines[0] == "> [!\($0.rawValue)]" })
        else { throw HelpFormatError.unsupported(lines[0]) }
        let text = lines.dropFirst().map { $0.dropFirst().trimmingCharacters(in: .whitespaces) }
        return .callout(kind, text.joined(separator: " "))
    }

    // MARK: - Inline Markdown

    /// `text` without its inline Markdown: what search reads.
    static func plain(_ text: String) -> String {
        text.replacingOccurrences(of: #"\[([^\]]*)\]\([^)]*\)"#, with: "$1", options: .regularExpression)
            .replacingOccurrences(of: "[*`]", with: "", options: .regularExpression)
    }
}
