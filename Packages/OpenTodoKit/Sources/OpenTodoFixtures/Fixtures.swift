import Foundation
import OpenTodoModel

/// The language of fixture texts.
public enum FixtureLanguage: String, Hashable, Sendable, CaseIterable {
    case english = "en"
    case german = "de"
}

/// Projects, tasks, sections and labels for previews, snapshot tests and the prototype.
public struct FixtureDataset: Hashable, Sendable {
    public var projects: [Project]
    public var tasks: [TaskItem]
    /// The projects' sections (WP-27).
    public var sections: [ProjectSection]
    /// The labels the tasks refer to, and more (WP-27).
    public var labels: [TaskLabel]
    /// Saved locations, a deleted one included (WP-45).
    public var places: [Place]
    /// Reminders of the tasks, a dismissed one included (WP-45).
    public var reminders: [Reminder]

    public init(
        projects: [Project], tasks: [TaskItem], sections: [ProjectSection] = [], labels: [TaskLabel] = [],
        places: [Place] = [], reminders: [Reminder] = []
    ) {
        self.projects = projects
        self.tasks = tasks
        self.sections = sections
        self.labels = labels
        self.places = places
        self.reminders = reminders
    }
}

/// Invented sample data in English and German. Only the in-app demo includes public blog links.
///
/// Everything is deterministic: the same `now` and `calendar` always give the same
/// data. Due dates are relative to `now`, so Today and Overdue are populated whenever
/// the fixtures are used. Pass the reference values for stable tests and snapshots.
public enum Fixtures {
    /// A fixed "now" for tests and snapshots: Wednesday 11 March 2026, 10:00 UTC
    /// (11:00 in Berlin).
    public static let referenceDate = Date(timeIntervalSince1970: 1_773_223_200)

