// Snapshot tests for iPhone Duo (issue #187): the Today list and the row with the
// longest metadata on the cover display (folded, 466 × 678 pt) and the inner display
// (open, 951 × 669 pt). The iPhone Duo simulator only shows the folded state, so the
// open state is covered here. Same pinned simulator and recording rules as
// ComponentSnapshotTests.swift (docs/workflow.md, "Snapshot tests"); the display size
// and size classes are set by the test, not taken from the simulator.
//
// iOS simulator only. On Linux and macOS this file compiles to nothing.

#if os(iOS)
import OpenTodoFixtures
import SnapshotTesting
import SwiftUI
import Testing
import UIKit
@testable import OpenTodoDesignSystem

@MainActor
@Suite("iPhone Duo snapshots", .serialized)
struct DuoSnapshotTests {
    // `nonisolated`: `@Test(arguments:)` reads these outside the main actor.
    nonisolated static let displays = DuoDisplay.allCases
    /// Light and dark at the default text size, and the stress case (AX5, increased
    /// contrast, Reduce Transparency).
    nonisolated static let variants: [PreviewVariant] = [
        .standard, PreviewVariant(colorScheme: .dark), PreviewVariant.extremes[0],
    ]

    @Test("Today on iPhone Duo", arguments: displays, variants)
    func todayOnDuo(_ display: DuoDisplay, _ variant: PreviewVariant) {
        snapshotScreen(TodayGallery(), display, variant)
    }

    @Test("Today on iPhone Duo in German", arguments: displays)
    func todayOnDuoGerman(_ display: DuoDisplay) {
        snapshotScreen(TodayGallery(language: .german), display, .standard, suffix: "de")
    }

    @Test("TaskRow with long metadata at iPhone Duo widths", arguments: displays, variants)
    func longMetadataRow(_ display: DuoDisplay, _ variant: PreviewVariant) {
        snapshotRow(LongMetadataRowGallery(), display, variant)
    }

    @Test("TaskRow with long metadata at iPhone Duo widths in German", arguments: displays, PreviewVariant.extremes)
    func longMetadataRowGerman(_ display: DuoDisplay, _ variant: PreviewVariant) {
        snapshotRow(LongMetadataRowGallery(language: .german), display, variant, suffix: "de")
    }

    // MARK: Helpers

    /// The whole display: a fixed size, as a window of that size shows it.
    private func snapshotScreen(
        _ view: some View,
        _ display: DuoDisplay,
        _ variant: PreviewVariant,
        suffix: String? = nil,
        fileID: StaticString = #fileID,
        filePath: StaticString = #filePath,
        testName: String = #function,
        line: UInt = #line,
        column: UInt = #column
    ) {
        let content = view
            .duoSizeClasses(display)
            .previewVariant(variant)
        assertSnapshot(
            of: content,
            as: .image(
                layout: .fixed(width: display.size.width, height: display.size.height),
                traits: traits(variant, display)),
            named: name(display, variant, suffix),
            fileID: fileID,
            file: filePath,
            testName: testName,
            line: line,
            column: column
        )
    }

    /// A row at the display's full width, as tall as its content (as in
    /// ComponentSnapshotTests).
    private func snapshotRow(
        _ view: some View,
        _ display: DuoDisplay,
        _ variant: PreviewVariant,
        suffix: String? = nil,
        fileID: StaticString = #fileID,
        filePath: StaticString = #filePath,
        testName: String = #function,
        line: UInt = #line,
        column: UInt = #column
    ) {
        let content = view
            .padding()
            .frame(width: display.size.width)
            .fixedSize(horizontal: false, vertical: true)
            .duoSizeClasses(display)
            .previewVariant(variant)
        assertSnapshot(
            of: content,
            as: .image(layout: .sizeThatFits, traits: traits(variant, display)),
            named: name(display, variant, suffix),
            fileID: fileID,
            file: filePath,
            testName: testName,
            line: line,
            column: column
        )
    }

    private func name(_ display: DuoDisplay, _ variant: PreviewVariant, _ suffix: String?) -> String {
        [display.description, variant.description, suffix].compactMap { $0 }.joined(separator: "-")
    }

    private func traits(_ variant: PreviewVariant, _ display: DuoDisplay) -> UITraitCollection {
        variant.traits.modifyingTraits { traits in
            traits.horizontalSizeClass = display.horizontalSizeClass == .regular ? .regular : .compact
            traits.verticalSizeClass = display.verticalSizeClass == .regular ? .regular : .compact
        }
    }
}
#endif
