import Foundation
import Testing
@testable import OpenTodoModel

private let created = Date(timeIntervalSince1970: 1_773_000_000)

private func task(
    _ id: TaskID, project: ProjectID? = "p", section: SectionID? = nil, position: Double, labels: [LabelID] = []
) -> TaskItem {
    TaskItem(
        id: id, title: id.rawValue, labelIDs: labels, projectID: project, sectionID: section, createdAt: created,
        position: position)
}

/// `"heading: id id …"` per group; "-" is "No section".
private func outline(_ groups: [SectionGroup]) -> [String] {
    groups.map { ($0.section?.id.rawValue ?? "-") + ": " + $0.tasks.map(\.id.rawValue).joined(separator: " ") }
}

@Suite("Sections: grouping a project")
struct SectionGroupingTests {
    @Test("No section first, then sections by (position, id), tasks by (position, id); empty sections kept")
    func groupingAndOrder() {
        let sections = [
            ProjectSection(id: "s-b", name: "B", projectID: "p", position: 2),
            ProjectSection(id: "s-a2", name: "A2", projectID: "p", position: 1),
            ProjectSection(id: "s-a1", name: "A1", projectID: "p", position: 1),
            ProjectSection(id: "s-empty", name: "Empty", projectID: "p", position: 3),
        ]
        let tasks = [
            task("t5", section: "s-b", position: 1),
            task("t4", section: "s-a1", position: 2),
            task("t3", section: "s-a1", position: 2),
            task("t2", position: 9),
            task("t1", position: 1),
            task("t6", section: "s-a2", position: 0),
        ]
        let groups = SectionGrouping.groups(of: "p", tasks: tasks, sections: sections)
        #expect(outline(groups) == ["-: t1 t2", "s-a1: t3 t4", "s-a2: t6", "s-b: t5", "s-empty: "])
        #expect(groups.first?.id == nil)
        #expect(groups.dropFirst().map(\.section?.name) == ["A1", "A2", "B", "Empty"])
    }

    @Test("No \"No section\" group without unsectioned tasks; nothing for an empty project")
    func noEmptyUnsectionedGroup() {
        let sections = [ProjectSection(id: "s", name: "S", projectID: "p", position: 1)]
        let sectioned = [task("t", section: "s", position: 1)]
        #expect(outline(SectionGrouping.groups(of: "p", tasks: sectioned, sections: sections)) == ["s: t"])
        #expect(SectionGrouping.groups(of: "p", tasks: [TaskItem](), sections: [ProjectSection]()).isEmpty)
        #expect(outline(SectionGrouping.groups(of: "p", tasks: [TaskItem](), sections: sections)) == ["s: "])
    }

    @Test("Tasks pointing at an unknown, deleted or foreign section fall back to No section")
    func orphanTasks() {
        let sections = [
            ProjectSection(id: "live", name: "Live", projectID: "p", position: 1),
            ProjectSection(id: "gone", name: "Gone", projectID: "p", position: 2, deletedAt: created),
            ProjectSection(id: "other", name: "Elsewhere", projectID: "q", position: 0),
        ]
        let tasks = [
            task("in-live", section: "live", position: 1),
            task("in-gone", section: "gone", position: 2),
            task("in-unknown", section: "never-received", position: 3),
            task("in-other", section: "other", position: 4),
            task("other-project", project: "q", section: "other", position: 5),
            task("no-project", project: nil, position: 6),
        ]
        let groups = SectionGrouping.groups(of: "p", tasks: tasks, sections: sections)
        #expect(outline(groups) == ["-: in-gone in-unknown in-other", "live: in-live"])
    }

    @Test("Visible sections: the project's, not deleted, in (position, id) order")
    func visibleSections() {
        let sections = [
            ProjectSection(id: "b", name: "B", projectID: "p", position: 1),
            ProjectSection(id: "a", name: "A", projectID: "p", position: 1),
            ProjectSection(id: "d", name: "D", projectID: "p", position: 0, deletedAt: created),
            ProjectSection(id: "c", name: "C", projectID: "q", position: 0),
        ]
        #expect(SectionGrouping.visibleSections(of: "p", in: sections).map(\.id) == ["a", "b"])
        #expect(sections.sortedForList().map(\.id) == ["c", "d", "a", "b"])
    }
}

@Suite("Labels: resolving a task's labels")
struct LabelLookupTests {
    let labels = [
        TaskLabel(id: "l-waiting", name: "Waiting", color: "#868e96", position: 3),
        TaskLabel(id: "l-errands", name: "Errands", color: "#f59e0b", position: 1),
        TaskLabel(id: "l-phone", name: "Phone", position: 1),
        TaskLabel(id: "l-old", name: "Old", position: 0, deletedAt: created),
    ]

    @Test("Unknown and deleted IDs are hidden, duplicates count once, list order")
    func resolve() {
        let lookup = LabelLookup(labels)
        let carrying = task("t", labels: ["l-waiting", "never-received", "l-old", "l-phone", "l-errands", "l-phone"])
        #expect(lookup.labels(for: carrying).map(\.name) == ["Errands", "Phone", "Waiting"])
        #expect(lookup.label("l-old") == nil)
        #expect(lookup.label("never-received") == nil)
        #expect(lookup.label("l-errands")?.color == "#f59e0b")
        #expect(LabelLookup.empty.labels(for: carrying).isEmpty)
        #expect(lookup.labels(for: task("u", position: 1)).isEmpty)
    }

    @Test("Labels sort by (position, id)")
    func order() {
        #expect(labels.sortedForList().map(\.id) == ["l-old", "l-errands", "l-phone", "l-waiting"])
    }

    @Test("Sections and labels are Codable value types")
    func codable() throws {
        let section = ProjectSection(id: "s", name: "S", projectID: "p", position: 1, color: "#123456")
        let label = TaskLabel(id: "l", name: "L", color: nil, position: 2, deletedAt: created)
        let group = SectionGroup(section: section, tasks: [task("t", section: "s", position: 1)])
        #expect(try JSONDecoder().decode(ProjectSection.self, from: JSONEncoder().encode(section)) == section)
        #expect(try JSONDecoder().decode(TaskLabel.self, from: JSONEncoder().encode(label)) == label)
        #expect(try JSONDecoder().decode(SectionGroup.self, from: JSONEncoder().encode(group)) == group)
    }
}

private func task(_ id: TaskID, labels: [LabelID]) -> TaskItem {
    task(id, position: 1, labels: labels)
}
