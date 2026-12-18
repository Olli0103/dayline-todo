import Foundation
import Testing
@testable import OpenTodoModel

/// A text that encodes to exactly `bytes` bytes as a JSON string: as many `unit`s as fit after
/// the two quotes, then `a`s for what is left.
private func encodedText(bytes: Int, of unit: String) -> String {
    let unitBytes = SyncValueSize.encodedBytes(of: unit) - 2
    let content = bytes - 2
    return String(repeating: unit, count: content / unitBytes) + String(repeating: "a", count: content % unitBytes)
}

/// Texts that grow differently when encoded: escapes, emoji, line breaks, web addresses.
private let encodingUnits: [String] = [
    "\"",  // a quote: two bytes
    "\\",  // a backslash: two bytes
    "\n",  // a line break: two bytes
    "\t",
    "\u{1}",  // another control character: six bytes
    "😀",  // four UTF-8 bytes, not escaped
    "👩‍👩‍👧",  // one character of 18 bytes
    "ä",
    "https://example.com/a/b?c=1&d=2#e\n",  // `/` is not escaped
    "Zeile \"zitiert\" \\ 😀 https://example.com/x\n",
]

@Suite("The size of a synced value (audit 7)")
struct SyncValueSizeTests {
    @Test(
        "Each character counts as encoded: quotes, escapes, line breaks, other control characters, UTF-8",
        arguments: [
            ("", 2), ("a", 3), ("\"", 4), ("\\", 4), ("/", 3), ("\n", 4), ("\r", 4), ("\t", 4), ("\u{1}", 8),
            ("\u{1F}", 8), ("ä", 4), ("€", 5), ("😀", 6), ("👩‍👩‍👧", 20), ("https://example.com/a", 23),
        ] as [(String, Int)])
    func encodedBytes(text: String, bytes: Int) {
        #expect(SyncValueSize.encodedBytes(of: text) == bytes)
    }

    @Test("The limit is the server's 64 KB per value, 256 KB for a document field")
    func limits() {
        #expect(SyncValueSize.maximumBytes == 65_536)
        #expect(SyncValueSize.maximumDocumentBytes == 262_144)
    }

    @Test(
        "65,535 and 65,536 encoded bytes fit, 65,537 do not, whatever the text is made of",
        arguments: encodingUnits, [65_535, 65_536, 65_537])
    func boundary(unit: String, bytes: Int) {
        let text = encodedText(bytes: bytes, of: unit)
        #expect(SyncValueSize.encodedBytes(of: text) == bytes)
        #expect(SyncValueSize.fits(text) == (bytes <= 65_536))
        #expect(TaskTextField.tooLongToSync(title: text, notes: nil) == (bytes <= 65_536 ? [] : [.title]))
        #expect(TaskTextField.tooLongToSync(title: "T", notes: text) == (bytes <= 65_536 ? [] : [.notes]))
    }

    /// Audit 7: the Share extension took up to 64,000 UTF-8 bytes of notes. 40,000 quotes are
    /// 40,000 bytes, but 80,002 as sent.
    @Test("40,000 quotes are 80,002 bytes as sent: too long, though only 40,000 UTF-8 bytes")
    func quotes() {
        let quotes = String(repeating: "\"", count: 40_000)
        #expect(quotes.utf8.count == 40_000)
        #expect(SyncValueSize.encodedBytes(of: quotes) == 80_002)
        #expect(!SyncValueSize.fits(quotes))
        #expect(TaskDraft(title: "Quotes", notes: quotes).fieldsTooLongToSync == [.notes])
    }

    /// `fits` decides most texts by their UTF-8 bytes alone (at most six bytes each as sent);
    /// only texts between the bounds are encoded.
    @Test("Without encoding, a text is decided as encoding decides it, on both sides of each bound")
    func shortcut() {
        let texts = [
            String(repeating: "\u{1}", count: 10_922),  // 65,534 bytes: decided without encoding
            String(repeating: "\u{1}", count: 10_923),  // 65,540: encoded
            String(repeating: "\u{1}", count: 10_922) + "a",
            String(repeating: "a", count: 65_534),  // 65,536: encoded
            String(repeating: "a", count: 65_535),  // decided without encoding
            String(repeating: "a", count: 10_922),
            String(repeating: "\"", count: 32_767), String(repeating: "\"", count: 32_768),
        ]
        for text in texts {
            #expect(SyncValueSize.fits(text) == (SyncValueSize.encodedBytes(of: text) <= SyncValueSize.maximumBytes))
        }
    }

