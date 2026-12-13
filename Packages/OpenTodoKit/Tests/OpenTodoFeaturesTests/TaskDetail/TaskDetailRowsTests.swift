import Foundation
import Testing
import OpenTodoFeatures
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoRepository

/// The rows of the iPhone task detail (WP-37), on the English sample data at the
/// reference date (Wednesday 11 March 2026, Europe/Berlin).
@Suite("Task detail rows")
struct TaskDetailRowsTests {
    let data = Fixtures.sample(.english)
    let calendar = Fixtures.referenceCalendar
    let today = CalendarDay(year: 2026, month: 3, day: 11)

    private func task(_ key: T) throws -> TaskItem {
        try #require(data.tasks.first { $0.id == key.en })
    }

    private func rows(
        _ task: TaskItem, projectName: String? = nil, sections: [ProjectSection]? = nil, reminders: [Reminder]? = nil
    ) -> TaskDetailRows {
        TaskDetailRows(
            task: task, projectName: projectName, sections: sections ?? data.sections, labels: data.labels,
            places: data.places, reminders: reminders ?? data.reminders, today: today, calendar: calendar)
    }

    // MARK: When

    @Test("When says No Date, Someday, This Evening, the due date or the start day")
    func when() throws {
        #expect(rows(try task(.buyMilk)).when == .noDate)
        #expect(rows(try task(.potteryCourse)).when == .someday)
        #expect(rows(try task(.packGymBag)).when == .thisEvening)
        let longTitle = try task(.longTitle)
        #expect(rows(longTitle).when == .due(try #require(longTitle.due)))
        #expect(rows(try task(.sortReceipts)).when == .starts(today.adding(days: 6)))
        // A start day that has come defers nothing.
        #expect(rows(try task(.summerParty)).when == .noDate)
    }

    @Test("This Evening only for today; an evening task on another day shows its date")
    func eveningOnAnotherDay() throws {
        var task = try task(.packGymBag)
        task.due = .allDay(today.adding(days: 1))
        #expect(rows(task).when == .due(.allDay(today.adding(days: 1))))
    }

    @Test("A zoned due counts on the viewer's day for This Evening")
    func eveningZoned() throws {
        var task = try task(.tokyoCall)  // Tomorrow 06:00 in Tokyo is today 22:00 in Berlin.
        task.evening = true
        #expect(rows(task).when == .thisEvening)
    }

    // MARK: Deadline

    @Test("Deadline: relative names, a passed deadline, none")
    func deadline() throws {
        let todayDeadline = try #require(rows(try task(.returnContract)).deadline)
        #expect(todayDeadline.relativeNameKey == "Today")
        #expect(!todayDeadline.isPassed)

        let passed = try #require(rows(try task(.cancelMembership)).deadline)
        #expect(passed.daysFromToday == -1)
        #expect(passed.relativeNameKey == "Yesterday")
        #expect(passed.isPassed)

        let later = try #require(rows(try task(.printPhotos)).deadline)
        #expect(later.day == today.adding(days: 4))
        #expect(later.relativeNameKey == nil)
        #expect(!later.isPassed)

        var done = try task(.cancelMembership)
        done.completedAt = Fixtures.referenceDate
        #expect(rows(done).deadline?.isPassed == false, "A done task's deadline has not passed for it")

        #expect(rows(try task(.buyMilk)).deadline == nil)
        let tomorrow = TaskDetailDeadline(day: today.adding(days: 1), today: today, isCompleted: false)
        #expect(tomorrow.relativeNameKey == "Tomorrow")
    }

    // MARK: Priority

    @Test("Priority 1 to 3, else No Priority")
    func priority() throws {
        #expect(rows(try task(.renewPassport)).priority == 2)
        #expect(rows(try task(.buyMilk)).priority == TaskItem.defaultPriority)
        var odd = try task(.buyMilk)
        odd.priority = 7
        #expect(rows(odd).priority == TaskItem.defaultPriority)

        #expect(TaskDetailRows.priorityLevels == [1, 2, 3, 4])
        #expect(TaskDetailRows.priorityKey(1) == "Priority %lld")
        #expect(TaskDetailRows.priorityKey(3) == "Priority %lld")
        #expect(TaskDetailRows.priorityKey(4) == "No Priority")
    }

