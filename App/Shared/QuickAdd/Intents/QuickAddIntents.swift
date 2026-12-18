import AppIntents
import Foundation
import OpenTodoFeatures
import OpenTodoModel
import OpenTodoRepository

// Capture from Shortcuts, Siri and Spotlight (docs/design.md, "Capture", later
// surfaces). Both intents go through the Repository exactly like Quick Add. On the
// Mac, users can give any shortcut a global keyboard shortcut in the Shortcuts app.
// "Start Ramble" is not here: it belongs to Ramble (WP-52).

/// Adds a task without opening the app: a title, optionally a project and a due
/// date with or without a time (``ShortcutDue``). Answers "Added “Buy milk” to the Inbox.",
/// or with the project and the due it resolved: "Added “Buy milk” to Errands for Friday,
/// 18 December 2026 at 09:00." (``answer(title:projectName:due:)``).
struct AddTaskIntent: AppIntent {
    static let title = LocalizedStringResource("Add Task", table: "QuickAdd")
    static let description = IntentDescription(
        LocalizedStringResource("Adds a task to Dayline without opening the app.", table: "QuickAdd"))
    static let openAppWhenRun = false
    /// Also while the device is locked, like capture with Siri anywhere: it only adds, and
    /// its answer repeats what was said and the project the shortcut already names.
    static let authenticationPolicy: IntentAuthenticationPolicy = .alwaysAllowed

    @Parameter(
        title: LocalizedStringResource("Title", table: "QuickAdd"),
        requestValueDialog: IntentDialog(LocalizedStringResource("What's the task?", table: "QuickAdd")))
    var taskTitle: String

    @Parameter(title: LocalizedStringResource("Project", table: "QuickAdd"))
    var project: ProjectEntity?

    @Parameter(title: LocalizedStringResource("Due Date", table: "QuickAdd"))
    var dueDate: Date?

    /// Whether the due date's time counts (issue #43). Unset, as in shortcuts made before
    /// it existed, a date at the start of its day is all-day and any other time is kept
    /// (``ShortcutDue``); set, it says so explicitly, also for a task at midnight.
    @Parameter(
        title: LocalizedStringResource("Include Time", table: "QuickAdd"),
        description: LocalizedStringResource(
            "Keep the due date's time, also midnight. Off adds the task for the whole day.", table: "QuickAdd"))
    var includesTime: Bool?

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        // Signed out: no account to keep the task in. Signed in, but its data can't be
        // opened right now: Siri says that instead (December 2026 audit, D-3).
        let target: IntentTarget
        do {
            target = try await QuickAddIntentBridge.shared.requiredTarget()
        } catch {
            guard !taskTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw AddTaskIntentError.emptyTitle
            }
            throw error
        }
        // A project picked in another account (or stored without one by an earlier build)
        // is never looked up here, where another project can have its ID (issue #60).
        var projectID: ProjectID?
        if let project {
            guard case let .success(id) = IntentRouting.project(project.id, for: target.owner) else {
                throw AddTaskIntentError.projectUnavailable
            }
            projectID = id
        }
        let repository = target.repository
        let due = dueDate.map { ShortcutDue.due(for: $0, includesTime: includesTime) }
        let draft = TaskDraft(title: taskTitle, due: due, projectID: projectID)
        guard draft.canSave else { throw AddTaskIntentError.emptyTitle }
        do {
            try await repository.create(draft)
        } catch {
            throw AddTaskIntentError.notSaved
        }
        // Launched in the background for Siri or the Action Button: send it before the
        // system suspends the app (WP-50).
        AppIntentBridge.shared.syncAfterWrite()
        let answer = Self.answer(title: draft.trimmedTitle, projectName: project?.name, due: due)
        return .result(dialog: IntentDialog(answer))
    }

    /// What Add Task says once the task is stored: the project the shortcut names and the
    /// day and time it resolved, so a time that was not meant is heard at once. The due is
    /// said with a project too (December 2026 audit, D-4: it was left out).
    static func answer(title: String, projectName: String?, due: Due?) -> LocalizedStringResource {
        switch (projectName, due.flatMap { ShortcutDue.text(for: $0) }) {
        case let (project?, when?):
            LocalizedStringResource("Added “\(title)” to \(project) for \(when).", table: "QuickAdd")
        case let (project?, nil):
            LocalizedStringResource("Added “\(title)” to \(project).", table: "QuickAdd")
        case let (nil, when?):
            LocalizedStringResource("Added “\(title)” for \(when).", table: "QuickAdd")
        case (nil, nil) where due != nil:
            // A due that can't be said.
            LocalizedStringResource("Added “\(title)”.", table: "QuickAdd")
        case (nil, nil):
            LocalizedStringResource("Added “\(title)” to the Inbox.", table: "QuickAdd")
        }
    }
}

enum AddTaskIntentError: Error, CustomLocalizedStringResourceConvertible {
    case emptyTitle
    case notSaved
    /// The shortcut's project was picked in another account, or by a build that did not
    /// store whose project it is (issue #60).
    case projectUnavailable

