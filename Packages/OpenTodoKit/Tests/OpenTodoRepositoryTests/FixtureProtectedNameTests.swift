import Foundation
import OpenTodoFixtures
import OpenTodoModel
import Testing

@testable import OpenTodoRepository

/// Issue #32 on ``FixtureRepository``, as on the live one: a project, section or label name
/// stored end-to-end encrypted is never replaced, by a change or by an undo or redo after
/// another device's encrypted name arrived. Nothing changes when it is refused.
@Suite("FixtureRepository: protected names")
struct FixtureProtectedNameTests {
    static let sealed = "enc:v1:c2VhbGVk"
    static let resealed = "enc:v2:bmV3ZXI"

    private func make(sealed: Bool) -> FixtureRepository {
        let name: (String) -> String = { sealed ? Self.sealed : $0 }
        return FixtureRepository(
            projects: [Project(id: "work", name: name("Work"), position: 1_000, color: "#3b82f6")],
            sections: [ProjectSection(id: "doing", name: name("Doing"), projectID: "work", position: 1_000)],
            labels: [TaskLabel(id: "red", name: name("urgent"), color: "#ef4444", position: 1)],
            calendar: Fixtures.referenceCalendar, now: { Fixtures.referenceDate })
    }

    private static let renames: [(StructureEntity, StructureIntent)] = [
        (.project, .editProject("work", name: "Renamed", color: "#ef4444")),
        (.section, .renameSection("doing", name: "Renamed")),
        (.label, .editLabel("red", name: "Renamed", color: nil)),
    ]

    private func names(_ repository: FixtureRepository) async -> [String] {
        let project = await repository.projectsSnapshot().map(\.name)
        let section = await repository.sectionsSnapshot("work").map(\.name)
        let label = await repository.labelsSnapshot().map(\.name)
        return project + section + label
    }

    @Test("A new name over an encrypted one is refused; the unchanged name and the colour pass")
    func refusesRename() async throws {
        let repository = make(sealed: true)
        for (_, intent) in Self.renames {
            await #expect(throws: StructureError.protectedName) { try await repository.perform(StructureCommand(intent)) }
        }
        #expect(await names(repository) == Array(repeating: Self.sealed, count: 3))
        #expect(await repository.projectsSnapshot().first?.color == "#3b82f6")

        try await repository.perform(StructureCommand(.editProject("work", name: Self.sealed, color: "#22c55e")))
        #expect(await repository.projectsSnapshot().first?.color == "#22c55e")
        #expect(await names(repository) == Array(repeating: Self.sealed, count: 3))
    }

    @Test("Undo and redo after another device's encrypted name are refused; nothing changes")
    func undoAndRedo() async throws {
        let repository = make(sealed: false)
        for (entity, intent) in Self.renames {
            let id = try await repository.perform(StructureCommand(intent))
            let subject = intent.subject.id
            await repository.receiveName(Self.sealed, of: entity, subject)
            await #expect(throws: StructureError.protectedName) { try await repository.undo(id) }

            // Back to plaintext elsewhere: undo works, and redo is refused once it is encrypted again.
            await repository.receiveName("Elsewhere", of: entity, subject)
            let undo = try await repository.undo(id)
            await repository.receiveName(Self.resealed, of: entity, subject)
            await #expect(throws: StructureError.protectedName) { try await repository.undo(undo) }
        }
        #expect(await names(repository) == Array(repeating: Self.resealed, count: 3))
        #expect(await repository.projectsSnapshot().first?.color == "#3b82f6", "The undo restored the colour")
    }

    @Test("Ordinary names are renamed, undone and redone as before")
    func ordinary() async throws {
        let repository = make(sealed: false)
        for (_, intent) in Self.renames {
            let id = try await repository.perform(StructureCommand(intent))
            let undo = try await repository.undo(id)
            _ = try await repository.undo(undo)
        }
        #expect(await names(repository) == Array(repeating: "Renamed", count: 3))
    }
}
