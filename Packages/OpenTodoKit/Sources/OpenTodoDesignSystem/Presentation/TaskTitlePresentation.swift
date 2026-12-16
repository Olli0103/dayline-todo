import Foundation
import OpenTodoModel

#if canImport(SwiftUI)
import SwiftUI
#endif

/// A task's title as it is shown and read anywhere outside a text field: the title, or
/// "Encrypted title" for an end-to-end encrypted one (`enc:v1:…`,
/// ``OpenTodoModel/EncryptedValue``). This client cannot decrypt, and the stored value is
/// never shown or read out: not in a list row, in search, on the Mac, in a widget, on the
/// Watch, in a sentence about the task ("Completed: …") or to VoiceOver (lead decision of
/// 2026-12-12, issue #401). Pure, so it is tested on Linux.
///
/// Every surface that has a task's title, as a ``OpenTodoModel/TaskItem`` or only as a
/// string in a snapshot (the Watch, the widgets), goes through this one rule.
public struct TaskTitlePresentation: Hashable, Sendable {
    /// What to show and to read: the title as stored, or the placeholder.
    public let text: String
    /// The title is encrypted, and ``text`` is the placeholder; shown with a lock.
    public let isEncrypted: Bool

    public init(title: String, locale: Locale = .current) {
        isEncrypted = EncryptedValue.isEncrypted(title)
        text = isEncrypted ? Localizer(locale: locale)(.titleEncrypted) : title
    }

    public init(_ task: TaskItem, locale: Locale = .current) {
        self.init(title: task.title, locale: locale)
    }

    /// ``text`` of `title`: for a sentence that names the task ("Move “…” to").
    public static func text(_ title: String, locale: Locale = .current) -> String {
        TaskTitlePresentation(title: title, locale: locale).text
    }

    /// The ``text`` of each task on a line of its own: what the Mac copies as plain text.
    public static func lines(_ tasks: [TaskItem], locale: Locale = .current) -> String {
        tasks.map { text($0.title, locale: locale) }.joined(separator: "\n")
    }
}

#if canImport(SwiftUI)
extension Text {
    /// A task's title where a title stands (``TaskTitlePresentation``): the title, or a
    /// lock and "Encrypted title", which VoiceOver reads as "Encrypted title".
    public init(taskTitle title: String, locale: Locale = .current) {
        let presentation = TaskTitlePresentation(title: title, locale: locale)
        if presentation.isEncrypted {
            self = Text("\(Image(systemName: "lock")) \(presentation.text)")
                .accessibilityLabel(Text(verbatim: presentation.text))
        } else {
            self = Text(verbatim: presentation.text)
        }
    }
}
#endif
