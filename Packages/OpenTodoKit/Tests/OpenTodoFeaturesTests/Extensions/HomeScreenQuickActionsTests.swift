import Foundation
import OpenTodoExtensionBridge
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoRepository
import Testing
@testable import OpenTodoFeatures

/// The menu a long press on the app icon opens on iPhone and iPad (WP-24): Add Task, Today
/// with the number of open tasks, Upcoming and Report a Problem. Invented tasks only.
@Suite("Home Screen quick actions")
struct HomeScreenQuickActionsTests {
    private static let calendar = Fixtures.referenceCalendar
    private static let now = Fixtures.referenceDate
    private static var today: CalendarDay { CalendarDay(now, in: calendar) }

    // MARK: - Mapping

    @Test("Each action's shortcut type maps back to the action", arguments: HomeScreenQuickAction.allCases)
    func typeRoundTrip(action: HomeScreenQuickAction) {
        #expect(HomeScreenQuickAction(type: action.type) == action)
        #expect(!action.symbolName.isEmpty)
    }

    @Test("The types and symbols differ from each other")
    func distinct() {
        let actions = HomeScreenQuickAction.allCases
        #expect(Set(actions.map(\.type)).count == actions.count)
        #expect(Set(actions.map(\.symbolName)).count == actions.count)
    }

    @Test(
        "A type the app didn't write is no action",
        arguments: ["", "today", "upcoming", "add-task", "com.example.other.today", "app.dayline-todo.quick-action."])
    func unknownTypes(type: String) {
        #expect(HomeScreenQuickAction(type: type) == nil)
    }

    @Test("Add Task opens Quick Add, Today and Upcoming their lists, Feedback the problem report")
    func targets() {
        #expect(HomeScreenQuickAction.addTask.target == .quickAdd)
        #expect(HomeScreenQuickAction.today.target == .open(.today))
        #expect(HomeScreenQuickAction.upcoming.target == .open(.upcoming))
        #expect(HomeScreenQuickAction.feedback.target == .reportProblem)
    }

    @Test("Upcoming opens at the top of its tab, like Today and the Inbox")
    func upcomingOnPhone() {
        let state = NavigationState(
            selection: .search, paths: [.upcoming: [.task("t")], .search: [.label("errands")]])
        let upcoming = state.opening(.upcoming)
        #expect(upcoming.selection == .upcoming)
        #expect(upcoming.path(for: .upcoming).isEmpty)
        #expect(upcoming.path(for: .search) == [.label("errands")], "Other tabs keep their place")
    }

    // MARK: - The items

    @Test("Four items, Add Task nearest the icon; only Today has a number")
    func items() {
        let items = HomeScreenQuickAction.items(todayCount: 3, showsFeedback: true)
        #expect(items.map(\.action) == [.addTask, .today, .upcoming, .feedback])
        #expect(items.map(\.count) == [nil, 3, nil, nil])
        #expect(items.count <= HomeScreenQuickAction.maximumCount)
    }

    @Test("Without a count Today has no subtitle; without Feedback three items are left")
    func itemsWithout() {
        let items = HomeScreenQuickAction.items(todayCount: nil, showsFeedback: false)
        #expect(items.map(\.action) == [.addTask, .today, .upcoming])
        #expect(items.allSatisfy { $0.count == nil })
    }

    @Test("A count of zero or less is no subtitle", arguments: [0, -1])
    func noZeroCount(count: Int) {
        let today = HomeScreenQuickAction.items(todayCount: count, showsFeedback: true).first { $0.action == .today }
        #expect(today?.count == nil)
    }

    // MARK: - Today's count

    @Test("The count is what the Today widget counts: overdue, today and this evening")
    func count() {
        let state = Self.state([
            Self.task("late", due: Self.today.adding(days: -2)),
            Self.task("now", due: Self.today),
            Self.task("tonight", due: Self.today, evening: true),
            Self.task("later", due: Self.today.adding(days: 3)),
        ])
        #expect(HomeScreenQuickAction.todayCount(state: state, queued: [], now: Self.now, calendar: Self.calendar) == 3)
    }

