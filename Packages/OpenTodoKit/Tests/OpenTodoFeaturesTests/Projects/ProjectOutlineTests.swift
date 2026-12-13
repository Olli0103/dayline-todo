import Foundation
import OpenTodoFeatures
import OpenTodoFixtures
import OpenTodoModel
import Testing

@Suite("Projects list: two levels, counts, sub-projects")
@MainActor
struct ProjectOutlineTests {
    /// A > B > C > D, E under an unknown parent, F, and X and Y in a parent cycle.
    static let tree: [Project] = [
        Project(id: "a", name: "A", position: 1),
        Project(id: "b", name: "B", position: 1, parentID: "a"),
        Project(id: "c", name: "C", position: 1, parentID: "b"),
        Project(id: "d", name: "D", position: 1, parentID: "c"),
        Project(id: "c2", name: "C2", position: 2, parentID: "b"),
        Project(id: "e", name: "E", position: 2, parentID: "missing"),
        Project(id: "f", name: "F", position: 3),
        Project(id: "x", name: "X", position: 4, parentID: "y"),
        Project(id: "y", name: "Y", position: 5, parentID: "x"),
    ]

    @Test("Sample data: projects in server order, Home's sub-project inside it, own counts")
    func sample() {
        let data = Fixtures.sample(.english)
        let counts = OpenTaskCounts.counting(
            data.tasks, now: Fixtures.referenceDate, calendar: Fixtures.referenceCalendar)
        let items = ProjectOutline.items(projects: data.projects, counts: counts)

        #expect(items.map(\.id) == [P.home.en, P.work.en, P.garden.en])
        #expect(items.map(\.depth) == [0, 0, 0])
        #expect(items[0].children.map(\.id) == [P.longName.en])
        #expect(items[0].children.map(\.depth) == [1])
        #expect(items[1].children.isEmpty && items[2].children.isEmpty)

        // Own open tasks only, deferred and Someday ones included (OpenTaskCounts, #152).
        #expect(items.map(\.openCount) == [P.home, .work, .garden].map { counts.count(for: $0.en) })
        #expect(items[0].openCount == 6, "Home: its deferred task (paint the shed) is counted")
        #expect(items[1].openCount == 10)
        #expect(items[2].openCount == 0)
        #expect(items[0].children[0].openCount == 0)
    }

    @Test("At most two levels: deeper sub-projects are counted on the visible one above them")
    func twoLevels() {
        let counts = OpenTaskCounts(projects: ["a": 2, "b": 1, "d": 7])
        let items = ProjectOutline.items(projects: Self.tree, counts: counts)

        // The cycle is broken at its first project in list order (ProjectsModel.hierarchy).
        #expect(items.map(\.id) == ["a", "e", "f", "x"].map { ProjectID($0) })
        #expect(items[3].children.map(\.id) == ["y"])
        #expect(items[0].children.map(\.id) == ["b"])
        #expect(items[0].children[0].hiddenSubprojectCount == 3, "C, D and C2 are on B's screen")
        #expect(items[0].children[0].children.isEmpty)
        #expect(items[0].openCount == 2)
        #expect(items[0].children[0].openCount == 1)
        #expect(items.allSatisfy { $0.depth == 0 } && items[0].children.allSatisfy { $0.depth == 1 })
    }

    @Test("Unknown parents and parent cycles never hide a project")
    func nothingHidden() {
        let items = ProjectOutline.items(projects: Self.tree, counts: .zero)
        let shown = items.flatMap { [$0.id] + $0.children.map(\.id) }
        let hidden = items.flatMap(\.children).map(\.hiddenSubprojectCount).reduce(0, +)
        #expect(shown.count + hidden == Self.tree.count)
        #expect(shown.contains("e"), "A project under an unknown parent is top-level")
        #expect(shown.contains("x") && shown.contains("y"), "Projects in a cycle are shown")
    }

