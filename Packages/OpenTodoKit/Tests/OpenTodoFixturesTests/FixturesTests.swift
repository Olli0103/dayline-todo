import Foundation
import Testing
import OpenTodoModel
@testable import OpenTodoFixtures

@Suite("Fixtures")
struct FixturesTests {
    @Test("Sample data gives the documented Today and Overdue buckets", arguments: FixtureLanguage.allCases)
    func sampleBuckets(language: FixtureLanguage) {
        let data = Fixtures.sample(language)
        let buckets = TodayBucketing.buckets(
            for: data.tasks,
            now: Fixtures.referenceDate,
            calendar: Fixtures.referenceCalendar
        )
        typealias T = Fixtures.SampleTask
        // WP-27b appended a passed deadline (Overdue), a deadline today and a started task
        // (the day) and two This Evening tasks.
        #expect(
            buckets.overdue.map(\.id)
                == [T.electricityBill, .renewPassport, .cancelMembership, .expenseReport].map { $0.id(language) })
        #expect(
            buckets.today.map(\.id)
                == [T.callPlumber, .standUpNotes, .longTitle, .tokyoCall, .returnContract, .summerParty].map {
                    $0.id(language)
                })
        #expect(buckets.evening.map(\.id) == [T.packGymBag, .callParents].map { $0.id(language) })
    }

    @Test("The Tokyo task is upcoming for a user in Tokyo")
    func sampleBucketsInTokyo() {
        var tokyo = Calendar(identifier: .gregorian)
        tokyo.timeZone = TimeZone(identifier: "Asia/Tokyo")!
        // Same instants as for Berlin, only the user's calendar differs.
        let data = Fixtures.sample(.english)
        let buckets = TodayBucketing.buckets(for: data.tasks, now: Fixtures.referenceDate, calendar: tokyo)
        #expect(!buckets.today.contains { $0.id == Fixtures.SampleTask.tokyoCall.id(.english) })
    }

    @Test("Sample data covers the required cases", arguments: FixtureLanguage.allCases)
    func sampleCoverage(language: FixtureLanguage) {
        let data = Fixtures.sample(language)
        #expect(data.tasks.count == Fixtures.SampleTask.allCases.count)
        #expect(Set(data.tasks.map(\.id)).count == data.tasks.count)
        #expect(data.tasks.contains { $0.isInInbox })
        #expect(data.tasks.contains { $0.isCompleted })
        #expect(data.tasks.contains { $0.title.count > 120 })
        #expect(data.projects.contains { $0.name.count > 60 })
        let empty = Fixtures.SampleProject.garden.id(language)
        #expect(data.projects.contains { $0.id == empty })
        #expect(!data.tasks.contains { $0.projectID == empty })
        let projectIDs = Set(data.projects.map(\.id))
        #expect(data.tasks.allSatisfy { $0.projectID == nil || projectIDs.contains($0.projectID!) })
        let taskIDs = Set(data.tasks.map(\.id))
        #expect(data.tasks.contains { $0.parentID != nil })
        #expect(data.tasks.allSatisfy { $0.parentID == nil || taskIDs.contains($0.parentID!) })
        #expect(data.tasks.contains { $0.sectionID != nil })
        #expect(data.projects.contains { $0.parentID != nil })
        #expect(data.tasks.contains { !$0.labelIDs.isEmpty })
        #expect(Set(data.tasks.map(\.priority)).isSuperset(of: [1, 2, 4]))
        #expect(data.tasks.contains { $0.due?.isZoned == true })
        #expect(data.tasks.contains { $0.due != nil && $0.projectID == nil })
        #expect(data.tasks.allSatisfy { $0.id.isWellFormed && (1...4).contains($0.priority) })
    }

    @Test("Sample data fills Upcoming over the next 14 days, with priorities 1–4 and project colours",
          arguments: FixtureLanguage.allCases)
    func sampleUpcoming(language: FixtureLanguage) {
        let data = Fixtures.sample(language)
        let calendar = Fixtures.referenceCalendar
        let today = CalendarDay(Fixtures.referenceDate, in: calendar)
        let days = UpcomingGrouping.days(for: data.tasks, now: Fixtures.referenceDate, calendar: calendar)
        #expect(days.count >= 5)
        #expect(days.allSatisfy { today.days(until: $0.day) >= 1 && today.days(until: $0.day) <= 14 })
        #expect(days.last.map { today.days(until: $0.day) } == 14)
        #expect(days.contains { $0.tasks.count > 1 })
        let upcoming = days.flatMap(\.tasks)
        #expect(upcoming.contains { $0.projectID == nil })
        #expect(upcoming.contains { $0.projectID != nil })
        #expect(upcoming.contains { $0.due?.isZoned == true })
        #expect(Set(upcoming.map(\.priority)) == [1, 2, 3, 4])
        #expect(Set(data.tasks.map(\.priority)) == [1, 2, 3, 4])
        // The New York review (20:00 there) is listed a day later in Berlin.
        let review = Fixtures.SampleTask.newYorkReview.id(language)
        let reviewDay = days.first { $0.tasks.contains { $0.id == review } }?.day
        #expect(reviewDay == today.adding(days: 6))

        for project in Fixtures.SampleProject.allCases {
            let stored = data.projects.first { $0.id == project.id(language) }
            #expect(stored?.color == Fixtures.sampleColor(project))
        }
        #expect(data.projects.contains { $0.color == nil })
        #expect(data.projects.compactMap(\.color).allSatisfy { $0.count == 7 && $0.hasPrefix("#") })
    }

    @Test("Sample data has completed tasks over several days for the Completed list",
          arguments: FixtureLanguage.allCases)
    func sampleCompleted(language: FixtureLanguage) {
        let data = Fixtures.sample(language)
        let calendar = Fixtures.referenceCalendar
        let today = CalendarDay(Fixtures.referenceDate, in: calendar)
        let days = CompletedList.days(CompletedList.tasks(data.tasks, in: .all), calendar: calendar)
        // Day -4 holds only the skipped record, which the list leaves out (issue #83).
        #expect(days.map { today.days(until: $0.day) } == [0, -1, -2, -3, -12])
        let completed = days.flatMap(\.tasks)
        #expect(completed.contains { $0.projectID == nil })
        #expect(completed.contains { $0.isOccurrence && !$0.serverFacts.isSkipped })
        // The sample keeps a skipped record (issue #221), and the Completed list hides it
        // as the web app does (issue #83, owner 2026-12-10).
        #expect(data.tasks.contains { $0.isOccurrence && $0.serverFacts.isSkipped && $0.isCompleted })
        #expect(completed.allSatisfy { !$0.serverFacts.isSkipped })
        // Completed tasks stay out of every open list and count.
        let buckets = TodayBucketing.buckets(for: data.tasks, now: Fixtures.referenceDate, calendar: calendar)
        #expect(Set(buckets.all.map(\.id)).isDisjoint(with: completed.map(\.id)))
        let upcoming = UpcomingGrouping.days(for: data.tasks, now: Fixtures.referenceDate, calendar: calendar)
        #expect(Set(upcoming.flatMap(\.tasks).map(\.id)).isDisjoint(with: completed.map(\.id)))
        let open = data.tasks.filter { !$0.isCompleted }
        let openCounts = OpenTaskCounts.counting(open, now: Fixtures.referenceDate, calendar: calendar)
        let counts = OpenTaskCounts.counting(data.tasks, now: Fixtures.referenceDate, calendar: calendar)
        #expect(counts.inbox == openCounts.inbox)
        #expect(counts.today == openCounts.today)
        #expect(counts.overdue == openCounts.overdue)
        #expect(counts.projects == openCounts.projects)
        #expect(counts.completedProjects == OpenTaskCounts.completedByProject(completed))
        // The day-part and sector tasks (WP-27c, appended before these) are open, so not listed.
        typealias T = Fixtures.SampleTask
        let planned: [T] = [.morningRun, .collectParcel, .clearGarage, .chooseWallpaper, .taxReturn]
        #expect(Set(completed.map(\.id)).isDisjoint(with: planned.map { $0.id(language) }))
    }

    @Test("English and German texts differ, structure matches")
    func languages() {
        let en = Fixtures.sample(.english)
        let de = Fixtures.sample(.german)
        #expect(en.tasks.count == de.tasks.count)
        #expect(zip(en.tasks, de.tasks).allSatisfy { $0.title != $1.title && $0.due == $1.due })
        #expect(de.tasks.contains { $0.title == "Milch kaufen" })
    }

    @Test("Sample data is deterministic")
    func deterministic() {
        #expect(Fixtures.sample(.german) == Fixtures.sample(.german))
        #expect(Fixtures.largeTaskList() == Fixtures.largeTaskList())
    }

    @Test("Large list has 2,000 tasks with a mix of buckets", arguments: FixtureLanguage.allCases)
    func largeList(language: FixtureLanguage) {
        let data = Fixtures.largeTaskList(language: language)
        #expect(data.tasks.count == 2_000)
        #expect(Set(data.tasks.map(\.id)).count == 2_000)
        #expect(data.projects.count == 10)
        let buckets = TodayBucketing.buckets(
            for: data.tasks, now: Fixtures.referenceDate, calendar: Fixtures.referenceCalendar
        )
        #expect(!buckets.overdue.isEmpty)
        #expect(!buckets.today.isEmpty)
        #expect(data.tasks.contains { $0.isInInbox })
        #expect(data.tasks.contains { $0.isCompleted })
        #expect(data.tasks.contains { $0.due == nil })
        #expect(data.tasks.contains { $0.due?.isAllDay == true })
        #expect(data.tasks.contains { $0.due?.isAllDay == false })
        #expect(data.tasks.contains { $0.due?.isZoned == true })
        #expect(data.tasks.allSatisfy { $0.id.isWellFormed })
        #expect(Fixtures.largeTaskList(count: 10).tasks.count == 10)
    }

    @Test("Sample sections and labels: EN and DE, referenced by the tasks, tasks unchanged",
          arguments: FixtureLanguage.allCases)
    func sampleSectionsAndLabels(language: FixtureLanguage) {
        let data = Fixtures.sample(language)
        #expect(data.sections.map(\.id) == Fixtures.SampleSection.allCases.map { $0.id(language) })
        #expect(data.labels.map(\.id) == Fixtures.SampleLabel.allCases.map { $0.id(language) })
        #expect(Fixtures.meetingsSection(language) == Fixtures.SampleSection.meetings.id(language))
        #expect(Fixtures.errandsLabel(language) == Fixtures.SampleLabel.errands.id(language))

        // Every section belongs to a sample project; every referenced section and label exists.
        let projectIDs = Set(data.projects.map(\.id))
        #expect(data.sections.allSatisfy { projectIDs.contains($0.projectID) && !$0.isDeleted && $0.id.isWellFormed })
        let sectionsByID = Dictionary(uniqueKeysWithValues: data.sections.map { ($0.id, $0) })
        #expect(data.tasks.allSatisfy { task in
            task.sectionID.map { sectionsByID[$0]?.projectID == task.projectID } ?? true
        })
        let lookup = LabelLookup(data.labels)
        #expect(data.tasks.allSatisfy { lookup.labels(for: $0).count == Set($0.labelIDs).count })
        #expect(data.labels.allSatisfy { !$0.isDeleted && $0.id.isWellFormed && $0.color?.count == 7 })

        // An empty section and a long section name for layout tests.
        let work = Fixtures.SampleProject.work.id(language)
        let groups = SectionGrouping.groups(
            of: work, tasks: data.tasks.filter { !$0.isCompleted }, sections: data.sections)
        #expect(
            groups.map(\.id)
                == [nil, Fixtures.SampleSection.meetings.id(language), Fixtures.SampleSection.planning.id(language)])
        #expect(groups.last?.tasks.isEmpty == true)
        #expect(data.sections.contains { $0.name.count > 50 })
        #expect(data.labels.contains { $0.name.count > 30 })

        // The large list's label exists too.
        let large = Fixtures.largeTaskList(count: 20, language: language)
        let largeLookup = LabelLookup(large.labels)
        #expect(large.tasks.contains { !largeLookup.labels(for: $0).isEmpty })
    }

    @Test("German section and label names differ from the English ones")
    func sectionAndLabelLanguages() {
        let en = Fixtures.sample(.english)
        let de = Fixtures.sample(.german)
        #expect(zip(en.sections, de.sections).allSatisfy { $0.name != $1.name && $0.position == $1.position })
        #expect(zip(en.labels, de.labels).allSatisfy { $0.name != $1.name && $0.color == $1.color })
        #expect(de.labels.contains { $0.name == "Besorgungen" })
    }

    @Test("Fixtures contain no URLs or hostnames")
    func noHosts() {
        var texts: [String] = []
        for data in [Fixtures.sample(.english), Fixtures.sample(.german)] {
            texts += data.tasks.flatMap { [$0.title, $0.notes ?? ""] }
            texts += data.tasks.flatMap { [$0.location?.name ?? "", $0.location?.address ?? ""] }
            texts += data.projects.map(\.name) + data.sections.map(\.name) + data.labels.map(\.name)
            texts += data.places.flatMap { [$0.name, $0.address ?? ""] }
        }
        #expect(!texts.contains { $0.contains("http") || $0.contains("www.") || $0.contains(".com") })
    }

    // MARK: - Locations (WP-45)

    @Test("Saved locations are invented: placeholder addresses, points near 0,0, EN and DE",
          arguments: FixtureLanguage.allCases)
    func samplePlaces(language: FixtureLanguage) {
        let data = Fixtures.sample(language)
        #expect(data.places.map(\.id) == Fixtures.SamplePlace.allCases.map { $0.id(language) })
        #expect(data.places.allSatisfy { $0.id.isWellFormed && $0.isReadable && !$0.name.isEmpty })
        // No real place: every point lies within about 10 km of 0,0, in the open sea.
        #expect(data.places.compactMap(\.coordinate).allSatisfy { abs($0.latitude) < 0.1 && abs($0.longitude) < 0.1 })
        #expect(data.places.filter(\.isDeleted).map(\.id) == [Fixtures.SamplePlace.oldFlat.id(language)])
        #expect(data.places.contains { $0.coordinate == nil }, "a saved location without a point")
        #expect(data.places.sortedForList() == data.places, "listed in position order")
    }

    @Test("Task locations are valid; linked ones copy their saved location", arguments: FixtureLanguage.allCases)
    func sampleTaskLocations(language: FixtureLanguage) throws {
        let data = Fixtures.sample(language)
        let located = data.tasks.filter { $0.location != nil }
        #expect(located.count == 4)
        #expect(located.allSatisfy { $0.location?.isValidForWriting == true })
        let places = Dictionary(uniqueKeysWithValues: data.places.map { ($0.id, $0) })
        for task in located {
            guard let location = task.location, let placeID = location.placeID else { continue }
            let place = try #require(places[placeID])
            #expect(location == TaskLocation(copying: place))
            #expect(location.resolved(with: places) == location)
        }
        let byID = Dictionary(uniqueKeysWithValues: data.tasks.map { ($0.id, $0) })
        typealias T = Fixtures.SampleTask
        #expect(byID[T.cancelMembership.id(language)]?.location?.placeID == Fixtures.SamplePlace.gym.id(language))
        #expect(byID[T.expenseReport.id(language)]?.location?.placeID == Fixtures.SamplePlace.office.id(language))
        #expect(byID[T.renewPassport.id(language)]?.location?.coordinate == nil, "a name only")
        #expect(byID[T.libraryBooks.id(language)]?.location?.coordinate == Fixtures.libraryCoordinate)
    }

    @Test("Location reminders are valid; armed unless dismissed or without a point", arguments: FixtureLanguage.allCases)
    func sampleReminders(language: FixtureLanguage) throws {
        let data = Fixtures.sample(language)
        typealias R = Fixtures.SampleReminder
        #expect(data.reminders.map(\.id) == R.allCases.map { $0.id(language) })
        #expect(data.reminders.allSatisfy { $0.isValidLocationReminder && $0.id.isWellFormed })
        #expect(Set(data.reminders.compactMap(\.kind)) == [.arrive, .leave])
        let tasks = Dictionary(uniqueKeysWithValues: data.tasks.map { ($0.id, $0) })
        let places = Dictionary(uniqueKeysWithValues: data.places.map { ($0.id, $0) })
        var armed: [ReminderID] = []
        for reminder in data.reminders {
            let task = try #require(tasks[reminder.taskID])
            if reminder.isArmed(task: task, places: places) { armed.append(reminder.id) }
        }
        #expect(armed == [R.gymArrive.id(language), R.libraryLeave.id(language)])
    }

    @Test("German place names and addresses differ from the English ones; points match")
    func placeLanguages() {
        let en = Fixtures.sample(.english)
        let de = Fixtures.sample(.german)
        #expect(zip(en.places, de.places).allSatisfy { $0.name != $1.name && $0.geo == $1.geo })
        #expect(zip(en.places, de.places).allSatisfy { $0.address == nil || $0.address != $1.address })
        let located = { (data: FixtureDataset) in data.tasks.compactMap { $0.location?.name } }
        #expect(zip(located(en), located(de)).allSatisfy { $0 != $1 })
        #expect(zip(en.reminders, de.reminders).allSatisfy { $0.kind == $1.kind && $0.radiusMeters == $1.radiusMeters })
    }

    @Test("Day parts and time sectors (WP-27c): sectors relative to now, in no list but Upcoming by a deadline",
          arguments: FixtureLanguage.allCases)
    func sampleDayPartsAndSectors(language: FixtureLanguage) throws {
        typealias T = Fixtures.SampleTask
        let data = Fixtures.sample(language)
        let calendar = Fixtures.referenceCalendar
        let today = CalendarDay(Fixtures.referenceDate, in: calendar)
        let sample = { (key: T) throws -> TaskItem in try #require(data.tasks.first { $0.id == key.id(language) }) }

        #expect(try sample(.morningRun).dayPart == .morning)
        #expect(try sample(.collectParcel).dayPart == .afternoon)
        // A stored part wins over the 09:00 time.
        #expect(try sample(.collectParcel).placedPartOfDay(calendar: calendar) == .afternoon)
        #expect(try sample(.clearGarage).sector == .week(containing: today))
        #expect(try sample(.chooseWallpaper).sector == .month(containing: today))
        let tax = try #require(try sample(.taxReturn).sector)
        #expect(tax.isCarriedOver(today: today))
        #expect(try sample(.clearGarage).sector?.wireValue == "2026-W11")
        #expect(try sample(.chooseWallpaper).sector?.wireValue == "2026-03")
        #expect(tax.wireValue == "2025-Q4")
        // Only these five carry either field; none is in a project.
        let planned = data.tasks.filter { $0.dayPart != nil || $0.sector != nil }.map(\.id)
        let keys: [T] = [.morningRun, .collectParcel, .clearGarage, .chooseWallpaper, .taxReturn]
        #expect(planned == keys.map { $0.id(language) })
        #expect(try keys.allSatisfy { try sample($0).projectID == nil && !sample($0).isInInbox })
        #expect(try sample(.clearGarage).isInAnytime == false && sample(.chooseWallpaper).isInAnytime == false)

        let buckets = TodayBucketing.buckets(for: data.tasks, now: Fixtures.referenceDate, calendar: calendar)
        #expect(Set(buckets.all.map(\.id)).isDisjoint(with: planned))
        let upcoming = UpcomingGrouping.days(for: data.tasks, now: Fixtures.referenceDate, calendar: calendar)
        let dayOf = { (key: T) in upcoming.first { $0.tasks.contains { $0.id == key.id(language) } }?.day }
        #expect(dayOf(.morningRun) == today.adding(days: 7))
        #expect(dayOf(.collectParcel) == today.adding(days: 10))
        #expect(dayOf(.taxReturn) == today.adding(days: 14))
        #expect(dayOf(.clearGarage) == nil && dayOf(.chooseWallpaper) == nil)
    }

    @Test("The workspace sample puts Work and one Inbox task in Team, the rest in Personal",
          arguments: FixtureLanguage.allCases)
    func workspaceSample(language: FixtureLanguage) {
        let (data, workspaces) = Fixtures.workspaceSample(language)
        let sample = Fixtures.sample(language)
        #expect(workspaces.count == 2 && workspaces.filter(\.isDefault).count == 1)
        let team = workspaces[1].id
        let personal = WorkspaceScope(workspaces: workspaces, projects: data.projects, chosen: nil)
        let teamScope = WorkspaceScope(workspaces: workspaces, projects: data.projects, chosen: team)
        #expect(personal.isPartitioned && personal.current == workspaces[0].id)
        #expect(teamScope.projects(data.projects).map(\.id) == [Fixtures.SampleProject.work.id(language)])
        let open = data.tasks.filter { $0.completedAt == nil }
        let teamInbox = teamScope.tasks(open.filter { $0.projectID == nil && $0.parentID == nil }, parents: [:])
        #expect(teamInbox.map(\.id) == [TaskID("fixture-\(language.rawValue)-plan-offsite")])
        // Nothing of the sample moved but the Work project; one task was appended.
        #expect(data.tasks.count == sample.tasks.count + 1)
        #expect(Set(personal.projects(data.projects).map(\.id)) == Set(sample.projects.map(\.id)).subtracting(
            [Fixtures.SampleProject.work.id(language)]))
    }
}