    /// A Gregorian calendar in Europe/Berlin, for tests and snapshots.
    public static var referenceCalendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Berlin") ?? TimeZone(secondsFromGMT: 3600)!
        return calendar
    }

    /// Stable task IDs of the sample dataset, shared by both languages' structure.
    /// IDs are `fixture-<language>-<name>`, for example `fixture-de-buy-milk`.
    public enum SampleTask: String, CaseIterable, Sendable {
        /// Inbox (no project, no due date), with a label.
        case buyMilk = "buy-milk"
        /// No project, all-day, due today: in Today, not in the Inbox.
        case callPlumber = "call-plumber"
        /// Project Home, very long title, floating due today at 18:00.
        case longTitle = "long-title"
        /// Project Home, subtask of `longTitle`, no due date.
        case labelBoxes = "label-boxes"
        /// Project Home, all-day, overdue by three days, priority 2.
        case renewPassport = "renew-passport"
        /// Project Work, floating, overdue since yesterday 17:00, priority 1.
        case expenseReport = "expense-report"
        /// Project Work, all-day, due tomorrow (upcoming, not in Today).
        case prepareSlides = "prepare-slides"
        /// Project Home, due today but completed (not in Today).
        case waterPlants = "water-plants"
        /// Project Work, no due date.
        case onboardingGuide = "onboarding-guide"
        /// Inbox, with multi-line notes, no due date.
        case weekendIdeas = "weekend-ideas"
        /// No project, all-day, overdue by a week: in Overdue, not in the Inbox.
        case electricityBill = "electricity-bill"
        /// Project Work, section Meetings, floating due today at 08:00 (already past,
        /// still Today).
        case standUpNotes = "stand-up-notes"
        /// Project Work, section Meetings, zoned due tomorrow 06:00 in Asia/Tokyo,
        /// which is today 22:00 in Berlin: Today for a Berlin user, upcoming for a
        /// Tokyo user.
        case tokyoCall = "tokyo-call"

        // Upcoming (WP-26): the next 14 days, priorities 1–4, with and without a project.

        /// No project, all-day, in two days, priority 3.
        case bookTable = "book-table"
        /// No project, floating in three days at 09:30, priority 2.
        case dentist = "dentist"
        /// Project Work, all-day in three days, priority 1 (before `dentist` that day).
        case teamOffsite = "team-offsite"
        /// Project Work, section Meetings, zoned in five days at 20:00 in
        /// America/New_York, which is 01:00 in Berlin the day after: in Berlin it is
        /// listed six days ahead.
        case newYorkReview = "new-york-review"
        /// No project, floating in seven days at 18:00, no priority.
        case libraryBooks = "library-books"
        /// Project Work, all-day in ten days, priority 3.
        case quarterPlan = "quarter-plan"
        /// No project, all-day in fourteen days, priority 2.
        case carInsurance = "car-insurance"

        // Planning fields (WP-27b): This Evening, deadlines, start dates and Someday.

        /// Project Home, all-day today, This Evening.
        case packGymBag = "pack-gym-bag"
        /// No project, all-day today, This Evening: in Today's evening group, not the Inbox.
        case callParents = "call-parents"
        /// Project Work, no due date, deadline today: the deadline brings it into Today.
        case returnContract = "return-contract"
        /// Project Home, due in two days, deadline yesterday: a passed deadline not planned
        /// for today puts it in Overdue.
        case cancelMembership = "cancel-membership"
        /// No project, no due date, deadline in four days: in Upcoming on its deadline day,
        /// and still in the Inbox (a deadline alone does not take a task out).
        case printPhotos = "print-photos"
        /// No project, parked in Someday: in neither the Inbox, Today nor Upcoming.
        case potteryCourse = "pottery-course"
        /// Project Home, start date in five days, no due date: deferred, so in neither
        /// Today nor Upcoming (it has a project).
        case paintShed = "paint-shed"
        /// No project, start date in six days, no due date: deferred, listed in Upcoming on
        /// its start day, not in the Inbox.
        case sortReceipts = "sort-receipts"
        /// Project Work, start date two days ago, no due date: started, in Today.
        case summerParty = "summer-party"

        // Day parts and time sectors (WP-27c). None has a project and none is in Today, so
        // no earlier list, count or screen changes; Today's day-part grouping is shown with
        // the timed tasks above (``TodayBuckets/groupedByDayPart(calendar:)``).

        /// No project, all-day in seven days, day part Morning: in Upcoming, not the Inbox.
        case morningRun = "morning-run"
        /// No project, floating in ten days at 09:00 with the day part Afternoon (a task
        /// that holds both, as one written by the API may): the stored part wins over the
        /// time when Today places it.
        case collectParcel = "collect-parcel"
        /// No project, no due date, time sector of the current ISO week: planned, so in
        /// neither the Inbox nor Anytime, and not in Today or Upcoming.
        case clearGarage = "clear-garage"
        /// No project, no due date, time sector of the current month: planned like
        /// `clearGarage`.
        case chooseWallpaper = "choose-wallpaper"
        /// No project, no due date, time sector of the previous quarter (carried over,
        /// never overdue), deadline in fourteen days: listed in Upcoming on its deadline day,
        /// not in the Inbox.
        case taxReturn = "tax-return"

        // The Completed list (issue #89): completed tasks over several days.

        /// Project Work, due yesterday, completed yesterday at 16:00.
        case bookFlights = "book-flights"
        /// No project, no due date, completed two days ago at 19:00.
        case fixBikeLight = "fix-bike-light"
        /// Project Work, a done occurrence record of a repeating series (the series is not
        /// in the sample), completed three days ago at 17:00: it can be reopened.
        case weeklyReview = "weekly-review"
        /// Project Home, a skipped occurrence record of a repeating series, skipped four
        /// days ago at 07:00: listed as completed, and it can be reopened (issue #221).
        case waterVegetables = "water-vegetables"
        /// Project Home, no due date, completed twelve days ago at 11:00 (an earlier date
        /// than the last week).
        case cleanGutters = "clean-gutters"

        public func id(_ language: FixtureLanguage) -> TaskID {
            TaskID("fixture-\(language.rawValue)-\(rawValue)")
        }
    }

    /// Stable project IDs of the sample dataset.
    public enum SampleProject: String, CaseIterable, Sendable {
        case home
        case work
        /// A project without tasks.
        case garden
        /// A sub-project of `home` with a very long name and no tasks.
        case longName = "long-name"

        public func id(_ language: FixtureLanguage) -> ProjectID {
            ProjectID("fixture-\(language.rawValue)-project-\(rawValue)")
        }
    }

    /// The section of the Work project that holds meetings.
    public static func meetingsSection(_ language: FixtureLanguage) -> SectionID {
        SampleSection.meetings.id(language)
    }

    /// The label on `buyMilk`.
    public static func errandsLabel(_ language: FixtureLanguage) -> LabelID {
        SampleLabel.errands.id(language)
    }

    /// Stable section IDs of the sample dataset (WP-27): `fixture-<language>-section-<name>`.
    public enum SampleSection: String, CaseIterable, Sendable {
        /// Work, first section: holds `standUpNotes`, `tokyoCall` and `newYorkReview`.
        case meetings
        /// Work, second section, without tasks.
        case planning
        /// Home, a section with a very long name and no tasks.
        case longName = "long-name"

        public func id(_ language: FixtureLanguage) -> SectionID {
            SectionID("fixture-\(language.rawValue)-section-\(rawValue)")
        }

        /// The project the section belongs to.
        public var project: SampleProject {
            switch self {
            case .meetings, .planning: .work
            case .longName: .home
            }
        }
    }

    /// Stable label IDs of the sample dataset (WP-27): `fixture-<language>-label-<name>`.
    public enum SampleLabel: String, CaseIterable, Sendable {
        /// On `buyMilk`.
        case errands
        /// Not on any task.
        case phone
        /// Not on any task; a very long name.
        case waiting

        public func id(_ language: FixtureLanguage) -> LabelID {
            LabelID("fixture-\(language.rawValue)-label-\(rawValue)")
        }
    }

    /// Stable saved-location IDs of the sample dataset (WP-45):
    /// `fixture-<language>-place-<name>`. Every place is invented: the addresses are
    /// placeholders and the points lie in the open sea near 0° N 0° E, far from any home.
    public enum SamplePlace: String, CaseIterable, Sendable {
        /// Address and point; no task links it.
        case postOffice = "post-office"
        /// Address and point; linked by `cancelMembership`, which has an arrive reminder.
        case gym
        /// Address only, no point; linked by `expenseReport`.
        case office
        /// Deleted: hidden from the list.
        case oldFlat = "old-flat"

        public func id(_ language: FixtureLanguage) -> PlaceID {
            PlaceID("fixture-\(language.rawValue)-place-\(rawValue)")
        }

        /// The invented point, if the place has one.
        public var coordinate: Coordinate? {
            switch self {
            case .postOffice: Coordinate(latitude: 0.0101, longitude: 0.0202)
            case .gym: Coordinate(latitude: 0.0303, longitude: 0.0404)
            case .office: nil
            case .oldFlat: Coordinate(latitude: 0.0707, longitude: 0.0808)
            }
        }
    }

    /// Stable reminder IDs of the sample dataset (WP-45): `fixture-<language>-reminder-<name>`.
    public enum SampleReminder: String, CaseIterable, Sendable {
        /// `arrive`, 150 m (the preset), on `cancelMembership` (linked to the gym): armed.
        case gymArrive = "gym-arrive"
        /// `leave`, 300 m, on `libraryBooks` (a typed location with a point): armed.
        case libraryLeave = "library-leave"
        /// `arrive`, 100 m, on `expenseReport`, dismissed (and its office has no point).
        case officeArrive = "office-arrive"

        public func id(_ language: FixtureLanguage) -> ReminderID {
            ReminderID("fixture-\(language.rawValue)-reminder-\(rawValue)")
        }
    }

    /// The invented point of `libraryBooks`' typed location (open sea near 0° N 0° E).
    public static let libraryCoordinate = Coordinate(latitude: 0.0505, longitude: 0.0606)

    /// What the server's place search finds in the prototype, the UI tests and the
    /// snapshot tests (issue #93), for `FixtureRepository.setPlaceSearchCatalog(_:)`. All
    /// invented: placeholder addresses, points in the open sea near 0° N 0° E.
    public static func placeSearchCatalog(_ language: FixtureLanguage) -> [PlaceSearchResult] {
        let entries: [(String, String, Double, Double)] =
            switch language {
            case .english: [
                ("Post office", "1 Example Street, Sampletown", 0.0101, 0.0202),
                ("Post office Market Square", "3 Market Square, Sampletown", 0.0111, 0.0222),
                ("Parcel locker", "12 Example Street, Sampletown", 0.0121, 0.0242),
                ("Hardware store", "20 Sample Road, Sampletown", 0.0131, 0.0262),
                ("Garden centre", "8 Placeholder Avenue, Sampletown", 0.0141, 0.0282),
            ]
            case .german: [
                ("Post", "Beispielstraße 1, 12345 Musterstadt", 0.0101, 0.0202),
                ("Post am Marktplatz", "Marktplatz 3, 12345 Musterstadt", 0.0111, 0.0222),
                ("Paketstation", "Beispielstraße 12, 12345 Musterstadt", 0.0121, 0.0242),
                ("Baumarkt", "Musterweg 20, 12345 Musterstadt", 0.0131, 0.0262),
                ("Gärtnerei", "Platzhalterallee 8, 12345 Musterstadt", 0.0141, 0.0282),
            ]
            }
        return entries.map { name, address, lat, lon in
            PlaceSearchResult(name: name, address: address, coordinate: Coordinate(latitude: lat, longitude: lon))
        }
    }

    /// Invented label colours of the sample dataset, as `#rrggbb` (the form of the
    /// schema's example; the server's format for label colours is not specified).
    public static func sampleColor(_ label: SampleLabel) -> String {
        switch label {
        case .errands: "#f59e0b"
        case .phone: "#7048e8"
        case .waiting: "#868e96"
        }
    }

    /// Invented project colours of the sample dataset, as `#rrggbb` (the form sections
    /// document; the server's format for project colours is unknown, see
    /// ``Project/color``). The nested project has none.
    public static func sampleColor(_ project: SampleProject) -> String? {
        switch project {
        case .home: "#e8590c"
        case .work: "#1c7ed6"
        case .garden: "#2f9e44"
        case .longName: nil
        }
    }

    /// The sample dataset: a handful of projects (one empty, one nested; colours from
    /// ``sampleColor(_:)``) and tasks covering the Inbox, overdue, due today (all-day,
    /// floating timed, a time already past, a zoned due in another zone), upcoming over
    /// the next 14 days, completed, a subtask, a section, priorities 1 to 4, a label and
    /// long titles. See ``SampleTask`` for each task. Sections (``SampleSection``: Work has
    /// a section with tasks and an empty one, Home an empty one with a long name) and
    /// labels (``SampleLabel``) were appended in WP-27 without changing any task. Tasks with
    /// the planning fields (This Evening, deadlines, start dates, Someday) were appended in
    /// WP-27b, again without changing an earlier task. Saved locations (``SamplePlace``),
    /// task locations on four existing tasks and location reminders (``SampleReminder``)
    /// were added in WP-45; no task's list, order or plan changed. Tasks with a day part or a
    /// time sector were appended in WP-27c, again without changing an earlier task, a
    /// project count or Today; sectors are worked out from `now` (this week, this month,
    /// the previous quarter). Completed tasks over the last two weeks (yesterday, two, three,
    /// four and twelve days ago; a done and a skipped occurrence record among them) were
    /// appended after them for the Completed list (issue #89); no open list changed.
    public static func sample(
        _ language: FixtureLanguage = .english,
        now: Date = referenceDate,
        calendar: Calendar = referenceCalendar
    ) -> FixtureDataset {
        let text = SampleText(language)
        let builder = DateBuilder(now: now, calendar: calendar)
        let today = builder.today
        let home = SampleProject.home.id(language)
        let work = SampleProject.work.id(language)
        let meetings = meetingsSection(language)

        let projects = [
            Project(id: home, name: text.home, position: 1_000, color: sampleColor(.home)),
            Project(id: work, name: text.work, position: 2_000, color: sampleColor(.work)),
            Project(id: SampleProject.garden.id(language), name: text.garden, position: 3_000,
                    color: sampleColor(.garden)),
            Project(id: SampleProject.longName.id(language), name: text.longProjectName,
                    position: 1_000, parentID: home, color: sampleColor(.longName)),
        ]

        func task(
            _ key: SampleTask,
            _ title: String,
            project: ProjectID? = nil,
            section: SectionID? = nil,
            parent: SampleTask? = nil,
            due: Due? = nil,
            priority: Int = TaskItem.defaultPriority,
            labels: [LabelID] = [],
            notes: String? = nil,
            completedAt: Date? = nil,
            deadline: CalendarDay? = nil,
            start: StartValue? = nil,
            evening: Bool = false,
            serverFacts: TaskServerFacts = .none,
            dayPart: DayPart? = nil,
            sector: TimeSector? = nil,
            order: Int
        ) -> TaskItem {
            TaskItem(
                id: key.id(language),
                title: title,
                notes: notes,
                due: due,
                priority: priority,
                deadline: deadline,
                start: start,
                evening: evening,
                dayPart: dayPart,
                sector: sector,
                labelIDs: labels,
                completedAt: completedAt,
                projectID: project,
                sectionID: section,
                parentID: parent?.id(language),
                createdAt: builder.date(dayOffset: -30 + order, hour: 9),
                position: Double(order * 1_000),
                serverFacts: serverFacts
            )
        }

        let tokyo = TimeZone(identifier: "Asia/Tokyo") ?? TimeZone(secondsFromGMT: 9 * 3_600)!
        let newYork = TimeZone(identifier: "America/New_York") ?? TimeZone(secondsFromGMT: -5 * 3_600)!

        var tasks = [
            task(.buyMilk, text.buyMilk, labels: [errandsLabel(language)], order: 1),
            task(.callPlumber, text.callPlumber, due: .allDay(today), order: 2),
            task(.longTitle, text.longTitle, project: home, due: .floating(today, hour: 18), order: 3),
            task(.labelBoxes, text.labelBoxes, project: home, parent: .longTitle, order: 4),
            task(.renewPassport, text.renewPassport, project: home,
                 due: .allDay(today.adding(days: -3)), priority: 2, order: 5),
            task(.expenseReport, text.expenseReport, project: work,
                 due: .floating(today.adding(days: -1), hour: 17), priority: 1, order: 6),
            task(.prepareSlides, text.prepareSlides, project: work,
                 due: .allDay(today.adding(days: 1)), order: 7),
            task(.waterPlants, text.waterPlants, project: home,
                 due: .allDay(today), completedAt: builder.date(dayOffset: 0, hour: 8), order: 8),
            task(.onboardingGuide, text.onboardingGuide, project: work, order: 9),
            task(.weekendIdeas, text.weekendIdeas, notes: text.weekendNotes, order: 10),
            task(.electricityBill, text.electricityBill, due: .allDay(today.adding(days: -7)), order: 11),
            task(.standUpNotes, text.standUpNotes, project: work, section: meetings,
                 due: .floating(today, hour: 8), order: 12),
            task(.tokyoCall, text.tokyoCall, project: work, section: meetings,
                 due: .zoned(today.adding(days: 1), hour: 6, timeZone: tokyo), order: 13),
            // Upcoming (appended in WP-26; earlier tasks unchanged).
            task(.bookTable, text.bookTable, due: .allDay(today.adding(days: 2)), priority: 3, order: 14),
            task(.dentist, text.dentist, due: .floating(today.adding(days: 3), hour: 9, minute: 30),
                 priority: 2, order: 15),
            task(.teamOffsite, text.teamOffsite, project: work, due: .allDay(today.adding(days: 3)),
                 priority: 1, order: 16),
            task(.newYorkReview, text.newYorkReview, project: work, section: meetings,
                 due: .zoned(today.adding(days: 5), hour: 20, timeZone: newYork), order: 17),
            task(.libraryBooks, text.libraryBooks, due: .floating(today.adding(days: 7), hour: 18), order: 18),
            task(.quarterPlan, text.quarterPlan, project: work, due: .allDay(today.adding(days: 10)),
                 priority: 3, order: 19),
            task(.carInsurance, text.carInsurance, due: .allDay(today.adding(days: 14)), priority: 2, order: 20),
            // Planning fields (appended in WP-27b; earlier tasks unchanged).
            task(.packGymBag, text.packGymBag, project: home, due: .allDay(today), evening: true, order: 21),
            task(.callParents, text.callParents, due: .allDay(today), evening: true, order: 22),
            task(.returnContract, text.returnContract, project: work, priority: 2, deadline: today, order: 23),
            task(.cancelMembership, text.cancelMembership, project: home, due: .allDay(today.adding(days: 2)),
                 deadline: today.adding(days: -1), order: 24),
            task(.printPhotos, text.printPhotos, deadline: today.adding(days: 4), order: 25),
            task(.potteryCourse, text.potteryCourse, start: .someday, order: 26),
            task(.paintShed, text.paintShed, project: home, start: .date(today.adding(days: 5)), order: 27),
            task(.sortReceipts, text.sortReceipts, start: .date(today.adding(days: 6)), order: 28),
            task(.summerParty, text.summerParty, project: work, start: .date(today.adding(days: -2)), order: 29),
            // Day parts and time sectors (appended in WP-27c; earlier tasks unchanged).
            task(.morningRun, text.morningRun, due: .allDay(today.adding(days: 7)), dayPart: .morning, order: 30),
            task(.collectParcel, text.collectParcel, due: .floating(today.adding(days: 10), hour: 9),
                 dayPart: .afternoon, order: 31),
            task(.clearGarage, text.clearGarage, sector: .week(containing: today), order: 32),
            task(.chooseWallpaper, text.chooseWallpaper, sector: .month(containing: today), order: 33),
            task(.taxReturn, text.taxReturn, deadline: today.adding(days: 14),
                 sector: .quarter(containing: TimeSector.Period.containing(today, kind: .quarter).firstDay.adding(days: -1)),
                 order: 34),
            // The Completed list (appended in issue #89; earlier tasks unchanged).
            task(.bookFlights, text.bookFlights, project: work, due: .allDay(today.adding(days: -1)),
                 completedAt: builder.date(dayOffset: -1, hour: 16), order: 35),
            task(.fixBikeLight, text.fixBikeLight, completedAt: builder.date(dayOffset: -2, hour: 19), order: 36),
            task(.weeklyReview, text.weeklyReview, project: work, due: .allDay(today.adding(days: -3)),
                 completedAt: builder.date(dayOffset: -3, hour: 17),
                 serverFacts: TaskServerFacts(
                    seriesID: TaskID("fixture-\(language.rawValue)-weekly-review-series"),
                    occurrenceDate: today.adding(days: -3)),
                 order: 37),
            task(.waterVegetables, text.waterVegetables, project: home,
                 due: .allDay(today.adding(days: -4)),
                 completedAt: builder.date(dayOffset: -4, hour: 7),
                 serverFacts: TaskServerFacts(
                    seriesID: TaskID("fixture-\(language.rawValue)-water-vegetables-series"),
                    occurrenceDate: today.adding(days: -4), isSkipped: true),
                 order: 38),
            task(.cleanGutters, text.cleanGutters, project: home,
                 completedAt: builder.date(dayOffset: -12, hour: 11), order: 39),
        ]
        // Sections and labels (appended in WP-27; the tasks above are unchanged).
        let sections = SampleSection.allCases.enumerated().map { index, section in
            ProjectSection(
                id: section.id(language), name: text.sectionName(section), projectID: section.project.id(language),
                position: Double((index + 1) * 1_000))
        }
        let labels = SampleLabel.allCases.enumerated().map { index, label in
            TaskLabel(
                id: label.id(language), name: text.labelName(label), color: sampleColor(label),
                position: Double((index + 1) * 1_000))
        }
        // Saved locations, task locations and location reminders (WP-45; lists unchanged).
        let places = SamplePlace.allCases.enumerated().map { index, place in
            Place(
                id: place.id(language), name: text.placeName(place), address: text.placeAddress(place),
                geo: place.coordinate.map(PlaceGeo.coordinate), position: Double((index + 1) * 1_000),
                createdAt: builder.date(dayOffset: -40 + index, hour: 12),
                deletedAt: place == .oldFlat ? builder.date(dayOffset: -2, hour: 12) : nil)
        }
        func place(_ key: SamplePlace) -> Place? { places.first { $0.id == key.id(language) } }
        let locations: [SampleTask: TaskLocation?] = [
            .renewPassport: TaskLocation(name: text.townHall),
            .cancelMembership: place(.gym).flatMap { TaskLocation(copying: $0) },
            .libraryBooks: TaskLocation(name: text.library, coordinate: libraryCoordinate),
            .expenseReport: place(.office).flatMap { TaskLocation(copying: $0) },
        ]
        for index in tasks.indices {
            if let key = SampleTask.allCases.first(where: { $0.id(language) == tasks[index].id }),
                let location = locations[key]
            {
                tasks[index].location = location
            }
        }
        let reminders = [
            Reminder(
                id: SampleReminder.gymArrive.id(language), taskID: SampleTask.cancelMembership.id(language),
                kind: .arrive, radiusMeters: Reminder.defaultRadius, createdAt: builder.date(dayOffset: -3, hour: 10)),
            Reminder(
                id: SampleReminder.libraryLeave.id(language), taskID: SampleTask.libraryBooks.id(language),
                kind: .leave, radiusMeters: 300, createdAt: builder.date(dayOffset: -2, hour: 10)),
            Reminder(
                id: SampleReminder.officeArrive.id(language), taskID: SampleTask.expenseReport.id(language),
                kind: .arrive, radiusMeters: 100, dismissedAt: builder.date(dayOffset: -1, hour: 18),
                createdAt: builder.date(dayOffset: -5, hour: 10)),
        ]
        return FixtureDataset(
            projects: projects, tasks: tasks, sections: sections, labels: labels, places: places,
            reminders: reminders)
    }

    /// A weekly repeating series due today, all day, with no project (issue #221): "Take
    /// out the bins" (German: "Mülltonnen rausstellen"), ID `fixture-<language>-take-out-bins`.
    /// Not part of ``sample(_:now:calendar:)``, so no count or list there changes; the
    /// `repeating` fixture scenario adds it. `occurrenceDates` are the next 52 weekly dates,
    /// which `FixtureRepository.setOccurrenceDates(_:of:)` takes in place of the server's
    /// planning (the fixtures never read the rule).
    public static func repeatingSeries(
        _ language: FixtureLanguage = .english,
        now: Date = referenceDate,
        calendar: Calendar = referenceCalendar
    ) -> (task: TaskItem, occurrenceDates: [CalendarDay]) {
        let builder = DateBuilder(now: now, calendar: calendar)
        let title = language == .german ? "Mülltonnen rausstellen" : "Take out the bins"
        let task = TaskItem(
            id: TaskID("fixture-\(language.rawValue)-take-out-bins"),
            title: title,
            due: .allDay(builder.today),
            createdAt: builder.date(dayOffset: -30, hour: 9),
            position: 50_000,
            serverFacts: TaskServerFacts(recurrence: "every week"))
        return (task, (1...52).map { builder.today.adding(days: 7 * $0) })
    }

    /// The account ID the sample comments treat as the signed-in account's (issue #159):
    /// invented, as every ID here.
    public static let sampleAccountID = "fixture-account-me"
    /// The invented account ID of the other member in the sample comments.
    public static let sampleTeammateID = "fixture-account-teammate"

    /// Comments on the expense report (issue #159), for previews and snapshots: a
    /// teammate's question with the user's reply, a deleted comment whose thread lives on
    /// through a reply, and the user's own edited comment. Not part of
    /// ``sample(_:now:calendar:)``. IDs `fixture-<language>-comment-<n>`; no real names.
    public static func sampleComments(
        _ language: FixtureLanguage = .english, now: Date = referenceDate, calendar: Calendar = referenceCalendar
    ) -> [TaskComment] {
        let builder = DateBuilder(now: now, calendar: calendar)
        let task = SampleTask.expenseReport.id(language)
        func id(_ number: Int) -> CommentID { CommentID("fixture-\(language.rawValue)-comment-\(number)") }
        let german = language == .german
        return [
            TaskComment(
                id: id(1), taskID: task, authorID: sampleTeammateID,
                body: german
                    ? "Brauchst du noch die Belege vom **März**?" : "Do you still need the receipts from **March**?",
                createdAt: builder.date(dayOffset: -1, hour: 16)),
            TaskComment(
                id: id(2), taskID: task, authorID: sampleAccountID, parentID: id(1),
                body: german ? "Ja, bitte bis Freitag." : "Yes, please, by Friday.",
                createdAt: builder.date(dayOffset: -1, hour: 17)),
            TaskComment(
                id: id(3), taskID: task, authorID: sampleTeammateID, body: "",
                createdAt: builder.date(dayOffset: 0, hour: 9), deletedAt: builder.date(dayOffset: 0, hour: 9)),
            TaskComment(
                id: id(4), taskID: task, authorID: sampleTeammateID, parentID: id(3),
                body: german ? "Hat sich erledigt, ich habe sie gefunden." : "Never mind, I found them.",
                createdAt: builder.date(dayOffset: 0, hour: 10)),
            TaskComment(
                id: id(5), taskID: task, authorID: sampleAccountID,
                body: german ? "Ich reiche alles heute ein." : "I'll submit everything today.",
                createdAt: builder.date(dayOffset: 0, hour: 10), editedAt: builder.date(dayOffset: 0, hour: 10)),
        ]
    }

    /// The sample dataset in two workspaces (issue #196): "Personal", the default, and
    /// "Team" (German: "Team"), ID `fixture-<language>-workspace-team`, which holds the Work
    /// project with its tasks and one Inbox task of its own, "Plan the offsite" (German:
    /// "Offsite planen"), ID `fixture-<language>-plan-offsite`. Everything else stays in
    /// Personal. Not part of ``sample(_:now:calendar:)``; the `workspaces` fixture scenario
    /// uses it, so the switcher shows.
    public static func workspaceSample(
        _ language: FixtureLanguage = .english,
        now: Date = referenceDate,
        calendar: Calendar = referenceCalendar
    ) -> (data: FixtureDataset, workspaces: [Workspace]) {
        var data = sample(language, now: now, calendar: calendar)
        let builder = DateBuilder(now: now, calendar: calendar)
        let team = WorkspaceID("fixture-\(language.rawValue)-workspace-team")
        let work = SampleProject.work.id(language)
        for index in data.projects.indices where data.projects[index].id == work {
            data.projects[index].workspaceID = team
        }
        data.tasks.append(
            TaskItem(
                id: TaskID("fixture-\(language.rawValue)-plan-offsite"),
                title: language == .german ? "Offsite planen" : "Plan the offsite",
                workspaceID: team,
                createdAt: builder.date(dayOffset: -2, hour: 10),
                position: 60_000))
        let workspaces = [
            Workspace(
                id: WorkspaceID("fixture-\(language.rawValue)-workspace-personal"),
                name: Workspace.untouchedDefaultName, isDefault: true),
            Workspace(id: team, name: "Team", color: "#1c7ed6"),
        ]
        return (data, workspaces)
    }

    /// The fictional user of ``teamSample(_:now:calendar:)``, "Robin".
    public static let teamUser = UserID("fixture-user-robin")
    /// Fictional members of ``teamSample(_:now:calendar:)``.
    public static let teamMemberAlex = UserID("fixture-user-alex")
    public static let teamMemberSam = UserID("fixture-user-sam")

    /// The sample dataset with two shared projects (issue #159): "Renovation" (German:
    /// "Renovierung"), ID `fixture-<language>-renovation`, which the user Robin
    /// (``teamUser``) edits with Alex (the owner) and Sam, and "Family calendar" (German:
    /// "Familienkalender"), ID `fixture-<language>-family-calendar`, which Sam owns and Robin
    /// may only view. Renovation's tasks are assigned to Robin, to Alex, to Sam and to
    /// nobody; one task of each is due today, so Today hides Alex's by default. All names
    /// are invented. Not part of ``sample(_:now:calendar:)``; the `team` fixture scenario
    /// and the snapshots use it.
    public static func teamSample(
        _ language: FixtureLanguage = .english,
        now: Date = referenceDate,
        calendar: Calendar = referenceCalendar
    ) -> (data: FixtureDataset, team: Team) {
        var data = sample(language, now: now, calendar: calendar)
        let builder = DateBuilder(now: now, calendar: calendar)
        let today = builder.today
        let german = language == .german
        let renovation = ProjectID("fixture-\(language.rawValue)-renovation")
        let calendarProject = ProjectID("fixture-\(language.rawValue)-family-calendar")
        data.projects.append(
            Project(id: renovation, name: german ? "Renovierung" : "Renovation", position: 4_000, color: "#f08c00"))
        data.projects.append(
            Project(
                id: calendarProject, name: german ? "Familienkalender" : "Family calendar", position: 5_000,
                color: "#ae3ec9"))
        func task(
            _ key: String, _ english: String, _ germanTitle: String, project: ProjectID, due: Due? = nil,
            priority: Int = TaskItem.defaultPriority, assignee: UserID? = nil, order: Int
        ) -> TaskItem {
            TaskItem(
                id: TaskID("fixture-\(language.rawValue)-\(key)"), title: german ? germanTitle : english, due: due,
                priority: priority, projectID: project, assigneeID: assignee,
                createdAt: builder.date(dayOffset: -10 + order, hour: 9), position: Double(70_000 + order * 1_000))
        }
        data.tasks += [
            task(
                "order-paint", "Order paint for the hallway", "Farbe für den Flur bestellen", project: renovation,
                due: .allDay(today), priority: 2, assignee: teamUser, order: 1),
            task(
                "measure-hallway", "Measure the hallway", "Flur ausmessen", project: renovation, due: .allDay(today),
                assignee: teamMemberAlex, order: 2),
            task(
                "pick-tiles", "Pick the bathroom tiles", "Badfliesen aussuchen", project: renovation,
                due: .allDay(today.adding(days: 2)), order: 3),
            task(
                "get-quotes", "Get quotes from two painters", "Zwei Angebote von Malern einholen", project: renovation,
                due: .allDay(today.adding(days: 3)), assignee: teamMemberSam, order: 4),
            task(
                "return-ladder", "Return the borrowed ladder", "Geliehene Leiter zurückbringen", project: renovation,
                assignee: teamUser, order: 5),
            task(
                "school-concert", "School concert", "Schulkonzert", project: calendarProject,
                due: .floating(today.adding(days: 4), hour: 18), assignee: teamMemberSam, order: 6),
            task(
                "book-cottage", "Book the holiday cottage", "Ferienhaus buchen", project: calendarProject, order: 7),
        ]
        let robin = ProjectMember(id: teamUser, name: "Robin", role: .editor)
        let alex = ProjectMember(id: teamMemberAlex, name: "Alex", role: .owner)
        let sam = ProjectMember(id: teamMemberSam, name: "Sam", role: .editor)
        let team = Team(
            me: teamUser,
            memberships: [
                ProjectMembership(projectID: renovation, role: .editor, ownerID: alex.id, members: [alex, robin, sam]),
                ProjectMembership(
                    projectID: calendarProject, role: .viewer, ownerID: sam.id,
                    members: [
                        ProjectMember(id: sam.id, name: "Sam", role: .owner),
                        ProjectMember(id: teamUser, name: "Robin", role: .viewer),
                    ]),
            ])
        return (data, team)
    }

    /// A large dataset for performance tests and long-list previews: `count` tasks
    /// (2,000 by default) spread over ten projects and no project, with a
    /// deterministic mix of overdue, today, upcoming, undated, completed, all-day,
    /// floating and zoned tasks, priorities and labels.
    public static func largeTaskList(
        count: Int = 2_000,
        language: FixtureLanguage = .english,
        now: Date = referenceDate,
        calendar: Calendar = referenceCalendar
    ) -> FixtureDataset {
        let text = SampleText(language)
        let builder = DateBuilder(now: now, calendar: calendar)
        let newYork = TimeZone(identifier: "America/New_York") ?? TimeZone(secondsFromGMT: -5 * 3_600)!
        let projects = (1...10).map { n in
            Project(
                id: ProjectID("fixture-\(language.rawValue)-large-project-\(n)"),
                name: "\(text.projectPrefix) \(n)",
                position: Double(n * 1_000)
            )
        }
        let label = LabelID("fixture-\(language.rawValue)-large-label")
        let tasks = (0..<max(0, count)).map { i -> TaskItem in
            let verb = text.verbs[i % text.verbs.count]
            let object = text.objects[(i / text.verbs.count) % text.objects.count]
            let projectID: ProjectID? = i % 11 == 0 ? nil : projects[i % projects.count].id
            let due: Due?
            if i % 5 == 0 {
                due = nil
            } else {
                let day = builder.today.adding(days: (i % 21) - 7)
                if i % 3 == 0 {
                    due = .allDay(day)
                } else if i % 17 == 0 {
                    due = .zoned(day, hour: 8 + i % 10, timeZone: newYork)
                } else {
                    due = .floating(day, hour: 8 + i % 10, minute: (i % 4) * 15)
                }
            }
            return TaskItem(
                id: TaskID("fixture-\(language.rawValue)-large-\(i + 1)"),
                title: "\(verb) \(object) #\(i + 1)",
                due: due,
                priority: 1 + i % 4,
                labelIDs: i % 6 == 0 ? [label] : [],
                completedAt: i % 13 == 0 ? builder.date(dayOffset: -1, hour: 12) : nil,
                projectID: projectID,
                createdAt: builder.date(dayOffset: -60 + i % 60, hour: 7),
                position: Double((i + 1) * 1_000)
            )
        }
        let labels = [TaskLabel(id: label, name: text.largeLabel, color: "#2f9e44", position: 1_000)]
        return FixtureDataset(projects: projects, tasks: tasks, labels: labels)
    }
}

