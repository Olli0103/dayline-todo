import Foundation
#if canImport(Accessibility)
import Accessibility
#endif

/// Brief confirmation can wait behind current speech. A failure needs to be heard
/// promptly so the user knows the action needs attention.
public enum ActionAnnouncement: Equatable, Sendable {
    case success(String)
    case failure(String)

    public var text: String {
        switch self {
        case let .success(text), let .failure(text): text
        }
    }

    #if canImport(Accessibility)
    @MainActor
    public func post() {
        var message = AttributedString(text)
        switch self {
        case .success: message.accessibilitySpeechAnnouncementPriority = .low
        case .failure: message.accessibilitySpeechAnnouncementPriority = .high
        }
        AccessibilityNotification.Announcement(message).post()
    }
    #endif
}

/// The same wording serves iPhone, Mac and Watch. The Watch adds a local-save
/// confirmation only when the change was written to its queue.
public enum TaskActionFeedback {
    public static var appLocale: Locale {
        Locale(identifier: Bundle.main.preferredLocalizations.first ?? Locale.current.identifier)
    }

    public static func completion(
        title: String, isCompleted: Bool, locale: Locale
    ) -> String {
        let localize = Localizer(locale: locale)
        let format = localize(isCompleted ? .completedTask : .reopenedTask)
        return format.replacingOccurrences(of: "%@", with: TaskTitlePresentation.text(title, locale: locale))
    }

    public static func watchCompletion(
        title: String, isCompleted: Bool, isPersisted: Bool, locale: Locale
    ) -> ActionAnnouncement {
        let localize = Localizer(locale: locale)
        guard isPersisted else { return .failure(localize(.watchSaveFailed)) }
        let result = completion(title: title, isCompleted: isCompleted, locale: locale)
        return .success("\(result). \(localize(.savedOnWatch)).")
    }

    public static func restored(title: String, locale: Locale) -> String {
        Localizer(locale: locale)(.restoredTask)
            .replacingOccurrences(of: "%@", with: TaskTitlePresentation.text(title, locale: locale))
    }

    public static func restored(count: Int, locale: Locale) -> String {
        Localizer(locale: locale)(.restoredTasks, count)
    }

    public static func reversal(_ original: String, isRedo: Bool, locale: Locale) -> String {
        Localizer(locale: locale)(isRedo ? .redidAction : .undidAction)
            .replacingOccurrences(of: "%@", with: original)
    }
}
