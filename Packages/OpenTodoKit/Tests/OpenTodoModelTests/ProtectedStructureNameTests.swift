import Foundation
import OpenTodoModel
import Testing

/// Project, section and label names stored end-to-end encrypted (issue #32): this client can
/// neither read nor encrypt them, so it keeps them as they came. A new name over one is
/// refused before anything is planned; the name passed back unchanged, and every change
/// that writes no name, stay possible. Ordinary names are planned as before.
@Suite("Protected structure names")
struct ProtectedStructureNameTests {
    /// The current envelope and a later format version (``EncryptedValue``).
    static let envelopes = ["enc:v1:c2VhbGVk", "enc:v2:bmV3ZXI"]
    private static let now = Date(timeIntervalSince1970: 1_773_223_200)

    /// "sealed" items with an encrypted name, "plain" ones with an ordinary name.
    private static func snapshot(_ sealed: String) -> StructureSnapshot {
        StructureSnapshot(
            projects: [
                Project(id: "sealed", name: sealed, position: 1_000, color: "#3b82f6"),
                Project(id: "plain", name: "Home", position: 2_000, color: "#22c55e"),
            ],
            sections: [
                ProjectSection(id: "sealed", name: sealed, projectID: "plain", position: 1_000),
                ProjectSection(id: "plain", name: "Doing", projectID: "plain", position: 2_000),
            ],
            labels: [
                TaskLabel(id: "sealed", name: sealed, color: "#ef4444", position: 1),
                TaskLabel(id: "plain", name: "urgent", color: "#f97316", position: 2),
            ])
    }

    private func plan(_ intent: StructureIntent, _ snapshot: StructureSnapshot) throws(StructureError) -> [FieldWrite] {
        try StructurePlanner.plan(intent, in: snapshot, now: Self.now)
    }

    @Test("A new name over an encrypted project, section or label name is refused, with or without a colour",
          arguments: envelopes)
    func refusesNewName(sealed: String) {
        let snapshot = Self.snapshot(sealed)
        let intents: [StructureIntent] = [
            .editProject("sealed", name: "Work", color: nil),
            .editProject("sealed", name: "Work", color: "#ef4444"),
            .renameSection("sealed", name: "Done"),
            .editLabel("sealed", name: "calls", color: nil),
            .editLabel("sealed", name: "calls", color: "#22c55e"),
            // A stale screen's plaintext that another label already has: still the protection.
            .editLabel("sealed", name: "urgent", color: nil),
            // Another encrypted value is no way around it either.
            .editProject("sealed", name: "enc:v1:b3RoZXI", color: nil),
        ]
        for intent in intents {
            #expect(throws: StructureError.protectedName, "\(intent)") { try plan(intent, snapshot) }
        }
    }

    @Test("The encrypted name passed back unchanged, or no name, writes the colour alone", arguments: envelopes)
    func keepsUnchangedName(sealed: String) throws {
        let snapshot = Self.snapshot(sealed)
        let projectColor = FieldWrite(.project, "sealed", "color", .string("#ef4444"), previous: .string("#3b82f6"))
        #expect(try plan(.editProject("sealed", name: sealed, color: "#ef4444"), snapshot) == [projectColor])
        #expect(try plan(.editProject("sealed", name: nil, color: "#ef4444"), snapshot) == [projectColor])
        #expect(try plan(.renameSection("sealed", name: " \(sealed)\n"), snapshot).isEmpty)
        let labelColor = FieldWrite(.label, "sealed", "color", .string("#22c55e"), previous: .string("#ef4444"))
        #expect(try plan(.editLabel("sealed", name: sealed, color: "#22c55e"), snapshot) == [labelColor])
        #expect(try plan(.editLabel("sealed", name: nil, color: nil), snapshot).isEmpty)
    }

