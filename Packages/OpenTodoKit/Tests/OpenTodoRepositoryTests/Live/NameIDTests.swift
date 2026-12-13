import Foundation
import OpenTodoModel
import Testing
@testable import OpenTodoRepository

/// Issue #223: occurrence records are recognised by their derived ID, as upstream does.
@Suite("Name-based IDs")
struct NameIDTests {
    @Test("SHA-256 matches the FIPS 180-4 examples")
    func sha256() {
        func hex(_ bytes: [UInt8]) -> String { bytes.map { String(format: "%02x", $0) }.joined() }
        #expect(hex(SHA256.hash([])) == "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
        #expect(hex(SHA256.hash(Array("abc".utf8))) == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        // More than one block.
        #expect(
            hex(SHA256.hash(Array(repeating: UInt8(ascii: "a"), count: 1000)))
                == "41edece42d63e8d9bf515a9ba6932e1c20cbc9f5a5d134645adb5db1b9737ea3")
    }

    /// Upstream web/src/lib/ids.test.ts v1.15.0 (`#L22-L29`).
    @Test("NameID matches upstream's vectors")
    func upstreamVectors() {
        #expect(NameID.make("occurrence", "series-1:2026-10-12") == "7106e6f1-b1b0-89c3-a9dc-81493398a2bd")
        #expect(NameID.make("occurrence", "series-1:detach:2026-10-12") == "8f193c71-c00d-879f-a1fa-51a7b4ff2974")
        #expect(NameID.make("occurrence", "ünïcödé ✓:2026-10-12") == "17d11a8d-aec2-8ffd-b6fd-9c4027f03e68")
        #expect(NameID.make("", "") == "e7ac0786-668e-8ff0-b02b-62bd04f45ff6")
        let day = CalendarDay(year: 2026, month: 10, day: 12)
        #expect(TaskID.occurrenceRecord(of: "series-1", on: day) == "7106e6f1-b1b0-89c3-a9dc-81493398a2bd")
        #expect(TaskID.occurrenceRecord(of: "series-1", on: day.adding(days: 1)) != "7106e6f1-b1b0-89c3-a9dc-81493398a2bd")
    }
}