    var localizedStringResource: LocalizedStringResource {
        switch self {
        case .emptyTitle:
            LocalizedStringResource("The task needs a title.", table: "QuickAdd")
        case .projectUnavailable:
            LocalizedStringResource(
                "That project is in another account or was picked in an older version. Pick the project again.",
                table: "QuickAdd")
        case .notSaved:
            LocalizedStringResource("Couldn't add the task. Open Dayline and try again.", table: "QuickAdd")
        }
    }
}

/// Opens Quick Add, ready to type: on iPhone the app with the Quick Add sheet in
/// front; on the Mac the Quick Entry panel over the app the user is in (WP-43).
struct OpenQuickAddIntent: AppIntent {
    static let title = LocalizedStringResource("New Task", table: "QuickAdd")
    static let description = IntentDescription(
        LocalizedStringResource("Opens Dayline with a new task ready to type.", table: "QuickAdd"))
    #if os(macOS)
    // The Mac shows the non-activating Quick Entry panel and must not bring OpenTodo
    // or its main window forward. `AppIntent.supportedModes` (macOS 26): "Specify
    // background to run the action entirely in the background." It replaces
    // `openAppWhenRun`, which is deprecated ("Use supportedModes instead").
    static let supportedModes: IntentModes = .background
    #else
    static let openAppWhenRun = true
    #endif

    @MainActor
    func perform() async throws -> some IntentResult {
        QuickAddIntentBridge.shared.requestQuickAdd()
        return .result()
    }
}

/// A project to add a task to, from the app's repository.
struct ProjectEntity: AppEntity {
    static let typeDisplayRepresentation = TypeDisplayRepresentation(
        name: LocalizedStringResource("Project", table: "QuickAdd"))
    static let defaultQuery = ProjectEntityQuery()

    /// The project with its owner (``ProjectRef/intentIdentifier``), never the bare ID.
    let id: String
    let name: String

    init(_ project: Project, owner: RouteOwner) {
        id = ProjectRef(project.id, owner: owner).intentIdentifier
        name = project.name
    }

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(name)")
    }
}

struct ProjectEntityQuery: EntityQuery {
    /// Only projects picked in the account that is open now, in any of its workspaces
    /// (``ProjectShortcutQuery``).
    func entities(for identifiers: [ProjectEntity.ID]) async throws -> [ProjectEntity] {
        guard let target = await Self.target() else { return [] }
        let ids = IntentRouting.projects(identifiers, for: target.owner)
        return await ProjectShortcutQuery.projects(for: ids, in: target.repository)
            .map { ProjectEntity($0, owner: target.owner) }
    }

    func suggestedEntities() async throws -> [ProjectEntity] {
        guard let target = await Self.target() else { return [] }
        return await ProjectShortcutQuery.suggestedProjects(in: target.repository)
            .map { ProjectEntity($0, owner: target.owner) }
    }

    @MainActor
    private static func target() async -> IntentTarget? {
        await QuickAddIntentBridge.shared.readyTarget()
    }
}

/// The app's App Shortcuts: Siri phrases, Spotlight and the Shortcuts app, and the
/// Action Button (English and German phrases in AppShortcuts.xcstrings). An app has one
/// provider: capture (WP-12) and Open Today and Open Inbox of WP-50 (App/Shared/Intents).
/// Siri phrases can't carry free text, so "Add a task to OpenTodo" asks for the title.
///
/// **Complete Task is not here, on purpose** (owner decision 2026-12-12, issue #400). An
/// App Shortcut is offered by the system in Spotlight and as a Siri suggestion, and one
/// with a task in its phrase put every task title there as a Top Hit that completed the
/// task when tapped. Complete Task stays an action of the Shortcuts app, which the user
/// runs on purpose; no phrase takes a task, and no intent is donated.
struct OpenTodoShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: AddTaskIntent(),
            phrases: [
                "Add a task in \(.applicationName)",
                "Add a task to \(.applicationName)",
            ],
            shortTitle: LocalizedStringResource("Add Task", table: "QuickAdd"),
            systemImageName: "plus.circle"
        )
        AppShortcut(
            intent: OpenQuickAddIntent(),
            phrases: [
                "New task in \(.applicationName)",
                "Capture a task in \(.applicationName)",
            ],
            shortTitle: LocalizedStringResource("New Task", table: "QuickAdd"),
            systemImageName: "square.and.pencil"
        )
        AppShortcut(
            intent: OpenTodayIntent(),
            phrases: [
                "Open Today in \(.applicationName)",
                "Show today's tasks in \(.applicationName)",
            ],
            shortTitle: LocalizedStringResource("Today", table: "Intents"),
            systemImageName: "sun.max"
        )
        AppShortcut(
            intent: OpenInboxIntent(),
            phrases: [
                "Open the Inbox in \(.applicationName)",
                "Show my Inbox in \(.applicationName)",
            ],
            shortTitle: LocalizedStringResource("Inbox", table: "Intents"),
            systemImageName: "tray"
        )
    }
}
