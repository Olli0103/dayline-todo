import Foundation
import OpenTodoExtensionBridge
import OpenTodoModel

/// One action of the menu that a long press on the app icon opens on iPhone and iPad
/// (Home Screen quick actions, WP-24): Add Task, Today with the number of open tasks under
/// it, Upcoming, and Report a Problem. The Mac's Dock menu offers the same places
/// (`MacDockMenu`).
///
/// The app writes them as dynamic `UIApplicationShortcutItem`s of type ``type`` (four, the
/// most iOS shows), reads the type back with ``init(type:)`` and goes where ``target`` says,
/// the way a tapped widget does. The texts are the app's (`QuickActions.xcstrings`); this
/// holds what is tested on Linux: the mapping, the items and the rules for Today's count
/// and for Report a Problem.
public enum HomeScreenQuickAction: String, CaseIterable, Hashable, Sendable {
    case addTask = "add-task"
    case today
    case upcoming
    case feedback

    /// Where an action takes the user.
    public enum Target: Hashable, Sendable {
        /// Quick Add, ready to type, as the New Task control and the widget's button open it.
        case quickAdd
        /// A list, as Open Today asks a window to show it (``PendingOpenRequests``).
        case open(OpenRequest)
        /// The feedback tracker's problem report in the browser, filled in as Settings ›
        /// Feedback › Report a Problem fills it (``FeedbackLinks/reportProblem(app:device:)``).
        case reportProblem
    }

    /// The most items iOS shows in the menu.
    public static let maximumCount = 4

    /// What every type starts with. Fixed rather than the bundle identifier, which differs
    /// between builds (`Config/Base.xcconfig`).
    static let typePrefix = "app.dayline-todo.quick-action."

    /// The shortcut item's type: `app.dayline-todo.quick-action.today`.
    public var type: String {
        Self.typePrefix + rawValue
    }

    /// The action a shortcut item of this type stands for; `nil` for a type the app did not
    /// write.
    public init?(type: String) {
        guard type.hasPrefix(Self.typePrefix) else { return nil }
        self.init(rawValue: String(type.dropFirst(Self.typePrefix.count)))
    }

    public var target: Target {
        switch self {
        case .addTask: .quickAdd
        case .today: .open(.today)
        case .upcoming: .open(.upcoming)
        case .feedback: .reportProblem
        }
    }

    /// The SF Symbol beside the title: Today's and the New Task button's symbols, as in the
    /// When choices and the widget.
    public var symbolName: String {
        switch self {
        case .addTask: "plus.circle"
        case .today: "sun.max"
        case .upcoming: "calendar"
        case .feedback: "exclamationmark.bubble"
        }
    }
}

// MARK: - The menu

extension HomeScreenQuickAction {
    /// One item of the menu.
    public struct Item: Hashable, Sendable {
        public var action: HomeScreenQuickAction
        /// The number of open tasks under the title ("3 tasks"); only Today has one, and
        /// `nil` shows no subtitle.
        public var count: Int?

        public init(action: HomeScreenQuickAction, count: Int? = nil) {
            self.action = action
            self.count = count
        }
    }

    /// The menu, nearest the icon first: Add Task, Today, Upcoming, and Report a Problem
    /// when ``showsFeedback(environment:isDebugBuild:)`` says so.
    ///
    /// - Parameter todayCount: Today's open tasks (``todayCount(state:queued:now:calendar:)``);
    ///   `nil`, zero or less shows no subtitle.
    public static func items(todayCount: Int?, showsFeedback: Bool) -> [Item] {
        let count = todayCount.flatMap { $0 > 0 ? $0 : nil }
        var items = [Item(action: .addTask), Item(action: .today, count: count), Item(action: .upcoming)]
        if showsFeedback { items.append(Item(action: .feedback)) }
        return items
    }

    /// The number under Today: the open tasks the Today widget counts at `now`, from the
    /// same state (``WidgetTodayContent/openCount``). That is the account's own Overdue,
    /// Today and This Evening tasks as the lists show them (``SharedTodayFeed``: not those
    /// assigned to others while the lists leave them out), minus those completed in the
    /// widget. Only the number, never a title.
    ///
    /// `nil`, so no subtitle, when nobody is signed in (the demo of a signed-out launch
    /// included), before the app wrote a state, when today is past the days the state
    /// covers (tasks of today could be missing), and when nothing is open. Fixture data
    /// never writes a state (``AppLaunchMode/sharesDataWithExtensions``): the app passes
    /// `nil` then.
    public static func todayCount(
        state: SharedTodayState?, queued: [ExtensionCommand], now: Date, calendar: Calendar
    ) -> Int? {
        let content = WidgetTodayContent.make(state: state, queued: queued, now: now, calendar: calendar)
        guard content.status == .ready, content.freshness != .outdated, content.openCount > 0 else { return nil }
        return content.openCount
    }

    /// ``todayCount(state:queued:now:calendar:)`` from the shared folder, read off the main
    /// actor (audit R7): the Today state and the widget's own completions
    /// (``SharedContainer/queuedCompletions()``), never a share. `nil` while the state cannot
    /// be read now; while the completions cannot, the tasks checked off in the widget still
    /// count as open.
    @concurrent
    public static func todayCount(in container: SharedContainer, now: Date, calendar: Calendar) async -> Int? {
        guard let state = container.readState() else { return nil }
        let queued = state.account == nil ? [] : container.queuedCompletions().commands ?? []
        return todayCount(state: state, queued: queued, now: now, calendar: calendar)
    }

    /// Whether the menu offers Report a Problem. Not in TestFlight, where iOS adds its own
    /// Send Beta Feedback to the menu: a Release build whose app transaction comes from the
    /// App Store's sandbox. Everywhere else it shows, and also when the environment could
    /// not be read (`nil`): two ways to give feedback are better than none.
    ///
    /// A Debug build is never TestFlight's, though run from Xcode it can be the sandbox's too.
    public static func showsFeedback(environment: AppStoreEnvironment?, isDebugBuild: Bool) -> Bool {
        isDebugBuild || environment != .sandbox
    }
}

/// The App Store server environment that signed the app's transaction (StoreKit's
/// `AppTransaction.environment`): the app maps StoreKit's value to this, so the rule that
/// reads it is tested on Linux.
public enum AppStoreEnvironment: Hashable, Sendable {
    /// Downloaded from the App Store.
    case production
    /// TestFlight, or a build run in the sandbox.
    case sandbox
    /// Run from Xcode with a StoreKit configuration.
    case xcode
}
