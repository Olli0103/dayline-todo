import Foundation
import OpenTodoModel
import OpenTodoRepository

/// The open account's tasks that the widgets' Today state is made of (``SharedTodayPublisher``,
/// `AppExtensionLink` in the app): the week ahead (``TodayAhead/sharedDays``) without the
/// tasks assigned to someone else while "Show tasks assigned to others" leaves them out of
/// the lists (issue #334, audit G-1). The widget is on the Home Screen, the Lock Screen and
/// in StandBy, so it must not show more than the lists do; the Watch gets the same week
/// (``OthersTasksFilter/todayAhead(of:days:)``).
public enum SharedTodayFeed {
    /// The week ahead, again after every change of its tasks, the team or the switch.
    public static func updates(of repository: any Repository) -> AsyncStream<TodayAhead> {
        OthersTasksFilter.todayAhead(of: repository, days: TodayAhead.sharedDays)
    }

    /// The week ahead as stored now: the first value of ``updates(of:)``; `nil` when the
    /// stream ends without one.
    public static func current(of repository: any Repository) async -> TodayAhead? {
        for await ahead in updates(of: repository) { return ahead }
        return nil
    }
}