    // MARK: Project and section

    @Test("The project name only with a project")
    func project() throws {
        #expect(rows(try task(.standUpNotes), projectName: "Work").projectName == "Work")
        #expect(rows(try task(.buyMilk), projectName: "Work").projectName == nil)
    }

    @Test("The Section row shows when the project has sections, with the current one")
    func sectionAvailable() throws {
        let section = try #require(rows(try task(.standUpNotes)).section)
        #expect(section.options.map(\.id) == [sectionID(.meetings), sectionID(.planning)])
        #expect(section.current?.id == sectionID(.meetings))

        let noSection = try #require(rows(try task(.onboardingGuide)).section)
        #expect(noSection.current == nil, "Work has sections; this task is in none")

        let home = try #require(rows(try task(.renewPassport)).section)
        #expect(home.options.map(\.id) == [sectionID(.longName)])
    }

    @Test("No Section row without a project, without sections, or for a subtask")
    func sectionHidden() throws {
        #expect(rows(try task(.buyMilk)).section == nil)
        #expect(rows(try task(.labelBoxes)).section == nil, "A subtask follows its parent")
        #expect(rows(try task(.standUpNotes), sections: []).section == nil)
    }

    @Test("Deleted, foreign and unknown sections are not offered and count as No section")
    func sectionFiltering() throws {
        var deleted = try #require(data.sections.first { $0.id == sectionID(.planning) })
        deleted.deletedAt = Fixtures.referenceDate
        let others = data.sections.filter { $0.id != sectionID(.planning) }
        let section = try #require(rows(try task(.standUpNotes), sections: others + [deleted]).section)
        #expect(section.options.map(\.id) == [sectionID(.meetings)])

        var foreign = try task(.onboardingGuide)
        foreign.sectionID = sectionID(.longName)  // A Home section on a Work task.
        #expect(rows(foreign).section?.current == nil)
        foreign.sectionID = "no-such-section"
        #expect(rows(foreign).section?.current == nil)
    }

    // MARK: Labels

    @Test("Labels: the task's labels that exist, unknown ones left out")
    func labels() throws {
        #expect(rows(try task(.buyMilk)).labels.map(\.name) == ["Errands"])
        #expect(rows(try task(.callPlumber)).labels.isEmpty)
        var milk = try task(.buyMilk)
        milk.labelIDs.append("no-such-label")
        #expect(rows(milk).labels.map(\.name) == ["Errands"])
    }

    // MARK: Reminders

    @Test("A location reminder on a location with a point is armed")
    func armed() throws {
        let gym = try #require(rows(try task(.cancelMembership)).reminders.location.first)
        #expect(gym.direction == .arrive)
        #expect(gym.state == .armed)
        #expect(gym.placeName == "Gym", "A linked saved location shows its name")
        #expect(gym.radiusMeters == Reminder.defaultRadius)
        #expect(gym.titleKey == "When I arrive at %@")
        #expect(gym.stateKey == "Armed")

        let library = try #require(rows(try task(.libraryBooks)).reminders.location.first)
        #expect(library.direction == .leave)
        #expect(library.state == .armed)
        #expect(library.placeName == "Library")
        #expect(library.titleKey == "When I leave %@")
    }

    @Test("A dismissed reminder says so")
    func dismissed() throws {
        let office = try #require(rows(try task(.expenseReport)).reminders.location.first)
        #expect(office.state == .dismissed)
        #expect(office.stateKey == "Dismissed")
    }

    @Test("Not armed: no point, no location, the task is done, not valid")
    func notArmed() throws {
        let passport = try task(.renewPassport)  // "Town hall": a name without a point.
        let noPoint = reminder(on: passport)
        #expect(rows(passport, reminders: [noPoint]).reminders.location.first?.state == .noPoint)
        #expect(
            rows(passport, reminders: [noPoint]).reminders.location.first?.stateKey
                == "Not armed: the location has no point on the map")

