import Foundation

/// A parent task's subtasks as its outline counts them: "1/3" on screen, "1 of 3 done" for
/// VoiceOver, which reads "1/3" as the fraction "one third" (audit H-11). Pure, so it is
/// tested on Linux.
public enum SubtaskProgress {
    /// "1/3": the done subtasks and all of them.
    public static func text(done: Int, total: Int) -> String {
        "\(done)/\(total)"
    }

    /// "1 of 3 done", for VoiceOver.
    public static func spokenText(done: Int, total: Int, locale: Locale) -> String {
        Localizer(locale: locale)(.subtaskProgress, done, total)
    }
}