/// Builds dates relative to a calendar day.
private struct DateBuilder {
    let today: CalendarDay
    let calendar: Calendar

    init(now: Date, calendar: Calendar) {
        self.today = CalendarDay(now, in: calendar)
        self.calendar = calendar
    }

    /// `hour`:00 on the day `dayOffset` days from `today`, in `calendar`'s zone.
    func date(dayOffset: Int, hour: Int) -> Date {
        let day = today.adding(days: dayOffset)
        let components = DateComponents(year: day.year, month: day.month, day: day.day, hour: hour)
        return calendar.date(from: components) ?? Date(timeIntervalSince1970: 0)
    }
}

/// Fixture texts. All invented.
private struct SampleText {
    let home, work, garden, longProjectName: String
    let buyMilk, callPlumber, longTitle, labelBoxes, renewPassport, expenseReport: String
    let prepareSlides, waterPlants, onboardingGuide, weekendIdeas, weekendNotes: String
    let electricityBill, standUpNotes, tokyoCall, projectPrefix: String
    let bookTable, dentist, teamOffsite, newYorkReview, libraryBooks, quarterPlan, carInsurance: String
    let packGymBag, callParents, returnContract, cancelMembership, printPhotos: String
    let potteryCourse, paintShed, sortReceipts, summerParty: String
    let morningRun, collectParcel, clearGarage, chooseWallpaper, taxReturn: String
    let bookFlights, fixBikeLight, weeklyReview, waterVegetables, cleanGutters: String
    let verbs, objects: [String]
    let meetings, planning, longSectionName, errands, phone, waiting, largeLabel: String
    let postOffice, gym, office, oldFlat, townHall, library: String
    let postOfficeAddress, gymAddress, officeAddress, oldFlatAddress: String