    @Test("Changes that write no name work on encrypted items", arguments: envelopes)
    func otherChanges(sealed: String) throws {
        let snapshot = Self.snapshot(sealed)
        let intents: [StructureIntent] = [
            .moveProject("sealed", .down), .archiveProject("sealed"), .deleteProject("sealed"),
            .moveSection("sealed", .down), .deleteSection("sealed"), .moveLabel("sealed", .down), .deleteLabel("sealed"),
            .createSection("new", projectID: "sealed", name: "Next"),
            .createProject("child", name: "Child", color: "#22c55e", parentID: "sealed", workspaceID: nil),
        ]
        for intent in intents {
            let writes = try plan(intent, snapshot)
            #expect(!writes.isEmpty, "\(intent)")
            #expect(!writes.contains { $0.field == "name" && $0.id == "sealed" }, "\(intent)")
        }
    }

    @Test("Ordinary names are created and renamed as before, also ones that only start like the envelope")
    func ordinaryNames() throws {
        let snapshot = Self.snapshot(Self.envelopes[0])
        #expect(try plan(.editProject("plain", name: " House ", color: nil), snapshot) == [
            FieldWrite(.project, "plain", "name", .string("House"), previous: .string("Home"))
        ])
        #expect(try plan(.renameSection("plain", name: "enc: notes"), snapshot) == [
            FieldWrite(.section, "plain", "name", .string("enc: notes"), previous: .string("Doing"))
        ])
        #expect(try plan(.editLabel("plain", name: "enc:vault", color: nil), snapshot) == [
            FieldWrite(.label, "plain", "name", .string("enc:vault"), previous: .string("urgent"))
        ])
        let created = try plan(.createLabel("new", name: "enc:v:1", color: nil, workspaceID: nil), snapshot)
        #expect(created.first == FieldWrite(.label, "new", "name", .string("enc:v:1"), previous: nil))
    }

    @Test("A write changes a protected name when it differs from the stored name and either is encrypted",
          arguments: envelopes)
    func writeCheck(sealed: String) {
        let back = FieldWrite(.project, "p", "name", .string("Work"), previous: .string("Home"))
        #expect(back.changesProtectedName(from: sealed), "Undo or redo over a name that arrived encrypted")
        #expect(!back.changesProtectedName(from: "Elsewhere"), "Plaintext over plaintext, as before")
        #expect(!back.changesProtectedName(from: nil))
        let sealedBack = FieldWrite(.section, "s", "name", .string(sealed), previous: .string("Done"))
        #expect(sealedBack.changesProtectedName(from: "Done"), "A ciphertext is never written back")
        #expect(sealedBack.changesProtectedName(from: nil))
        #expect(!sealedBack.changesProtectedName(from: sealed), "The stored value again changes nothing")
        let json = FieldWrite(.label, "l", "name", .json(Data("\"\(sealed)\"".utf8)), previous: nil)
        #expect(!json.changesProtectedName(from: sealed))
        #expect(json.changesProtectedName(from: "urgent"))
        #expect(FieldWrite(.label, "l", "name", .null, previous: nil).changesProtectedName(from: sealed))
        #expect(!FieldWrite(.label, "l", "name", .null, previous: nil).changesProtectedName(from: "urgent"))
        // Not a name of the structure: a colour, a task's title.
        #expect(!FieldWrite(.project, "p", "color", .string(sealed), previous: nil).changesProtectedName(from: sealed))
        #expect(!FieldWrite(.task, "t", "name", .string("x"), previous: nil).changesProtectedName(from: sealed))
        #expect(FieldWrite(.section, "s", "name", .string("x"), previous: nil).isStructureName)
        #expect(!FieldWrite(.note, "n", "name", .string("x"), previous: nil).isStructureName)
    }

    @Test("A name typed in the encrypted envelope is refused: it would read as ciphertext everywhere",
          arguments: envelopes)
    func refusesEnvelopeName(typed: String) {
        let snapshot = Self.snapshot(Self.envelopes[0])
        let intents: [StructureIntent] = [
            .createProject("new", name: typed, color: "#22c55e", parentID: nil, workspaceID: nil),
            .createSection("new", projectID: "plain", name: typed),
            .createLabel("new", name: " \(typed) ", color: nil, workspaceID: nil),
            .editProject("plain", name: typed, color: nil),
            .renameSection("plain", name: typed),
            .editLabel("plain", name: typed, color: "#22c55e"),
        ]
        for intent in intents {
            #expect(throws: StructureError.reservedName, "\(intent)") { try plan(intent, snapshot) }
        }
    }
}
