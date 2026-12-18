import Foundation
import OpenTodoModel
import OpenTodoRepository
import Testing
@testable import OpenTodoFeatures

private let now = Date(timeIntervalSince1970: 1_800_000_000)

/// End-to-end encrypted names of projects, sections and labels (issue #32): this client
/// can't read them, so the editor model never writes a name over one, while everything else
/// (a colour, moving, deleting, a readable name) works as before. The fixture repository is
/// this device's store only, so every write here is one made offline.
@Suite("Encrypted names: editing")
@MainActor
struct EncryptedNameEditingTests {
    /// Encrypted values of this format version and of later ones, which this client can't
    /// read either.
    nonisolated static let secrets = ["enc:v1:bm9uY2U:Y2lwaGVydGV4dA", "enc:v2:abc", "enc:v12:x:y"]

    private func makeLists(_ repository: FixtureRepository) -> TaskLists {
        TaskLists(repository: repository, toastDuration: .seconds(60), now: { now })
    }

    /// Runs the window's projects and labels until the returned task is cancelled.
    private func run(_ lists: TaskLists) -> Task<Void, Never> {
        Task { @MainActor in
            await withTaskGroup(of: Void.self) { group in
                group.addTask { await lists.projects.run() }
                group.addTask { await lists.labels.run() }
            }
        }
    }

    @Test("An encrypted project name is never renamed; its colour still changes", arguments: secrets)
    func project(secret: String) async {
        let project = Project(id: "p", name: secret, color: "#ef4444")
        let repository = FixtureRepository(projects: [project], now: { now })
        let lists = makeLists(repository)
        #expect(!lists.structure.canRename(project))

        #expect(await lists.structure.editProject(project, name: "Garden", color: nil) == .encrypted)
        #expect(await lists.structure.editProject(project, name: "Encrypted project", color: "#22c55e") == .encrypted)
        #expect(lists.undo.toast == nil)
        #expect(await repository.projectsSnapshot() == [project], "Nothing was written")

        // The editor passes the name as stored: only the colour changes.
        #expect(await lists.structure.editProject(project, name: secret, color: "#22c55e") == nil)
        let stored = await repository.projectsSnapshot().first
        #expect(stored?.name == secret)
        #expect(stored?.color == "#22c55e")
    }

    @Test("An encrypted section name is never renamed; the section still moves", arguments: secrets)
    func section(secret: String) async {
        let project = Project(id: "p", name: "Home")
        let sealed = ProjectSection(id: "s1", name: secret, projectID: "p", position: 1)
        let plain = ProjectSection(id: "s2", name: "Kitchen", projectID: "p", position: 2)
        let repository = FixtureRepository(projects: [project], sections: [sealed, plain], now: { now })
        let lists = makeLists(repository)
        #expect(!lists.structure.canRename(sealed))
        #expect(lists.structure.canRename(plain))

        #expect(await lists.structure.renameSection(sealed, to: "Garage") == .encrypted)
        #expect(await repository.sectionsSnapshot("p").first { $0.id == "s1" }?.name == secret)
        #expect(lists.undo.toast == nil)

        #expect(await lists.structure.moveSection(sealed, .down) == nil)
        #expect(await repository.sectionsSnapshot("p").first { $0.id == "s1" }?.name == secret)
    }

    @Test("A section whose stored name became encrypted after the window read it is not renamed")
    func staleSection() async {
        let project = Project(id: "p", name: "Home")
        let stored = ProjectSection(id: "s1", name: "enc:v1:abc", projectID: "p")
        let repository = FixtureRepository(projects: [project], sections: [stored], now: { now })
        let lists = makeLists(repository)
        var shown = stored
        shown.name = "Kitchen"
        #expect(lists.structure.canRename(shown), "This window still has the readable name")
        #expect(await lists.structure.renameSection(shown, to: "Garage") == .encrypted)
        #expect(await repository.sectionsSnapshot("p").first?.name == "enc:v1:abc")
    }

