import Foundation
import OpenTodoAPI
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoPersistence
import Testing
@testable import OpenTodoRepository

/// The undo log keeps a task's notes once per edit, not twice (audit R8): an edit's old
/// notes take the storage of the text the previous edit wrote when the bytes are the same,
/// and undo still writes back exactly the bytes each edit replaced.
@Suite("LiveRepository: notes kept for undo")
struct LoggedNotesTests {
    private struct WriteFailed: Error, Equatable {}

    /// Longer than a small string, so each text has storage of its own.
    private static func notes(_ name: String) -> String {
        String(repeating: "\(name) – a long line of notes. ", count: 40)
    }

    /// Edits the task's notes as the detail view does: the old notes are the stored ones.
    private func edit(_ id: TaskID, to notes: String?, in h: Harness, on repository: LiveRepository) async throws
        -> Command
    {
        let shown = try #require(try await h.task(id))
        var edited = shown
        edited.notes = notes
        let command = try #require(Command.update(shown, to: edited))
        try await repository.perform(command)
        return command
    }

    private func logged(_ id: CommandID, on repository: LiveRepository) async throws -> FieldChange<String?> {
        let entry = try #require(await repository.log[id])
        guard case let .update(_, _, changes) = entry.command else {
            Issue.record("Not an update: \(entry.command)")
            throw WriteFailed()
        }
        return try #require(changes.notes)
    }

    private func storedBytes(_ id: TaskID, in h: Harness) async throws -> [UInt8]? {
        try await h.task(id)?.notes.map { Array($0.utf8) }
    }

    @Test("Same bytes compare equal; canonically equal text in other bytes does not")
    func sameBytes() {
        let composed = "Crème brûlée for the café, made the evening before."
        let decomposed = composed.decomposedStringWithCanonicalMapping
        #expect(composed == decomposed)
        #expect(Array(composed.utf8) != Array(decomposed.utf8))

        #expect(LiveRepository.hasSameBytes(composed, String(decoding: Array(composed.utf8), as: UTF8.self)))
        #expect(!LiveRepository.hasSameBytes(composed, decomposed))
        #expect(!LiveRepository.hasSameBytes(composed, composed + " "))
        #expect(LiveRepository.hasSameBytes("", ""))
        // A bridged string may have no contiguous UTF-8 storage.
        let bridged = NSString(string: composed) as String
        #expect(LiveRepository.hasSameBytes(composed, bridged))
        #expect(!LiveRepository.hasSameBytes(decomposed, bridged))
    }

    @Test(
        "An edit's old notes share the text the previous edit wrote; undo and redo write the exact bytes",
        arguments: StoreKind.allCases)
    func sharedAcrossEdits(kind: StoreKind) async throws {
        let original = TaskItem(id: "task-1", title: "Plan", notes: Self.notes("A"), createdAt: Fixtures.referenceDate)
        let h = try await Harness(kind, tasks: [original])
        h.server.seed(original)

        let first = try await edit("task-1", to: Self.notes("B"), in: h, on: h.repository)
        let second = try await edit("task-1", to: Self.notes("C"), in: h, on: h.repository)
        let third = try await edit("task-1", to: nil, in: h, on: h.repository)

        let wroteB = try await logged(first.id, on: h.repository).new
        let replacedB = try await logged(second.id, on: h.repository).old
        let wroteC = try await logged(second.id, on: h.repository).new
        let replacedC = try await logged(third.id, on: h.repository).old
        #expect(replacedB == Self.notes("B"))
        #expect(Self.storage(of: replacedB) == Self.storage(of: wroteB), "One copy of B")
        #expect(Self.storage(of: replacedC) == Self.storage(of: wroteC), "One copy of C")
        #expect(await h.repository.loggedNotes["task-1"] == nil, "Cleared notes keep nothing")

        // Undo goes back through C, B and A; redo forward again, offline and after sync.
        let undoThird = try await h.repository.undo(third.id)
        #expect(try await storedBytes("task-1", in: h) == Array(Self.notes("C").utf8))
        let undoSecond = try await h.repository.undo(second.id)
        #expect(try await storedBytes("task-1", in: h) == Array(Self.notes("B").utf8))
        await h.repository.flush()
        #expect(h.server.task("task-1")?["description"] == .string(Self.notes("B")))
        try await h.repository.undo(first.id)
        #expect(try await storedBytes("task-1", in: h) == Array(Self.notes("A").utf8))
        try await h.repository.undo(undoSecond)
        // Redo of the second edit after undoing the first: it writes C as it did.
        #expect(try await storedBytes("task-1", in: h) == Array(Self.notes("C").utf8))
        try await h.repository.undo(undoThird)
        #expect(try await storedBytes("task-1", in: h)?.isEmpty != false)
        await h.repository.flush()
        // Cleared notes are sent as an empty description (EntityFields).
        #expect(h.server.task("task-1")?["description"] == .string(""))

        // Repeats after sync write nothing.
        let sent = h.server.syncCalls.count
        for command in [first, second, third] { try await h.repository.perform(command) }
        await h.repository.flush()
        #expect(h.server.syncCalls.count == sent)
        #expect(try await h.outbox().isEmpty)
    }

