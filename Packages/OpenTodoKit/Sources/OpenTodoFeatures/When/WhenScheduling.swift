import Foundation
import OpenTodoModel
import OpenTodoRepository

/// What applying a When choice to some tasks did.
public struct WhenOutcome: Hashable, Sendable {
    /// Tasks changed, each by one command; all of them undo as one step.
    public var changed = 0
    /// Tasks that were already planned that way: no command.
    public var unchanged = 0
    /// Tasks whose change could not be stored (the failure banner says why; Retry
    /// sends the same command).
    public var failed = 0

    public init(changed: Int = 0, unchanged: Int = 0, failed: Int = 0) {
        self.changed = changed
        self.unchanged = unchanged
        self.failed = failed
    }

    /// `true` when nothing failed.
    public var succeeded: Bool { failed == 0 }
}

extension TaskLists {
    /// A planner on this window's clock (WP-37b), with the day starting at the account's
    /// day start (``Repository/dayStartMinutes``).
    /// - Parameters:
    ///   - calendar: The user's calendar and time zone.
    ///   - weekStart: The account's week start (``Repository/weekStart()``).
    ///   - weekend: The day Weekend sets (``WhenPreferences/weekendDay``).
    public func whenPlanner(
        calendar: Calendar, weekStart: WhenWeekStart = .system, weekend: WhenWeekendDay = .default
    ) -> WhenPlanner {
        WhenPlanner(
            now: now(), calendar: calendar, weekStart: weekStart, weekend: weekend,
            dayStartMinutes: repository.dayStartMinutes)
    }

    /// Applies a When choice to `tasks` (the When sheet or popover, and Overdue's Move All
    /// to Today and Reschedule All…).
    ///
    /// Each task that changes gets one `update` command
    /// (``WhenPlanner/command(for:choice:time:id:)``), and all of them go through the
    /// window's ``UndoCoordinator`` as **one undo step** (``UndoCoordinator/perform(_:action:)``
    /// with an array; issue #121): one toast that names the choice
    /// (``UndoAction/scheduled(_:)``, "Moved to Tomorrow") and whose Undo reverts every
    /// task, and one Edit › Undo entry on the Mac. A command that cannot be stored is kept
    /// for Retry; the others are still stored.
    /// - Parameter weekStart: The week start for Next Week; `nil` reads the account's
    ///   (``Repository/currentWeekStart()``).
    @discardableResult
    public func applyWhen(
        _ choice: WhenChoice,
        time: WhenTime = .keep,
        to tasks: [TaskItem],
        calendar: Calendar,
        weekStart: WhenWeekStart? = nil,
        weekend: WhenWeekendDay = .default
    ) async -> WhenOutcome {
        var resolvedWeekStart = weekStart ?? .system
        if weekStart == nil, choice == .nextWeek {
            resolvedWeekStart = await repository.currentWeekStart()
        }
        let planner = whenPlanner(calendar: calendar, weekStart: resolvedWeekStart, weekend: weekend)
        var outcome = WhenOutcome()
        var commands: [Command] = []
        for task in tasks {
            guard let command = planner.command(for: task, choice: choice, time: time) else {
                outcome.unchanged += 1
                continue
            }
            commands.append(command)
        }
        guard !commands.isEmpty else { return outcome }
        if await undo.perform(commands, action: .scheduled(choice)) {
            outcome.changed = commands.count
            return outcome
        }
        // Not every command was stored: those the repository has never seen failed.
        for command in commands {
            switch try? await repository.commandSyncStateSnapshot(command.id) {
            case nil, .unknown?: outcome.failed += 1
            default: outcome.changed += 1
            }
        }
        return outcome
    }
}