    @Test("An encrypted label name is never renamed; its colour still changes", arguments: secrets)
    func label(secret: String) async {
        let label = TaskLabel(id: "l", name: secret, color: "#3b82f6")
        let repository = FixtureRepository(labels: [label], now: { now })
        let lists = makeLists(repository)
        #expect(!lists.structure.canRename(label))
        #expect(await lists.structure.editLabel(label, name: "Errands", color: nil) == .encrypted)
        #expect(await repository.labelsSnapshot() == [label])
        #expect(await lists.structure.editLabel(label, name: secret, color: "#ec4899") == nil)
        let stored = await repository.labelsSnapshot().first
        #expect(stored?.name == secret)
        #expect(stored?.color == "#ec4899")
    }

    @Test("A name the window now has as encrypted is protected, even from an older copy")
    func currentValue() async {
        let sealedProject = Project(id: "p", name: "enc:v1:abc")
        let sealedLabel = TaskLabel(id: "l", name: "enc:v1:def")
        let repository = FixtureRepository(projects: [sealedProject], labels: [sealedLabel], now: { now })
        let lists = makeLists(repository)
        let runs = run(lists)
        defer { runs.cancel() }
        #expect(await eventually { lists.projects.hasLoaded && lists.labels.hasLoaded })

        // What an editor opened before the names arrived encrypted still has.
        let olderProject = Project(id: "p", name: "Garden")
        let olderLabel = TaskLabel(id: "l", name: "Errands")
        #expect(!lists.structure.canRename(olderProject))
        #expect(!lists.structure.canRename(olderLabel))
        #expect(await lists.structure.editProject(olderProject, name: "Yard", color: nil) == .encrypted)
        #expect(await lists.structure.editLabel(olderLabel, name: "Shop", color: nil) == .encrypted)
        #expect(await repository.projectsSnapshot().first?.name == "enc:v1:abc")
        #expect(await repository.labelsSnapshot().first?.name == "enc:v1:def")
    }

    @Test("Readable names, and text that only looks like the envelope, are renamed as before")
    func readable() async {
        let project = Project(id: "p", name: "enc:v:not-a-version")
        let label = TaskLabel(id: "l", name: "Errands")
        let repository = FixtureRepository(projects: [project], labels: [label], now: { now })
        let lists = makeLists(repository)
        #expect(lists.structure.canRename(project))
        #expect(await lists.structure.editProject(project, name: "Garden", color: nil) == nil)
        #expect(lists.undo.toast?.action == .structure(StructureUndo(.project, .changed, name: "Garden")))
        #expect(await lists.structure.editLabel(label, name: "Shopping", color: nil) == nil)
        #expect(await repository.projectsSnapshot().first?.name == "Garden")
        #expect(await repository.labelsSnapshot().first?.name == "Shopping")
    }

    @Test("A reserved prefix, a stale encrypted name and missing permissions have different remedies")
    func nameErrors() async {
        let project = Project(id: "p", name: "Home")
        let repository = FixtureRepository(projects: [project], now: { now })
        let lists = makeLists(repository)
        let reserved = "  enc:v12:example "
        #expect(await lists.structure.createLabel(name: reserved) == .reservedName)
        #expect(await lists.structure.editProject(project, name: reserved, color: nil) == .reservedName)
        #expect(await repository.labelsSnapshot().isEmpty)
        #expect(await repository.projectsSnapshot().first?.name == "Home")
        #expect(lists.undo.toast == nil)
        #expect(StructureFailure(StructureError.protectedName) == .encrypted)
        #expect(StructureFailure(StructureError.notAllowed) == .notAllowed)
    }