    @Test(
        "Notes that are only canonically equal to the text an edit wrote keep their own bytes for undo",
        arguments: StoreKind.allCases)
    func canonicallyEqualNotes(kind: StoreKind) async throws {
        let composed = String(repeating: "Crème brûlée for the café. ", count: 20)
        let decomposed = composed.decomposedStringWithCanonicalMapping
        let original = TaskItem(id: "task-1", title: "Plan", notes: Self.notes("A"), createdAt: Fixtures.referenceDate)
        let h = try await Harness(kind, tasks: [original])

        let first = try await edit("task-1", to: composed, in: h, on: h.repository)
        // Another window shows the notes as decomposed text, equal to the stored text.
        var shown = try #require(try await h.task("task-1"))
        shown.notes = decomposed
        var edited = shown
        edited.notes = Self.notes("B")
        let second = try #require(Command.update(shown, to: edited))
        try await h.repository.perform(second)

        let wrote = try await logged(first.id, on: h.repository).new
        let replaced = try await logged(second.id, on: h.repository).old
        #expect(replaced.map { Array($0.utf8) } == Array(decomposed.utf8))
        #expect(Self.storage(of: replaced) != Self.storage(of: wrote))

        try await h.repository.undo(second.id)
        #expect(try await storedBytes("task-1", in: h) == Array(decomposed.utf8))
    }

    @Test(
        "An undo whose write fails stays possible, and its retry writes the exact bytes", arguments: StoreKind.allCases)
    func failedUndo(kind: StoreKind) async throws {
        let original = TaskItem(id: "task-1", title: "Plan", notes: Self.notes("A"), createdAt: Fixtures.referenceDate)
        let h = try await Harness(kind, tasks: [original])
        h.server.seed(original)
        let store = HeldStore(h.store)
        let repository = h.repository(store: store)
        let first = try await edit("task-1", to: Self.notes("B"), in: h, on: repository)
        let second = try await edit("task-1", to: Self.notes("C"), in: h, on: repository)
        await repository.flush()

        await store.hold.arm()
        let failing = Task { try await repository.undo(second.id) }
        try await store.hold.reached()
        await store.hold.release(failing: WriteFailed())
        await #expect(throws: WriteFailed.self) { try await failing.value }
        #expect(try await storedBytes("task-1", in: h) == Array(Self.notes("C").utf8))
        #expect(await repository.loggedNotes["task-1"] == Self.notes("C"))

        let undone = try await repository.undo(second.id)
        #expect(try await storedBytes("task-1", in: h) == Array(Self.notes("B").utf8))
        try await repository.undo(first.id)
        #expect(try await storedBytes("task-1", in: h) == Array(Self.notes("A").utf8))
        try await repository.undo(undone)
        #expect(try await storedBytes("task-1", in: h) == Array(Self.notes("C").utf8))
        await repository.flush()
        #expect(h.server.task("task-1")?["description"] == .string(Self.notes("C")))
        await #expect(throws: CommandError.alreadyUndone(second.id)) { try await repository.undo(second.id) }
    }

    /// The address of the text's UTF-8 storage, to tell one copy from two.
    private static func storage(of text: String?) -> UInt? {
        text?.utf8.withContiguousStorageIfAvailable { UInt(bitPattern: $0.baseAddress) }
    }
}
