import Foundation
import OpenTodoAPI
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoPersistence
import OpenTodoSync
import Testing
@testable import OpenTodoRepository

/// `"heading: id id …"` per group; "-" is "No section".
private func outline(_ groups: [SectionGroup]) -> [String] {
    groups.map { ($0.section?.id.rawValue ?? "-") + ": " + $0.tasks.map(\.id.rawValue).joined(separator: " ") }
}

private func fixtureRepository(_ data: FixtureDataset) -> FixtureRepository {
    FixtureRepository(
        projects: data.projects, tasks: data.tasks, sections: data.sections, labels: data.labels,
        calendar: Fixtures.referenceCalendar, now: { Fixtures.referenceDate })
}

/// Sections and labels (WP-27) in both repositories.
@Suite("Repository: sections and labels")
struct SectionsAndLabelsRepositoryTests {
    let now = Fixtures.referenceDate

    @Test("FixtureRepository: sections, grouped project, labels and label tasks", arguments: FixtureLanguage.allCases)
    func fixtureSample(language: FixtureLanguage) async {
        let data = Fixtures.sample(language)
        let repository = fixtureRepository(data)
        let work = Fixtures.SampleProject.work.id(language)
        let meetings = Fixtures.SampleSection.meetings.id(language)
        let planning = Fixtures.SampleSection.planning.id(language)
        func id(_ task: Fixtures.SampleTask) -> String { task.id(language).rawValue }

        #expect(await firstValue(from: repository.sections(work))?.map(\.id) == [meetings, planning])
        #expect(
            await firstValue(from: repository.groupedProject(work)).map(outline) == [
                "-: \(id(.expenseReport)) \(id(.prepareSlides)) \(id(.onboardingGuide)) \(id(.teamOffsite)) "
                    + "\(id(.quarterPlan)) \(id(.returnContract)) \(id(.summerParty))",
                "\(meetings): \(id(.standUpNotes)) \(id(.tokyoCall)) \(id(.newYorkReview))",
                "\(planning): ",
            ])
        #expect(await firstValue(from: repository.groupedProject("unknown")) == [])
        #expect(await firstValue(from: repository.labels()) == data.labels.sortedForList())
        #expect(
            await firstValue(from: repository.labelTasks(Fixtures.errandsLabel(language)))?.map(\.id)
                == [Fixtures.SampleTask.buyMilk.id(language)])
        #expect(await firstValue(from: repository.labelTasks("unknown")) == [])

        // The row of `buyMilk` shows its label by name.
        let labels = LabelLookup(await firstValue(from: repository.labels()) ?? [])
        let milk = await repository.task(Fixtures.SampleTask.buyMilk.id(language))
        #expect(milk.map { labels.labels(for: $0).map(\.name) } == [language == .english ? "Errands" : "Besorgungen"])
    }

    @Test("FixtureRepository: deleted sections and labels are hidden; commands regroup and relabel")
    func fixtureDeletedAndCommands() async throws {
        let created = now.addingTimeInterval(-3_600)
        let sections = [
            ProjectSection(id: "live", name: "Live", projectID: "p", position: 1),
            ProjectSection(id: "gone", name: "Gone", projectID: "p", position: 0, deletedAt: created),
        ]
        let labels = [
            TaskLabel(id: "l", name: "L", position: 1),
            TaskLabel(id: "old", name: "Old", position: 0, deletedAt: created),
        ]
        let tasks = [
            TaskItem(
                id: "a", title: "A", labelIDs: ["old", "l"], projectID: "p", sectionID: "gone", createdAt: created,
                position: 1),
            TaskItem(
                id: "b", title: "B", labelIDs: ["old"], projectID: "p", sectionID: "live", createdAt: created,
                position: 2),
        ]
        let repository = FixtureRepository(
            projects: [Project(id: "p", name: "P")], tasks: tasks, sections: sections, labels: labels,
            now: { Fixtures.referenceDate })
        #expect(await firstValue(from: repository.sections("p"))?.map(\.id) == ["live"])
        #expect(await firstValue(from: repository.groupedProject("p")).map(outline) == ["-: a", "live: b"])
        #expect(await firstValue(from: repository.labels())?.map(\.id) == ["l"])
        #expect(await firstValue(from: repository.labelTasks("old")) == [])
        #expect(await firstValue(from: repository.labelTasks("l"))?.map(\.id) == ["a"])

        let grouped = repository.groupedProject("p")
        let labelled = repository.labelTasks("l")
        let b = try #require(await repository.task("b"))
        var edited = b
        edited.labelIDs = ["l"]
        try await repository.perform(try #require(Command.update(b, to: edited, id: "c1")))
        #expect(await firstValue(from: labelled) { $0.count == 2 }?.map(\.id) == ["a", "b"])
        try await repository.perform(.complete(id: "c2", taskID: "a", completedAt: now))
        #expect(await firstValue(from: grouped) { $0.count == 1 }.map(outline) == ["live: b"])
        #expect(await firstValue(from: labelled) { $0.count == 1 }?.map(\.id) == ["b"])
    }

    @Test("LiveRepository gives the same sections, groups and labels as FixtureRepository",
          arguments: StoreKind.allCases)
    func liveParity(kind: StoreKind) async throws {
        for language in FixtureLanguage.allCases {
            let data = Fixtures.sample(language)
            let h = try await Harness(
                kind, tasks: data.tasks, projects: data.projects, sections: data.sections, labels: data.labels)
            let fixture = fixtureRepository(data)

            for project in data.projects.map(\.id) + ["unknown"] {
                let expectedSections = await fixture.sectionsSnapshot(project)
                #expect(await firstValue(from: h.repository.sections(project)) == expectedSections)
                #expect(
                    await firstValue(from: h.repository.groupedProject(project))
                        == (await fixture.groupedProjectSnapshot(project)))
            }
            #expect(await firstValue(from: h.repository.labels()) == (await fixture.labelsSnapshot()))
            for label in data.labels.map(\.id) + ["unknown"] {
                let expectedTasks = await fixture.labelTasksSnapshot(label)
                #expect(await firstValue(from: h.repository.labelTasks(label)) == expectedTasks)
            }

            // After the same command, both still agree (sync states differ by design).
            let work = Fixtures.SampleProject.work.id(language)
            let standUp = Fixtures.SampleTask.standUpNotes.id(language)
            let command = Command.complete(id: "c1", taskID: standUp, completedAt: now)
            try await h.repository.perform(command)
            try await fixture.perform(command)
            let live = await firstValue(from: h.repository.groupedProject(work)) { groups in
                !groups.contains { $0.tasks.contains { $0.id == standUp } }
            }
            #expect(live.map(outline) == outline(await fixture.groupedProjectSnapshot(work)))
        }
    }

    @Test("Refresh derives sections and labels from synced fields; deleted ones are hidden",
          arguments: StoreKind.allCases)
    func liveRefresh(kind: StoreKind) async throws {
        let h = try await Harness(kind)
        h.server.write("project", "p", "name", .string("P"), ts: 1)
        h.server.write("project", "p", "position", .number(1), ts: 1)
        h.server.seed(
            TaskItem(
                id: "t", title: "T", labelIDs: ["l1", "never-sent", "gone"], projectID: "p", sectionID: "s1",
                createdAt: now))
        for (id, name, position) in [("s1", "Now", 1.0), ("s2", "Later", 2.0), ("deleted", "Deleted", 3.0)] {
            h.server.write("section", id, "name", .string(name), ts: 2)
            h.server.write("section", id, "project_id", .string("p"), ts: 2)
            h.server.write("section", id, "position", .number(position), ts: 2)
        }
        h.server.write("section", "s1", "color", .string("#2f9e44"), ts: 2)
        h.server.write("section", "s1", "flow_mode", .string(""), ts: 2)
        h.server.write("section", "deleted", "deleted_at", .number(1_000), ts: 3)
        for (id, name, position) in [("l1", "Errands", 1.0), ("l2", "Phone", 2.0), ("gone", "Gone", 3.0)] {
            h.server.write("label", id, "name", .string(name), ts: 2)
            h.server.write("label", id, "position", .number(position), ts: 2)
        }
        h.server.write("label", "l1", "color", .string("#f59e0b"), ts: 2)
        h.server.write("label", "gone", "deleted_at", .number(1_000), ts: 3)

        await h.repository.refresh()

        #expect(h.server.requests == ["GET /api/v1/health", "POST /api/v1/sync"])
        let sections = await firstValue(from: h.repository.sections("p")) { $0.count == 2 }
        #expect(
            sections == [
                ProjectSection(id: "s1", name: "Now", projectID: "p", position: 1, color: "#2f9e44"),
                ProjectSection(id: "s2", name: "Later", projectID: "p", position: 2),
            ])
        #expect(await firstValue(from: h.repository.groupedProject("p")).map(outline) == ["s1: t", "s2: "])
        let labels = await firstValue(from: h.repository.labels()) { $0.count == 2 }
        #expect(labels?.map(\.name) == ["Errands", "Phone"])
        #expect(LabelLookup(labels ?? []).labels(for: try #require(try await h.task("t"))).map(\.name) == ["Errands"])
        #expect(await firstValue(from: h.repository.labelTasks("l1"))?.map(\.id) == ["t"])
        #expect(await firstValue(from: h.repository.labelTasks("gone")) == [])
        #expect(await h.repository.diagnostics().isEmpty)
    }

    @Test("Refresh: a deleted project's sections are hidden; a value that does not decode is reported",
          arguments: StoreKind.allCases)
    func liveRefreshOrphansAndBadValues(kind: StoreKind) async throws {
        let h = try await Harness(kind)
        h.server.write("project", "p", "name", .string("P"), ts: 1)
        h.server.write("project", "q", "name", .string("Q"), ts: 1)
        h.server.write("project", "q", "deleted_at", .number(1_000), ts: 2)
        for (id, project) in [("sp", "p"), ("sq", "q")] {
            h.server.write("section", id, "name", .string("In " + project), ts: 2)
            h.server.write("section", id, "project_id", .string(project), ts: 2)
        }
        h.server.write("label", "bad", "name", .number(3), ts: 2)

        await h.repository.refresh()

        #expect(await firstValue(from: h.repository.sections("p")) { !$0.isEmpty }?.map(\.id) == ["sp"])
        #expect(await firstValue(from: h.repository.sections("q")) == [])
        #expect(try await h.store.write { try $0.section("sq") }?.isDeleted == false)
        #expect(await h.repository.diagnostics() == [.sync(.skippedValue(entity: .label("bad"), field: "name"))])
    }
}