    @Test("Deleting and archiving an item with an encrypted name still work")
    func otherActions() async {
        let project = Project(id: "p", name: "enc:v1:abc")
        let label = TaskLabel(id: "l", name: "enc:v1:def")
        let repository = FixtureRepository(projects: [project], labels: [label], now: { now })
        let lists = makeLists(repository)
        #expect(await lists.structure.deleteLabel(label) == nil)
        #expect(await repository.labelsSnapshot().isEmpty)
        #expect(await lists.structure.archiveProject(project) == nil)
        #expect(await repository.projectsSnapshot().first?.isArchived == true)
        #expect(await repository.projectsSnapshot().first?.name == "enc:v1:abc")
    }

    @Test("A refused name is not entered again over an encrypted one; a refused colour is")
    func correction() async {
        let project = Project(id: "p", name: "enc:v1:abc", color: "#ef4444")
        let repository = FixtureRepository(projects: [project], now: { now })
        let lists = makeLists(repository)

        let renamed = RefusedStructureChange(
            id: "c1", kind: .project, entityID: "p", currentName: project.name, projectID: "p", reason: "invalid",
            name: "Garden")
        await repository.simulateRefusal(renamed)
        #expect(lists.structure.protectsName(renamed))
        #expect(!lists.structure.canCorrect(renamed))
        #expect(await lists.structure.correct(renamed, name: "Garden") == .encrypted)
        #expect(await repository.projectsSnapshot().first?.name == project.name)
        #expect(lists.undo.toast == nil)
        let kept = await first(repository.refusedStructureChanges()) { _ in true }
        #expect(kept == [renamed], "The refused change stays until the user discards it")

        // An entered name that is itself encrypted is never sent again either.
        let sealedEntry = RefusedStructureChange(
            id: "c2", kind: .label, entityID: "l", currentName: "Errands", reason: "invalid", name: "enc:v1:zzz")
        #expect(lists.structure.protectsName(sealedEntry))
        #expect(!lists.structure.canCorrect(sealedEntry))

        // A refused colour alone: entered again, the name stays as stored.
        let recoloured = RefusedStructureChange(
            id: "c3", kind: .project, entityID: "p", currentName: project.name, projectID: "p", reason: "invalid",
            color: "#22c55e")
        await repository.simulateRefusal(recoloured)
        #expect(!lists.structure.protectsName(recoloured))
        #expect(lists.structure.canCorrect(recoloured))
        #expect(await lists.structure.correct(recoloured, name: "") == nil)
        let stored = await repository.projectsSnapshot().first
        #expect(stored?.name == project.name)
        #expect(stored?.color == "#22c55e")
    }

    @Test("A refused section name is not entered again over a stored encrypted one")
    func sectionCorrection() async {
        let project = Project(id: "p", name: "Home")
        let section = ProjectSection(id: "s1", name: "enc:v1:abc", projectID: "p")
        let repository = FixtureRepository(projects: [project], sections: [section], now: { now })
        let lists = makeLists(repository)
        // The notice names the section as it was before its name was encrypted.
        let change = RefusedStructureChange(
            id: "c1", kind: .section, entityID: "s1", currentName: "Kitchen", projectID: "p", reason: "invalid",
            name: "Pantry")
        #expect(await lists.structure.correct(change, name: "Pantry") == .encrypted)
        #expect(await repository.sectionsSnapshot("p").first?.name == "enc:v1:abc")
    }

    @Test("Switching to an account without encrypted names renames as before")
    func switchingAccounts() async {
        // The same IDs in two accounts: an encrypted one, then an ordinary one.
        let sealed = FixtureRepository(projects: [Project(id: "p", name: "enc:v1:abc")], now: { now })
        let ordinary = FixtureRepository(projects: [Project(id: "p", name: "Garden")], now: { now })
        let sealedLists = makeLists(sealed)
        let sealedFailure = await sealedLists.structure.editProject(
            Project(id: "p", name: "enc:v1:abc"), name: "Yard", color: nil)
        #expect(sealedFailure == .encrypted)
        let ordinaryLists = makeLists(ordinary)
        let ordinaryFailure = await ordinaryLists.structure.editProject(
            Project(id: "p", name: "Garden"), name: "Yard", color: nil)
        #expect(ordinaryFailure == nil)
        #expect(await ordinary.projectsSnapshot().first?.name == "Yard")
        #expect(await sealed.projectsSnapshot().first?.name == "enc:v1:abc")
    }

