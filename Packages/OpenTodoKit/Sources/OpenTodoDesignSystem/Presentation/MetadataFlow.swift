import Foundation

/// How the items of a task row's metadata line (due date, deadline, project, labels,
/// priority, sync status) share lines (docs/design.md "Task row"). Pure, so the rule is
/// tested on Linux; ``MetadataFlowLayout`` applies it to the views.
///
/// - Items keep their order and are never squeezed below their one-line width: an item
///   that does not fit on the current line moves to the next line as a whole. A row
///   that squeezed its items broke words ("Thurs-day", "Deadline passed yester-day" on
///   iPhone Duo's 466 pt cover display, issue #187).
/// - An item wider than a whole line gets a line of its own; the item then shows its
///   short form or wraps between words (``TaskRow``).
/// - At accessibility text sizes (`stacked`) every item has a line of its own.
public enum MetadataFlow {
    /// Room for rounding: text widths are fractional, and an item that fits exactly
    /// must not move to the next line.
    static let tolerance = 0.5

    /// The items on each line, as ranges of item indices in order.
    ///
    /// - Parameters:
    ///   - itemWidths: Each item's width on one line (its ideal width).
    ///   - lineWidth: The width of a line; `.infinity` puts everything on one line
    ///     (unless `stacked`).
    ///   - spacing: The space between two items on a line.
    ///   - stacked: One item per line.
    public static func lines(
        itemWidths: [Double],
        lineWidth: Double,
        spacing: Double,
        stacked: Bool = false
    ) -> [Range<Int>] {
        var lines: [Range<Int>] = []
        var start = 0
        var used = 0.0
        for (index, width) in itemWidths.enumerated() {
            if index > start {
                let fits = used + spacing + width <= lineWidth + tolerance
                if stacked || !fits {
                    lines.append(start..<index)
                    start = index
                    used = width
                    continue
                }
                used += spacing + width
            } else {
                used = width
            }
        }
        if start < itemWidths.count {
            lines.append(start..<itemWidths.count)
        }
        return lines
    }
}