    @Test("Signed out, or before the app wrote anything: no count")
    func signedOut() {
        #expect(HomeScreenQuickAction.todayCount(state: .signedOut, queued: [], now: Self.now, calendar: Self.calendar) == nil)
        #expect(HomeScreenQuickAction.todayCount(state: nil, queued: [], now: Self.now, calendar: Self.calendar) == nil)
    }

    @Test("Nothing open today: no count")
    func zero() {
        let empty = Self.state([])
        #expect(HomeScreenQuickAction.todayCount(state: empty, queued: [], now: Self.now, calendar: Self.calendar) == nil)
        let laterOnly = Self.state([Self.task("later", due: Self.today.adding(days: 2))])
        #expect(
            HomeScreenQuickAction.todayCount(state: laterOnly, queued: [], now: Self.now, calendar: Self.calendar) == nil)
    }

    @Test("A task completed in the widget leaves the count, as in the widget")
    func queuedCompletion() {
        let state = Self.state([Self.task("a", due: Self.today), Self.task("b", due: Self.today)])
        let completion = ExtensionCommand(
            accountID: Self.account.id, action: .complete("a"), issuedAt: Self.now, source: .widget)
        #expect(
            HomeScreenQuickAction.todayCount(state: state, queued: [completion], now: Self.now, calendar: Self.calendar)
                == 1)
    }

    @Test("After the day turned the count follows the days the app wrote, and stops where they end")
    func dayTurns() throws {
        let tomorrow = try #require(Self.today.adding(days: 1).start(in: Self.calendar)).addingTimeInterval(3_600)
        let week = Self.state(
            [Self.task("today", due: Self.today), Self.task("tomorrow", due: Self.today.adding(days: 1))],
            through: Self.today.adding(days: TodayAhead.sharedDays))
        // Today's task is overdue by then, and tomorrow's has joined.
        #expect(HomeScreenQuickAction.todayCount(state: week, queued: [], now: tomorrow, calendar: Self.calendar) == 2)
        // Without the next days, tomorrow's tasks can be missing: no number rather than a wrong one.
        let todayOnly = Self.state([Self.task("today", due: Self.today)])
        #expect(
            HomeScreenQuickAction.todayCount(state: todayOnly, queued: [], now: tomorrow, calendar: Self.calendar) == nil)
    }

    @Test("Only the user's own tasks count while the lists leave out those assigned to others")
    func ownTasksOnly() async throws {
        let sample = Fixtures.teamSample(.english)
        let repository = FixtureRepository(
            projects: sample.data.projects, tasks: sample.data.tasks, sections: sample.data.sections,
            labels: sample.data.labels, calendar: Self.calendar, now: { Self.now }, team: sample.team)
        let all = try #require(await SharedTodayFeed.current(of: repository))
        let state = SharedTodayPublisher.state(
            account: Self.account, ahead: all, now: Self.now, calendar: Self.calendar, dayStartMinutes: nil)
        let count = try #require(
            HomeScreenQuickAction.todayCount(state: state, queued: [], now: Self.now, calendar: Self.calendar))
        // "Measure the hallway" is due today and Alex's: the lists, the widget and the count leave it out.
        let alexs = TaskID("fixture-en-measure-hallway")
        #expect(!all.tasks.contains { $0.id == alexs })
        let open = all.buckets(now: Self.now, calendar: Self.calendar).all
        #expect(count == open.count)
    }

    // MARK: - Feedback in TestFlight

    @Test(
        "Report a Problem shows except in TestFlight, where iOS offers Send Beta Feedback",
        arguments: [
            (AppStoreEnvironment?.some(.production), false, true),
            (.some(.sandbox), false, false),
            (.some(.xcode), false, true),
            (nil, false, true),
            (.some(.sandbox), true, true),
            (nil, true, true),
        ])
    func feedbackOutsideTestFlight(environment: AppStoreEnvironment?, isDebugBuild: Bool, shows: Bool) {
        #expect(HomeScreenQuickAction.showsFeedback(environment: environment, isDebugBuild: isDebugBuild) == shows)
    }

    // MARK: - Helpers

    private static let account = SharedAccount(id: "account-1")

    private static func task(_ id: TaskID, due day: CalendarDay, evening: Bool = false) -> TaskItem {
        TaskItem(id: id, title: "Task \(id.rawValue)", due: .allDay(day), evening: evening, createdAt: now)
    }

    /// The state the app writes for these open tasks (`SharedTodayPublisher`, as `AppExtensionLink` runs it).
    private static func state(_ tasks: [TaskItem], through: CalendarDay? = nil) -> SharedTodayState {
        SharedTodayPublisher.state(
            account: account, ahead: TodayAhead(tasks: tasks, through: through), now: now, calendar: calendar,
            dayStartMinutes: nil)
    }
}

