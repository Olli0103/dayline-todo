import Foundation

/// The date under a list's large title (Today: "Wednesday, 11 March").
///
/// The title's subtitle is one line that the system cuts at its end. At the accessibility
/// text sizes a long weekday and month no longer fit it ("Samstag, 12. Dezem…" on an
/// iPhone at the largest size, issue #409), so there the weekday and the month are
/// abbreviated ("Sa. 12. Dez.", "Sat, Dec 12"): a shorter date instead of a word cut in
/// the middle. VoiceOver reads the full date at every size (``full``).
///
/// The styles carry no locale: the view's `Text` formats them in its environment's locale,
/// so the order and punctuation follow the region (the 12 before "Dec" in English with a German
/// region) and the names follow the language.
public enum HeaderDateFormat {
    /// "Wednesday, 11 March": the weekday, day and month in full.
    public static let full = Date.FormatStyle.dateTime.weekday(.wide).day().month(.wide)

    /// "Wed, 11 Mar": the weekday and month abbreviated.
    public static let abbreviated = Date.FormatStyle.dateTime.weekday(.abbreviated).day().month(.abbreviated)

    /// The style a header shows: ``abbreviated`` at an accessibility text size, ``full``
    /// otherwise.
    public static func style(isAccessibilitySize: Bool) -> Date.FormatStyle {
        isAccessibilitySize ? abbreviated : full
    }
}