    @Test("A text that fits is its own longest fitting beginning")
    func prefixOfFittingText() {
        let text = encodedText(bytes: 65_536, of: "😀")
        #expect(SyncValueSize.longestFittingPrefix(of: text) == text)
        #expect(SyncValueSize.longestFittingPrefix(of: "") == "")
    }

    @Test("The longest fitting beginning: as long as fits, of whole characters", arguments: encodingUnits)
    func longestFittingPrefix(unit: String) throws {
        let text = String(repeating: unit, count: 70_000 / unit.utf8.count + 1)
        let prefix = SyncValueSize.longestFittingPrefix(of: text)
        #expect(text.hasPrefix(prefix))
        #expect(SyncValueSize.fits(prefix))
        // Whole characters: the next one of the text no longer fits.
        let next = try #require(text.dropFirst(prefix.count).first)
        #expect(Array(text.prefix(prefix.count)) == Array(prefix))
        #expect(!SyncValueSize.fits(prefix + String(next)))
    }

    @Test("40,000 quotes: the longest fitting beginning is 32,767 quotes, 65,536 bytes")
    func prefixOfQuotes() {
        let prefix = SyncValueSize.longestFittingPrefix(of: String(repeating: "\"", count: 40_000))
        #expect(prefix == String(repeating: "\"", count: 32_767))
        #expect(SyncValueSize.encodedBytes(of: prefix) == 65_536)
    }

    /// Small limits, so every mix of characters and every cut is tried quickly.
    @Test("Measuring, fitting and cutting agree for any mix of characters and any limit")
    func properties() {
        let alphabet = ["a", "\"", "\\", "\n", "\u{1}", "😀", "/", "ä", "👩‍👩‍👧", " "]
        var seed: UInt64 = 0x5EED
        func next(_ bound: Int) -> Int {
            seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Int((seed >> 33) % UInt64(bound))
        }
        for _ in 0..<2_000 {
            let text = (0..<next(30)).map { _ in alphabet[next(alphabet.count)] }.joined()
            let limit = 2 + next(60)
            let bytes = SyncValueSize.encodedBytes(of: text)
            #expect(bytes == text.unicodeScalars.reduce(2) { $0 + SyncValueSize.encodedBytes(of: String($1)) - 2 })
            #expect(SyncValueSize.fits(text, maximumBytes: limit) == (bytes <= limit))
            let prefix = SyncValueSize.longestFittingPrefix(of: text, maximumBytes: limit)
            #expect(text.hasPrefix(prefix))
            #expect(SyncValueSize.encodedBytes(of: prefix) <= limit)
            if prefix.count < text.count {
                let longer = String(text.prefix(prefix.count + 1))
                #expect(SyncValueSize.encodedBytes(of: longer) > limit)
            }
        }
    }

    @Test("A draft is measured as the task is stored: the title trimmed, no notes as none")
    func draft() {
        let title = encodedText(bytes: 65_536, of: "\"")
        #expect(TaskDraft(title: "  " + title + " \n", notes: nil).fieldsTooLongToSync.isEmpty)
        #expect(TaskDraft(title: title + "a", notes: nil).fieldsTooLongToSync == [.title])
        let notes = encodedText(bytes: 65_537, of: "\\")
        #expect(TaskDraft(title: "T", notes: notes).fieldsTooLongToSync == [.notes])
        #expect(TaskDraft(title: title + "a", notes: notes).fieldsTooLongToSync == [.title, .notes])

        let task = TaskItem(id: "t1", title: "T", notes: notes, createdAt: Date(timeIntervalSince1970: 0))
        #expect(task.fieldsTooLongToSync == [.notes])
    }
}
