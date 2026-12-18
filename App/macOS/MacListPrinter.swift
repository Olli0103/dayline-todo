#if os(macOS)
import AppKit
import OpenTodoDesignSystem

/// File › Print (⌘P) for a window's list (audit F-20): ``TaskPrintout`` laid out as text and
/// handed to the system's print panel as a sheet of the window.
///
/// The page: the list's title and subtitle, each section's heading, and a line per task with
/// an empty box (a filled one for a completed task), the title, and the due date and project
/// in grey after it. Subtasks are indented under their task; a long title wraps under its own
/// first word, not under the box. Black on white whatever the window's appearance, in the
/// system font at print sizes. An `NSTextView` the width of the paper's printable area does
/// the pagination, so a task is never cut across pages in the middle of a line, and the
/// system's header and footer add the job title, the date and "Page 1 of 3".
@MainActor
enum MacListPrinter {
    /// Shows the print panel for `printout`, as a sheet of `window` when there is one.
    static func print(_ printout: TaskPrintout, in window: NSWindow?) {
        let info = (NSPrintInfo.shared.copy() as? NSPrintInfo) ?? NSPrintInfo()
        info.horizontalPagination = .fit
        info.verticalPagination = .automatic
        info.isHorizontallyCentered = false
        info.isVerticallyCentered = false
        info.topMargin = 54
        info.bottomMargin = 54
        info.leftMargin = 54
        info.rightMargin = 54
        info.dictionary()[NSPrintInfo.AttributeKey.headerAndFooter] = true

        let width = max(info.paperSize.width - info.leftMargin - info.rightMargin, 200)
        let view = NSTextView(frame: NSRect(x: 0, y: 0, width: width, height: 1))
        view.isEditable = false
        view.drawsBackground = false
        view.textContainerInset = .zero
        view.textContainer?.lineFragmentPadding = 0
        view.textStorage?.setAttributedString(text(for: printout))
        view.sizeToFit()

        let operation = NSPrintOperation(view: view, printInfo: info)
        operation.jobTitle = printout.title
        operation.showsPrintPanel = true
        operation.showsProgressPanel = true
        operation.printPanel.options.insert([.showsPaperSize, .showsOrientation, .showsScaling])
        if let window {
            operation.runModal(for: window, delegate: nil, didRun: nil, contextInfo: nil)
        } else {
            operation.run()
        }
    }

    // MARK: - Layout

    /// The indent of one outline level, and where a row's title starts after its box.
    private static let levelIndent: CGFloat = 18
    private static let boxWidth: CGFloat = 16

    /// The printout as attributed text: what goes on the pages.
    static func text(for printout: TaskPrintout) -> NSAttributedString {
        let text = NSMutableAttributedString()
        text.append(
            paragraph(printout.title, font: .systemFont(ofSize: 18, weight: .bold), spacingAfter: 2))
        if let subtitle = printout.subtitle, !subtitle.isEmpty {
            text.append(paragraph(subtitle, font: .systemFont(ofSize: 11), color: secondary, spacingAfter: 0))
        }
        if printout.isEmpty {
            text.append(
                paragraph(
                    String(localized: "No tasks", table: "Mac"), font: .systemFont(ofSize: 11), color: secondary,
                    spacingBefore: 14, spacingAfter: 0))
        }
        for section in printout.sections {
            if let heading = section.heading, !heading.isEmpty {
                text.append(
                    paragraph(
                        heading, font: .systemFont(ofSize: 13, weight: .semibold), spacingBefore: 14,
                        spacingAfter: 4))
            } else {
                text.append(paragraph("", font: .systemFont(ofSize: 6), spacingAfter: 0))
            }
            for row in section.rows {
                text.append(self.row(row))
            }
        }
        return text
    }

    private static func row(_ row: TaskPrintout.Row) -> NSAttributedString {
        let indent = CGFloat(row.depth) * levelIndent
        let style = NSMutableParagraphStyle()
        style.firstLineHeadIndent = indent
        // A wrapped title lines up with the title, not with the box.
        style.headIndent = indent + boxWidth
        style.tabStops = [NSTextTab(textAlignment: .left, location: indent + boxWidth)]
        style.paragraphSpacing = 3
        style.lineBreakMode = .byWordWrapping

        let body = NSFont.systemFont(ofSize: 11)
        let line = NSMutableAttributedString(
            string: (row.isCompleted ? "☑" : "☐") + "\t",
            attributes: [.font: body, .foregroundColor: secondary, .paragraphStyle: style])
        var titleAttributes: [NSAttributedString.Key: Any] = [
            .font: row.isTitleEncrypted ? NSFont.systemFont(ofSize: 11).italic : body,
            .foregroundColor: row.isCompleted ? secondary : primary,
            .paragraphStyle: style,
        ]
        if row.isCompleted { titleAttributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
        line.append(NSAttributedString(string: row.title, attributes: titleAttributes))
        if !row.details.isEmpty {
            line.append(
                NSAttributedString(
                    string: "   " + row.details.joined(separator: " · "),
                    attributes: [
                        .font: NSFont.systemFont(ofSize: 9.5), .foregroundColor: secondary, .paragraphStyle: style,
                    ]))
        }
        line.append(NSAttributedString(string: "\n", attributes: [.font: body, .paragraphStyle: style]))
        return line
    }

    private static func paragraph(
        _ string: String, font: NSFont, color: NSColor = primary, spacingBefore: CGFloat = 0, spacingAfter: CGFloat
    ) -> NSAttributedString {
        let style = NSMutableParagraphStyle()
        style.paragraphSpacingBefore = spacingBefore
        style.paragraphSpacing = spacingAfter
        return NSAttributedString(
            string: string + "\n", attributes: [.font: font, .foregroundColor: color, .paragraphStyle: style])
    }

    /// Paper is white whatever the window's appearance: fixed colours, not the dynamic ones.
    private static let primary = NSColor.black
    private static let secondary = NSColor(white: 0.38, alpha: 1)
}

extension NSFont {
    /// The same font in italics, for the encrypted title's placeholder.
    fileprivate var italic: NSFont {
        NSFontManager.shared.convert(self, toHaveTrait: .italicFontMask)
    }
}
#endif