        let milk = try task(.buyMilk)
        let noLocation = try #require(rows(milk, reminders: [reminder(on: milk)]).reminders.location.first)
        #expect(noLocation.state == .noLocation)
        #expect(noLocation.placeName == nil)
        #expect(noLocation.titleKey == "When I arrive")

        var done = try task(.cancelMembership)
        done.completedAt = Fixtures.referenceDate
        #expect(rows(done).reminders.location.first?.state == .taskDone)

        let gym = try task(.cancelMembership)
        var tooWide = reminder(on: gym)
        tooWide.radiusMeters = 9_000
        #expect(rows(gym, reminders: [tooWide]).reminders.location.first?.state == .invalid)
    }

    @Test("An encrypted location has no name and no point")
    func encryptedLocation() throws {
        var task = try task(.libraryBooks)
        task.location = .encrypted("enc:v1:sealed")
        let line = try #require(rows(task).reminders.location.first)
        #expect(line.placeName == nil)
        #expect(line.state == .noPoint)
    }

    @Test("Other kinds are counted, deleted reminders and other tasks' ignored")
    func otherKindsAndDeleted() throws {
        let milk = try task(.buyMilk)
        var deleted = reminder(on: milk)
        deleted.deletedAt = Fixtures.referenceDate
        let timed = Reminder(id: "timed", taskID: milk.id, kind: .relative, offsetMinutes: -30)
        let unknown = Reminder(id: "unknown", taskID: milk.id, kind: .other("geofence-v2"))
        let elsewhere = Reminder(id: "elsewhere", taskID: "other-task", kind: .absolute)
        let summary = rows(milk, reminders: [deleted, timed, unknown, elsewhere]).reminders
        #expect(summary.location.isEmpty)
        #expect(summary.otherCount == 2)
        #expect(!summary.isEmpty)
        #expect(rows(milk, reminders: []).reminders.isEmpty)
    }

    // MARK: Strings

    @Test("Every key the rows produce is a catalog key")
    func keysAreListed() throws {
        let keys = Set(TaskDetailRows.localizationKeys)
        for level in TaskDetailRows.priorityLevels {
            #expect(keys.contains(TaskDetailRows.priorityKey(level)))
        }
        for offset in -1...1 {
            let deadline = TaskDetailDeadline(day: today.adding(days: offset), today: today, isCompleted: false)
            let key = try #require(deadline.relativeNameKey)
            #expect(keys.contains(key))
        }
        let states: [TaskDetailLocationReminder.State] = [
            .armed, .dismissed, .taskDone, .noLocation, .noPoint, .invalid,
        ]
        let gym = try task(.cancelMembership)
        let milk = try task(.buyMilk)
        for (task, kind) in [(gym, ReminderKind.arrive), (gym, .leave), (milk, .arrive), (milk, .leave)] {
            var reminder = reminder(on: task)
            reminder.kind = kind
            let line = TaskDetailLocationReminder(reminder, task: task, places: [:])
            #expect(keys.contains(line.titleKey), "\(line.titleKey)")
            for state in states {
                var copy = line
                copy.state = state
                #expect(keys.contains(copy.stateKey), "\(copy.stateKey)")
            }
        }
    }

    private func reminder(on task: TaskItem) -> Reminder {
        Reminder(
            id: ReminderID("test-\(task.id.rawValue)"), taskID: task.id, kind: .arrive,
            radiusMeters: Reminder.defaultRadius, createdAt: Fixtures.referenceDate)
    }
}

/// The ID of a sample section in English.
func sectionID(_ section: Fixtures.SampleSection) -> SectionID {
    section.id(.english)
}

/// The English sample dataset with everything the detail shows next to the tasks:
/// sections, labels, saved locations and reminders.
func makeDetailRepository() -> FixtureRepository {
    let data = Fixtures.sample(.english)
    return FixtureRepository(
        projects: data.projects, tasks: data.tasks, sections: data.sections, labels: data.labels,
        places: data.places, reminders: data.reminders, calendar: Fixtures.referenceCalendar,
        now: { Fixtures.referenceDate })
}
