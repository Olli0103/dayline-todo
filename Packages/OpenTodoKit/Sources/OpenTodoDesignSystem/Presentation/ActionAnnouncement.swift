import Foundation
#if canImport(Accessibility)
import Accessibility
#endif

/// What VoiceOver says after an action. A confirmation is spoken at once and may be cut
/// short by what the user does next; queued behind other speech it was often never heard,
/// as VoiceOver reads the row that takes a completed task's place (audit H-16). A failure
/// interrupts and is never cut short, so the user knows the action needs attention.
public enum ActionAnnouncement: Equatable, Sendable {
    case success(String)
    case failure(String)

    /// How urgently VoiceOver speaks an announcement.
    public enum SpeechPriority: Equatable, Sendable {
        /// Interrupts current speech, and later speech may interrupt it.
        case `default`
        /// Interrupts current speech, and nothing interrupts it.
        case high
    }

    public var text: String {
        switch self {
        case let .success(text), let .failure(text): text
        }
    }

    public var speechPriority: SpeechPriority {
        switch self {
        case .success: .default
        case .failure: .high
        }
    }

    #if canImport(Accessibility)
    @MainActor
    public func post() {
        var message = AttributedString(text)
        message.accessibilitySpeechAnnouncementPriority =
            switch speechPriority {
            case .default: .default
            case .high: .high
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