/// The quick actions' texts (App/iOS/QuickActions/QuickActions.xcstrings), read from the
/// repository: English and German, with the names the app already uses for these lists and
/// actions, and Today's count in both languages' plural forms.
@Suite("Home Screen quick action strings")
struct HomeScreenQuickActionStringsTests {
    /// `key → language → plural category ("" for a plain text) → text`.
    private typealias Catalog = [String: [String: [String: String]]]

    private static let root: URL = {
        // Tests/OpenTodoFeaturesTests/Extensions/ → the repository root, five levels up.
        var url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        for _ in 0..<5 { url.deleteLastPathComponent() }
        return url
    }()

    private static func catalog(_ path: String) throws -> Catalog {
        let data = try Data(contentsOf: root.appendingPathComponent(path))
        let json = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        let strings = try #require(json?["strings"] as? [String: [String: Any]], "\(path)")
        return strings.mapValues { entry in
            let localizations = entry["localizations"] as? [String: [String: Any]] ?? [:]
            return localizations.mapValues { localization in
                var forms: [String: String] = [:]
                if let value = (localization["stringUnit"] as? [String: Any])?["value"] as? String {
                    forms[""] = value
                }
                let plural = (localization["variations"] as? [String: Any])?["plural"] as? [String: [String: Any]]
                for (category, form) in plural ?? [:] {
                    if let value = (form["stringUnit"] as? [String: Any])?["value"] as? String { forms[category] = value }
                }
                return forms
            }
        }
    }

    private static let quickActions = "App/iOS/QuickActions/QuickActions.xcstrings"

    @Test("Every text is in English and German")
    func translated() throws {
        let catalog = try Self.catalog(Self.quickActions)
        #expect(catalog.count >= 6)
        for (key, languages) in catalog {
            for language in ["en", "de"] {
                let forms = languages[language] ?? [:]
                #expect(!forms.isEmpty && forms.values.allSatisfy { !$0.isEmpty }, "\(key) in \(language)")
            }
        }
    }

    @Test(
        "The titles are the names the app gives these lists and actions",
        arguments: [
            ("Add Task", "App/Shared/QuickAdd/QuickAdd.xcstrings"),
            ("Today", "App/Shared/Localizable.xcstrings"),
            ("Upcoming", "App/Shared/Localizable.xcstrings"),
            ("Report a Problem", "App/Shared/Settings/Settings.xcstrings"),
        ])
    func sameNames(key: String, source: String) throws {
        let quickActions = try Self.catalog(Self.quickActions)
        let app = try Self.catalog(source)
        let german = try #require(app[key]?["de"]?[""], "\(key) in \(source)")
        #expect(quickActions[key]?["de"]?[""] == german)
        #expect(quickActions[key]?["en"]?[""] == app[key]?["en"]?[""] ?? key)
    }

    @Test("Today's subtitle: “1 task”, “3 tasks”, “1 Aufgabe”, “3 Aufgaben”")
    func countForms() throws {
        let entry = try #require(try Self.catalog(Self.quickActions)["%lld tasks"])
        #expect(entry["en"]?["one"] == "%lld task")
        #expect(entry["en"]?["other"] == "%lld tasks")
        #expect(entry["de"]?["one"] == "%lld Aufgabe")
        #expect(entry["de"]?["other"] == "%lld Aufgaben")
    }
}