    @Test("A project's screen lists its sub-projects at every depth, depth relative to it")
    func subprojects() {
        let counts = OpenTaskCounts(projects: ["d": 4])
        let ofA = ProjectOutline.subprojects(of: "a", projects: Self.tree, counts: counts)
        #expect(ofA.map(\.id) == ["b", "c", "d", "c2"].map { ProjectID($0) })
        #expect(ofA.map(\.depth) == [0, 1, 2, 1])
        #expect(ofA.map(\.openCount) == [0, 0, 4, 0])

        let ofB = ProjectOutline.subprojects(of: "b", projects: Self.tree, counts: counts)
        #expect(ofB.map(\.id) == ["c", "d", "c2"].map { ProjectID($0) })
        #expect(ofB.map(\.depth) == [0, 1, 0])

        #expect(ProjectOutline.subprojects(of: "d", projects: Self.tree, counts: counts).isEmpty)
        #expect(ProjectOutline.subprojects(of: "f", projects: Self.tree, counts: counts).isEmpty)
        #expect(ProjectOutline.subprojects(of: "unknown", projects: Self.tree, counts: counts).isEmpty)
    }

    @Test("No projects, no items")
    func empty() {
        #expect(ProjectOutline.items(projects: [], counts: .zero).isEmpty)
    }

    /// P (sub-projects P1, P2), Q, R (sub-project R1).
    static func outline() -> [ProjectListItem] {
        func item(_ id: String, depth: Int, children: [ProjectListItem] = []) -> ProjectListItem {
            ProjectListItem(
                project: Project(id: ProjectID(id), name: id, position: 0), depth: depth, openCount: 0,
                children: children)
        }
        return [
            item("p", depth: 0, children: [item("p1", depth: 1), item("p2", depth: 1)]),
            item("q", depth: 0),
            item("r", depth: 0, children: [item("r1", depth: 1)]),
        ]
    }

    @Test("Rows: a parent's sub-projects follow it unless it is collapsed (P-2)")
    func rows() {
        let open = ProjectOutline.rows(Self.outline(), collapsed: [])
        #expect(open.map(\.id.rawValue) == ["p", "p1", "p2", "q", "r", "r1"])
        #expect(open.map(\.parentID?.rawValue) == [nil, "p", "p", nil, nil, "r"])
        let folded = ProjectOutline.rows(Self.outline(), collapsed: ["p"])
        #expect(folded.map(\.id.rawValue) == ["p", "q", "r", "r1"])
    }

    @Test("A drag in Edit mode moves a project among its siblings only (P-2)")
    func siblingMove() {
        let rows = ProjectOutline.rows(Self.outline(), collapsed: [])
        // Q (row 3) dropped before P (row 0): first among the top-level projects.
        let up = ProjectOutline.siblingMove(in: rows, from: 3, to: 0)
        #expect(up?.siblings.map(\.id.rawValue) == ["p", "q", "r"])
        #expect(up?.from == 1 && up?.to == 0)
        // P (row 0) dropped at the end: after R.
        let down = ProjectOutline.siblingMove(in: rows, from: 0, to: 6)
        #expect(down?.from == 0 && down?.to == 3)
        // P (row 0) dropped between its own sub-projects: it stays.
        #expect(ProjectOutline.siblingMove(in: rows, from: 0, to: 2) == nil)
        // P2 (row 2) dropped before P1 (row 1): first of P's sub-projects.
        let child = ProjectOutline.siblingMove(in: rows, from: 2, to: 1)
        #expect(child?.siblings.map(\.id.rawValue) == ["p1", "p2"])
        #expect(child?.from == 1 && child?.to == 0)
        // P1 dropped past the end of the list: last of P's sub-projects, never under R.
        let out = ProjectOutline.siblingMove(in: rows, from: 1, to: 6)
        #expect(out?.siblings.map(\.id.rawValue) == ["p1", "p2"])
        #expect(out?.from == 0 && out?.to == 2)
        // R1 alone among its siblings: nothing moves.
        #expect(ProjectOutline.siblingMove(in: rows, from: 5, to: 0) == nil)
        #expect(ProjectOutline.siblingMove(in: rows, from: 9, to: 0) == nil)
    }
}