    func placeName(_ place: Fixtures.SamplePlace) -> String {
        switch place {
        case .postOffice: postOffice
        case .gym: gym
        case .office: office
        case .oldFlat: oldFlat
        }
    }

    func placeAddress(_ place: Fixtures.SamplePlace) -> String {
        switch place {
        case .postOffice: postOfficeAddress
        case .gym: gymAddress
        case .office: officeAddress
        case .oldFlat: oldFlatAddress
        }
    }

    func sectionName(_ section: Fixtures.SampleSection) -> String {
        switch section {
        case .meetings: meetings
        case .planning: planning
        case .longName: longSectionName
        }
    }

    func labelName(_ label: Fixtures.SampleLabel) -> String {
        switch label {
        case .errands: errands
        case .phone: phone
        case .waiting: waiting
        }
    }

    init(_ language: FixtureLanguage) {
        switch language {
        case .english:
            home = "Home"
            work = "Work"
            garden = "Garden"
            longProjectName = "Renovation of the old farmhouse kitchen, bathroom and attic before winter"
            buyMilk = "Buy milk"
            callPlumber = "Call the plumber about the dripping kitchen tap"
            longTitle = "Sort through the boxes in the basement, keep the photo albums, donate the "
                + "children's books to the library and take the broken lamp to the recycling centre"
            labelBoxes = "Label the boxes"
            renewPassport = "Renew passport"
            expenseReport = "Submit expense report"
            prepareSlides = "Prepare slides for the quarterly review"
            waterPlants = "Water the plants"
            onboardingGuide = "Read the onboarding guide"
            weekendIdeas = "Ideas for the weekend"
            weekendNotes = "Picnic by the lake\nVisit the flea market\nBake bread"
            electricityBill = "Pay the electricity bill"
            standUpNotes = "Write stand-up notes"
            tokyoCall = "Call with the Tokyo office"
            bookTable = "Book a table for the anniversary dinner"
            dentist = "Dentist appointment"
            teamOffsite = "Team offsite: confirm the agenda"
            newYorkReview = "Design review with the New York office"
            libraryBooks = "Return the library books"
            quarterPlan = "Draft the plan for next quarter"
            carInsurance = "Compare car insurance offers"
            packGymBag = "Pack the gym bag"
            callParents = "Call the parents"
            returnContract = "Send back the signed rental contract"
            cancelMembership = "Cancel the old gym membership"
            printPhotos = "Print the holiday photos for grandma"
            potteryCourse = "Take a pottery course"
            paintShed = "Paint the garden shed"
            sortReceipts = "Sort the receipts from the trip"
            summerParty = "Plan the team's summer party"
            morningRun = "Go for a run by the river"
            collectParcel = "Pick up the parcel from the neighbours"
            clearGarage = "Clear out the garage"
            chooseWallpaper = "Choose wallpaper for the hallway"
            taxReturn = "Hand in the tax return"
            bookFlights = "Book conference flights"
            fixBikeLight = "Fix my bike light"
            weeklyReview = "Weekly review"
            waterVegetables = "Water vegetable beds"
            cleanGutters = "Clean out rain gutters"
            projectPrefix = "Project"
            verbs = ["Review", "Plan", "Order", "Clean", "Book", "Fix", "Write", "Check"]
            objects = ["the budget", "the garage", "train tickets", "the newsletter",
                       "the bike", "the shelves", "the invitations", "the backup"]
            meetings = "Meetings"
            planning = "Planning"
            longSectionName = "Before the first frost: windows, insulation, heating and the gutters"
            errands = "Errands"
            phone = "Phone"
            waiting = "Waiting for an answer from someone else"
            largeLabel = "Routine"
            postOffice = "Post office"
            gym = "Gym"
            office = "Office"
            oldFlat = "Old flat"
            townHall = "Town hall"
            library = "Library"
            postOfficeAddress = "1 Example Street, Sampletown"
            gymAddress = "5 Sample Road, Sampletown"
            officeAddress = "10 Placeholder Avenue, Sampletown"
            oldFlatAddress = "7 Fictional Lane, Sampletown"
        case .german:
            home = "Zuhause"
            work = "Arbeit"
            garden = "Garten"
            longProjectName = "Renovierung der alten Bauernhausküche, des Badezimmers und des Dachbodens vor dem Winter"
            buyMilk = "Milch kaufen"
            callPlumber = "Klempner wegen des tropfenden Wasserhahns in der Küche anrufen"
            longTitle = "Unterlagen für die Steuererklärung zusammensuchen: Lohnsteuerbescheinigung, "
                + "Spendenquittungen, Handwerkerrechnungen und Nachweise für das häusliche Arbeitszimmer"
            labelBoxes = "Kisten beschriften"
            renewPassport = "Reisepass verlängern"
            expenseReport = "Spesenabrechnung einreichen"
            prepareSlides = "Folien für den Quartalsbericht vorbereiten"
            waterPlants = "Pflanzen gießen"
            onboardingGuide = "Einarbeitungsleitfaden lesen"
            weekendIdeas = "Ideen fürs Wochenende"
            weekendNotes = "Picknick am See\nFlohmarkt besuchen\nBrot backen"
            electricityBill = "Stromrechnung bezahlen"
            standUpNotes = "Notizen für das Stand-up schreiben"
            tokyoCall = "Telefonat mit dem Büro in Tokio"
            bookTable = "Tisch für das Jubiläumsessen reservieren"
            dentist = "Zahnarzttermin"
            teamOffsite = "Team-Klausur: Tagesordnung bestätigen"
            newYorkReview = "Design-Review mit dem Büro in New York"
            libraryBooks = "Bücher in die Bibliothek zurückbringen"
            quarterPlan = "Planung für das nächste Quartal entwerfen"
            carInsurance = "Angebote für die Kfz-Versicherung vergleichen"
            packGymBag = "Sporttasche packen"
            callParents = "Eltern anrufen"
            returnContract = "Unterschriebenen Mietvertrag zurückschicken"
            cancelMembership = "Alte Mitgliedschaft im Fitnessstudio kündigen"
            printPhotos = "Urlaubsfotos für Oma ausdrucken"
            potteryCourse = "Einen Töpferkurs machen"
            paintShed = "Gartenhaus streichen"
            sortReceipts = "Belege von der Reise sortieren"
            summerParty = "Sommerfest des Teams planen"
            morningRun = "Eine Runde am Fluss laufen"
            collectParcel = "Paket bei den Nachbarn abholen"
            clearGarage = "Garage ausmisten"
            chooseWallpaper = "Tapete für den Flur aussuchen"
            taxReturn = "Steuererklärung abgeben"
            bookFlights = "Flüge zur Konferenz buchen"
            fixBikeLight = "Fahrradlicht reparieren"
            weeklyReview = "Wochenrückblick"
            waterVegetables = "Gemüsebeet gießen"
            cleanGutters = "Regenrinne säubern"
            projectPrefix = "Projekt"
            verbs = ["Prüfen:", "Planen:", "Bestellen:", "Aufräumen:", "Buchen:", "Reparieren:",
                     "Schreiben:", "Kontrollieren:"]
            objects = ["Haushaltsbudget", "Garage", "Bahntickets", "Rundbrief",
                       "Fahrrad", "Regale", "Einladungen", "Datensicherung"]
            meetings = "Besprechungen"
            planning = "Planung"
            longSectionName = "Vor dem ersten Frost: Fenster, Dämmung, Heizung und Dachrinnen"
            errands = "Besorgungen"
            phone = "Telefon"
            waiting = "Warten auf eine Antwort von jemand anderem"
            largeLabel = "Routine"
            postOffice = "Post"
            gym = "Fitnessstudio"
            office = "Büro"
            oldFlat = "Alte Wohnung"
            townHall = "Bürgeramt"
            library = "Bibliothek"
            postOfficeAddress = "Beispielstraße 1, 12345 Musterstadt"
            gymAddress = "Musterweg 5, 12345 Musterstadt"
            officeAddress = "Platzhalterallee 10, 12345 Musterstadt"
            oldFlatAddress = "Erfundene Gasse 7, 12345 Musterstadt"
        }
    }
}
