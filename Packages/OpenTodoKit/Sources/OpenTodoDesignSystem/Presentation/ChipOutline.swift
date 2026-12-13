import Foundation

/// The outline of a property chip (issue #428): a capsule while its text is on one line,
/// a rounded rectangle once the text wraps. A capsule around several lines is a tall
/// pill whose curve cuts into the first and last line (the When suggestion at the
/// largest text size, "Wann festlegen: Freitag, 14:00?" on four lines).
///
/// The corners keep the radius of the one-line capsule, so a wrapped chip beside a
/// one-line chip has the same corners, and a chip that grows from one line to two
/// changes its outline without a jump.
public enum ChipOutline {
    /// How much taller than one line a chip may measure and still count as one line:
    /// room for rounding.
    public static let tolerance: CGFloat = 0.5

    /// The height of a chip whose text is on one line: the chip's minimum height, or the
    /// text's line where that is taller (the accessibility text sizes).
    ///
    /// - Parameters:
    ///   - minimumHeight: The chip's minimum height (`ChipMetrics.height`).
    ///   - lineHeight: The height of one line of the chip's text at the current text
    ///     size, or an upper bound of it.
    public static func oneLineHeight(minimumHeight: CGFloat, lineHeight: CGFloat) -> CGFloat {
        max(minimumHeight, lineHeight)
    }

    /// Whether a chip of `height` holds more than one line of text.
    public static func isMultiline(height: CGFloat, oneLineHeight: CGFloat) -> Bool {
        height > oneLineHeight + tolerance
    }

    /// The corner radius of a chip of `height`: half the height for a one-line chip (a
    /// capsule), half the one-line height for a taller one.
    public static func cornerRadius(height: CGFloat, oneLineHeight: CGFloat) -> CGFloat {
        max(0, min(height, oneLineHeight) / 2)
    }
}
