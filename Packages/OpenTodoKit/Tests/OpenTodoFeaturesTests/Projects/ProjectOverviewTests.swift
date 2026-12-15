import Foundation
import OpenTodoFeatures
import OpenTodoModel
import Testing

@Suite("Project overview: every depth, filter, archived only, progress")
@MainActor
struct ProjectOverviewTests {
    static let projects: [Project] = [
        Project(id: "home", name: "Home", position: 1),
        Project(id: "garden", name: "Garden", position: 1, parentID: "home"),
        Project(id: "greenhouse", name: "Gewächshaus", position: 1, parentID: "garden"),
        Project(id: "work", name: "Work", position: 2),
        Project(id: "trip", name: "Trip home", position: 3, isArchived: true),
        Project(id: "attic", name: "Attic", position: 4, parentID: "home", isArchived: true),
    ]

    private func overview(_ query: String = "", archivedOnly: Bool = false) -> [ProjectListItem] {
        ProjectOutline.overview(projects: Self.projects, counts: .zero, query: query, archivedOnly: archivedOnly)
    }

    @Test("Active projects, each sub-project under its parent at every depth")
    func nested() {
        #expect(overview().map(\.id) == ["home", "garden", "greenhouse", "work"])
        #expect(overview().map(\.depth) == [0, 1, 2, 0])
        #expect(overview("  \n").map(\.depth) == [0, 1, 2, 0], "A blank filter filters nothing")
    }

    @Test("The filter ignores case and accents, looks at sub-projects and lists the matches flat")
    func filter() {
        #expect(overview(" gewachs ").map(\.id) == ["greenhouse"])
        #expect(overview("gewachs").map(\.depth) == [0])
        #expect(overview("HOME").map(\.id) == ["home"], "The archived Trip home is not among them")
        #expect(overview("nothing").isEmpty)
    }

    @Test("Archived only: the archived projects by name, filtered the same way")
    func archivedOnly() {
        #expect(overview(archivedOnly: true).map(\.id) == ["attic", "trip"])
        #expect(overview("home", archivedOnly: true).map(\.id) == ["trip"])
    }

    @Test("Progress is a dash for an empty project and before the history has loaded")
    func progress() {
        let counts = OpenTaskCounts(projects: ["home": 1, "garden": 2], completedProjects: ["home": 3, "work": 2])
        let known = ProjectOutline.overview(projects: Self.projects, counts: counts)
        #expect(known.map(\.shownProgress) == [0.75, 0, nil, 1])
        #expect(known[2].progress == 0, "Empty, not unknown")

        let unknown = ProjectOutline.overview(projects: Self.projects, counts: OpenTaskCounts(projects: ["home": 1]))
        #expect(unknown.allSatisfy { $0.shownProgress == nil })
    }
}
