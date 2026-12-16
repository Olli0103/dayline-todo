import Foundation
import OpenTodoModel

/// The words of the notice that a list does not show everything the local copy holds
/// (``LocalDataHealth``). Shown above the lists. Pure, tested on Linux.
public struct LocalDataNoticePresentation: Hashable, Sendable {
    /// "Couldn't read your tasks", or "3 tasks can't be shown".
    public var title: String
    /// What that means for the lists.
    public var detail: String
    /// "Retry" while the local copy cannot be read; "Dismiss" for damaged tasks, which
    /// reading again does not repair.
    public var actionTitle: String
    /// What VoiceOver reads: the title, then the detail.
    public var accessibilityLabel: String { title + ". " + detail }

    /// Reading the local copy fails.
    public static func readFailed(locale: Locale = .current) -> LocalDataNoticePresentation {
        let text = Localizer(locale: locale)
        return LocalDataNoticePresentation(
            title: text(.localReadFailedTitle), detail: text(.localReadFailedDetail),
            actionTitle: ErrorAction.retry.title(locale: locale))
    }

    /// - Parameter taskCount: How many tasks are left out, at least 1.
    public static func unreadable(taskCount: Int, locale: Locale = .current) -> LocalDataNoticePresentation {
        let text = Localizer(locale: locale)
        return LocalDataNoticePresentation(
            title: taskCount > 1 ? text(.unreadableManyTitle, taskCount) : text(.unreadableOneTitle),
            detail: text(.unreadableDetail), actionTitle: text(.dismiss))
    }
}

/// Why a change was not stored when this device's storage failed, for the failure banners
/// and Quick Add: the change itself is fine and can be tried again.
public enum StorageFailurePresentation {
    public static func detail(locale: Locale = .current) -> String {
        Localizer(locale: locale)(.storageFailedDetail)
    }
}