    /// The first value of `stream` that satisfies `condition`.
    private func first<T: Sendable>(_ stream: AsyncStream<T>, where condition: (T) -> Bool) async -> T? {
        for await value in stream where condition(value) { return value }
        return nil
    }
}

/// What the app says about an encrypted name never names its stored value (issue #32).
@Suite("Encrypted names: texts and searches")
@MainActor
struct EncryptedNameTextTests {
    nonisolated static let secret = "enc:v1:bm9uY2U:Y2lwaGVydGV4dA"

    /// What `StructureNamePresentation.text` does in the app, as a stand-in.
    private func shown(_ kind: StructureUndo.Kind, _ name: String) -> String {
        EncryptedValue.isEncrypted(name) ? "Encrypted \(kind.rawValue)" : name
    }

    @Test("Undo texts pass every name through the app's rule")
    func undoNames() {
        let secret = Self.secret
        #expect(UndoAction.moved(projectName: secret).showingNames(shown) == .moved(projectName: "Encrypted project"))
        #expect(
            UndoAction.moved(projectName: "Home › \(secret)").showingNames(shown)
                == .moved(projectName: "Home › Encrypted section"))
        #expect(
            UndoAction.moved(projectName: "\(secret) › Kitchen").showingNames(shown)
                == .moved(projectName: "Encrypted project › Kitchen"))
        #expect(UndoAction.moved(projectName: nil).showingNames(shown) == .moved(projectName: nil))
        #expect(
            UndoAction.structure(StructureUndo(.label, .deleted, name: secret)).showingNames(shown)
                == .structure(StructureUndo(.label, .deleted, name: "Encrypted label")))
        let archived = UndoAction.projectArchived(name: secret).showingNames(shown)
        #expect(archived == .projectArchived(name: "Encrypted project"))
        let restored = UndoAction.projectRestored(name: secret).showingNames(shown)
        #expect(restored == .projectRestored(name: "Encrypted project"))
        // Readable names, also with the separator in them, and other actions stay as they are.
        #expect(UndoAction.moved(projectName: "A › B › C").showingNames(shown) == .moved(projectName: "A › B › C"))
        #expect(UndoAction.completed(title: secret).showingNames(shown) == .completed(title: secret))
        for action in [UndoAction.moved(projectName: secret), .projectArchived(name: secret)] {
            let text = UndoActionText(action.showingNames(shown))
            if case let .text(value) = text.argument { #expect(!value.contains("enc:")) }
        }
    }

    @Test("Searches never match an encrypted name by its stored value")
    func searches() {
        let sealed = Project(id: "sealed", name: Self.secret)
        let garden = Project(id: "garden", name: "Garden")
        let rows = [ProjectRow(project: sealed, depth: 0), ProjectRow(project: garden, depth: 0)]
        #expect(SearchMatching.projects(matching: "enc", in: rows).isEmpty)
        #expect(SearchMatching.projects(matching: "garden", in: rows).map(\.project.id) == ["garden"])
        let labels = [TaskLabel(id: "l1", name: Self.secret), TaskLabel(id: "l2", name: "Encore")]
        #expect(FiltersSearch.labels(labels, matching: "enc").map(\.id) == ["l2"])
        #expect(FiltersSearch.labels(labels, matching: "").count == 2, "Without a query every label is listed")
        let overview = ProjectOutline.overview(projects: [sealed, garden], counts: OpenTaskCounts(), query: "v1")
        #expect(overview.isEmpty)
        #expect(ProjectOutline.overview(projects: [sealed, garden], counts: OpenTaskCounts()).count == 2)
    }
}
