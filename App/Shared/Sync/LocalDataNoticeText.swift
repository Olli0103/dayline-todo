import Foundation
import OpenTodoDesignSystem
import OpenTodoFeatures

extension LocalDataNoticePresentation {
    /// The words for `notice`, in both apps.
    init(_ notice: LocalDataNotice, locale: Locale) {
        switch notice {
        case .readFailed: self = .readFailed(locale: locale)
        case let .unreadable(taskCount): self = .unreadable(taskCount: taskCount, locale: locale)
        }
    }
}
