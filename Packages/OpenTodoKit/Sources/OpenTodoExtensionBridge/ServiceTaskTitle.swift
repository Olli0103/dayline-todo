import Foundation

extension SharedTaskDraft {
    /// The Quick Add title for text another Mac app sends through Services › New Task in
    /// Dayline (audit F-20): the whole text on one line, every run of white space (new lines
    /// included) one space, shortened at a word with "…" past ``maximumTitleLength``, as the
    /// Share extension shortens a title. `nil` for blank text.
    ///
    /// One line rather than the Share extension's title and notes: Quick Add, which the service
    /// opens so the task can be checked before it is added, has a title only.
    public static func serviceTitle(_ text: String) -> String? {
        oneLine(text).map { shortened($0).0 }
    }
}
