import Foundation
import Testing
@testable import OpenTodoDesignSystem

/// A chip is a capsule on one line and a rounded rectangle on several (issue #428).
@Suite("Chip outline")
struct ChipOutlineTests {
    /// iPhone's chip height and the line of its text at the default size.
    static let minimumHeight: CGFloat = 44
    static let defaultLine: CGFloat = 20
    /// The line of the chip's text at the largest accessibility size, as the chip
    /// estimates it; the text's own line there is a little shorter (about 59 pt).
    static let largestLine: CGFloat = 65

    @Test("One line is as tall as the touch target, or as the text where that is taller")
    func oneLineHeight() {
        #expect(ChipOutline.oneLineHeight(minimumHeight: 44, lineHeight: Self.defaultLine) == 44)
        #expect(ChipOutline.oneLineHeight(minimumHeight: 44, lineHeight: Self.largestLine) == 65)
        // The Mac's smaller chip.
        #expect(ChipOutline.oneLineHeight(minimumHeight: 28, lineHeight: Self.defaultLine) == 28)
    }

    @Test("A one-line chip is a capsule")
    func capsule() {
        let oneLine = ChipOutline.oneLineHeight(minimumHeight: Self.minimumHeight, lineHeight: Self.defaultLine)
        #expect(!ChipOutline.isMultiline(height: 44, oneLineHeight: oneLine))
        #expect(ChipOutline.cornerRadius(height: 44, oneLineHeight: oneLine) == 22)
        // Rounding of the layout does not make it a rectangle.
        #expect(!ChipOutline.isMultiline(height: 44.3, oneLineHeight: oneLine))
    }

    @Test("A one-line chip at the largest text size is still a capsule")
    func capsuleAtLargestSize() {
        let oneLine = ChipOutline.oneLineHeight(minimumHeight: Self.minimumHeight, lineHeight: Self.largestLine)
        // One line of about 59 pt is below the estimate: half its own height.
        #expect(!ChipOutline.isMultiline(height: 59, oneLineHeight: oneLine))
        #expect(ChipOutline.cornerRadius(height: 59, oneLineHeight: oneLine) == 29.5)
    }

    @Test("A wrapped chip keeps the one-line capsule's corners")
    func roundedRectangle() {
        let oneLine = ChipOutline.oneLineHeight(minimumHeight: Self.minimumHeight, lineHeight: Self.defaultLine)
        // Two lines of 20 pt would still fit the touch target; three do not.
        #expect(!ChipOutline.isMultiline(height: 44, oneLineHeight: oneLine))
        #expect(ChipOutline.isMultiline(height: 60, oneLineHeight: oneLine))
        #expect(ChipOutline.cornerRadius(height: 60, oneLineHeight: oneLine) == 22)
        #expect(ChipOutline.cornerRadius(height: 240, oneLineHeight: oneLine) == 22)
    }

    @Test("Two and four lines at the largest text size are rounded rectangles")
    func wrappedAtLargestSize() {
        let oneLine = ChipOutline.oneLineHeight(minimumHeight: Self.minimumHeight, lineHeight: Self.largestLine)
        for height: CGFloat in [118, 236] {
            #expect(ChipOutline.isMultiline(height: height, oneLineHeight: oneLine))
            #expect(ChipOutline.cornerRadius(height: height, oneLineHeight: oneLine) == 32.5)
            // Never the tall pill of a capsule.
            #expect(ChipOutline.cornerRadius(height: height, oneLineHeight: oneLine) < height / 2)
        }
    }

    @Test("An empty rectangle has no radius below zero")
    func empty() {
        #expect(ChipOutline.cornerRadius(height: 0, oneLineHeight: 44) == 0)
        #expect(ChipOutline.cornerRadius(height: -1, oneLineHeight: 44) == 0)
    }
}
