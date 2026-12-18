import Foundation
import OpenTodoAPI
import OpenTodoFixtures
import OpenTodoModel
import Testing

@testable import OpenTodoPersistence
@testable import OpenTodoSync

/// A text that encodes to exactly `bytes` bytes as a JSON string.
private func encodedText(bytes: Int, of unit: String) -> String {
    let unitBytes = JSONCoding.encode(unit).count - 2
    let content = bytes - 2
    return String(repeating: unit, count: content / unitBytes) + String(repeating: "a", count: content % unitBytes)
}

/// Audit 7: what Share, the intake and every other writer check (``SyncValueSize``, in the
/// model) is what the outbox sends: the same encoder (`JSONCoding.encode`, slashes not
/// escaped) and the same limit as ``OutboxBatchPlanner/wireOp(_:deviceID:)``.
@Suite("The size check and the wire agree (audit 7)")
struct SyncValueSizeWireTests {
    private func op(_ field: String, _ text: String) -> PendingOp {
        PendingOp(
            id: OpID("op-1"), entity: .task(TaskID("t1")), field: field, value: JSONCoding.encode(text), ts: 1,
            device: "opentodo-apple:d", sequence: 1, createdAt: Fixtures.referenceDate)
    }

    @Test("One limit: the outbox's is the model's")
    func limits() {
        #expect(OutboxBatchPlanner.maximumValueBytes == SyncValueSize.maximumBytes)
        #expect(OutboxBatchPlanner.maximumDocumentValueBytes == SyncValueSize.maximumDocumentBytes)
    }

    @Test(
        "A title or notes fits exactly when the outbox sends it, on both sides of 65,536 bytes",
        arguments: ["\"", "\\", "\n", "\u{1}", "😀", "https://example.com/a/b\n", "Zeile \"zitiert\" \\ 😀\n"],
        [65_535, 65_536, 65_537])
    func wire(unit: String, bytes: Int) throws {
        let text = encodedText(bytes: bytes, of: unit)
        // The same bytes as an op value.
        #expect(SyncValueSize.encoded(text) == JSONCoding.encode(text))
        #expect(SyncValueSize.encodedBytes(of: text) == bytes)
        for field in [TaskField.title.rawValue, TaskField.description.rawValue] {
            let wire = OutboxBatchPlanner.wireOp(op(field, text), deviceID: "opentodo-apple:d")
            #expect((wire != nil) == SyncValueSize.fits(text), "\(field), \(bytes) bytes")
            // Sent, the value is the text, and the request body carries the same bytes.
            if let wire {
                #expect(wire.value == .string(text))
                #expect(JSONCoding.encode(wire.value) == SyncValueSize.encoded(text))
            }
        }
    }

    @Test("Slashes are sent unescaped and count once: a text of slashes fits up to 65,534 of them")
    func slashes() {
        let slashes = String(repeating: "/", count: 65_534)
        #expect(JSONCoding.encode(slashes).count == 65_536)
        #expect(SyncValueSize.fits(slashes))
        #expect(OutboxBatchPlanner.wireOp(op(TaskField.description.rawValue, slashes), deviceID: "d") != nil)
        #expect(!SyncValueSize.fits(slashes + "/"))
    }

    /// The finding: the share sheet queued such notes; the outbox left them out and only the
    /// title reached the server.
    @Test("40,000 quotes are refused by both")
    func quotes() {
        let quotes = String(repeating: "\"", count: 40_000)
        #expect(!SyncValueSize.fits(quotes))
        #expect(OutboxBatchPlanner.wireOp(op(TaskField.description.rawValue, quotes), deviceID: "d") == nil)
    }
}
