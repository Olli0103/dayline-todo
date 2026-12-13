// Snapshot tests of every design-system component over the accessibility matrix
// (PreviewVariant.all: light/dark × default/AX5 text × standard/increased contrast ×
// transparency on/off), plus German at the extremes, the task row with Differentiate
// Without Color (PreviewVariant.withoutColor), in the lists that name a day or a
// project (TaskRowContext), and with time sectors (issue #188, TimeSectorRowGallery).
//
// iOS simulator only. On Linux and macOS this file compiles to nothing.
//
// Reference images live in __Snapshots__/ComponentSnapshotTests/. When a reference is
// missing, swift-snapshot-testing records it and fails the test once (its default
// `.missing` record mode); the next run compares against it. Record and review
// references on purpose, on the simulator CI uses, and never re-record just to make a
// failing test pass (docs/workflow.md). Recorded in CI on the pinned simulator
// "iPhone 17", iOS 27.0, language en / region en_US (docs/workflow.md, "Snapshot tests";
// recorded with Xcode 27.0, still matching with Xcode 27.2), at display scale 2 (set
// below) and content width 390 pt.

#if os(iOS)
import OpenTodoFixtures
import OpenTodoModel
import SnapshotTesting
import SwiftUI
import Testing
import UIKit
@testable import OpenTodoDesignSystem

@MainActor
@Suite("Component snapshots", .serialized)
struct ComponentSnapshotTests {
    // `nonisolated`: `@Test(arguments:)` reads these outside the main actor.
    nonisolated static let matrix = PreviewVariant.all
    nonisolated static let germanVariants = [PreviewVariant.standard] + PreviewVariant.extremes

    @Test("TaskRow", arguments: matrix)
    func taskRow(_ variant: PreviewVariant) {
        snapshot(TaskRowGallery(), variant)
    }

    @Test("TaskRow in German", arguments: germanVariants)
    func taskRowGerman(_ variant: PreviewVariant) {
        snapshot(TaskRowGallery(language: .german), variant, suffix: "de")
    }

    @Test("TaskRow with Differentiate Without Color", arguments: PreviewVariant.withoutColor)
    func taskRowWithoutColor(_ variant: PreviewVariant) {
        snapshot(TaskRowGallery(), variant)
    }

    @Test("TaskRow in Today, a project and an Upcoming day", arguments: FixtureLanguage.allCases)
    func taskRowContexts(_ language: FixtureLanguage) {
        snapshot(TaskRowContextGallery(language: language), .standard, suffix: language.rawValue)
    }

    /// The notes preview under the title (owner decision of 2026-12-11): Markdown as plain
    /// text, one line cut at its end, and no line for a task without notes.
    @Test("TaskRow with a notes preview", arguments: germanVariants, FixtureLanguage.allCases)
    func taskRowNotesPreview(_ variant: PreviewVariant, _ language: FixtureLanguage) {
        snapshot(TaskRowNotesGallery(language: language), variant, suffix: language.rawValue)
    }

    /// A row never shows an encrypted title's stored value: a lock and "Encrypted title".
    @Test("TaskRow with an encrypted title", arguments: germanVariants, FixtureLanguage.allCases)
    func taskRowEncryptedTitle(_ variant: PreviewVariant, _ language: FixtureLanguage) {
        snapshot(TaskRowEncryptedGallery(language: language), variant, suffix: language.rawValue)
    }

    /// A task's notes formatted for reading (issue #391) and the placeholders of an
    /// encrypted title and note (issue #401).
    @Test("Formatted notes", arguments: germanVariants, FixtureLanguage.allCases)
    func formattedNotes(_ variant: PreviewVariant, _ language: FixtureLanguage) {
        snapshot(FormattedNotesGallery(language: language), variant, suffix: language.rawValue)
    }

    @Test("TaskRow with time sectors", arguments: matrix)
    func taskRowSectors(_ variant: PreviewVariant) {
        snapshot(TimeSectorRowGallery(), variant)
    }

    @Test("TaskRow with time sectors in German", arguments: germanVariants)
    func taskRowSectorsGerman(_ variant: PreviewVariant) {
        snapshot(TimeSectorRowGallery(language: .german), variant, suffix: "de")
    }

    @Test("ListHeading in a list header", arguments: germanVariants, FixtureLanguage.allCases)
    func listHeading(_ variant: PreviewVariant, _ language: FixtureLanguage) {
        let german = language == .german
        snapshot(
            List {
                Section {
                    Text(verbatim: german ? "Entwurf prüfen" : "Review draft")
                } header: {
                    ListHeading(
                        Text(verbatim: german ? "Überfällig" : "Overdue"),
                        detail: Text(verbatim: german ? "12. März" : "12 Mar"))
                }
            }
            .listStyle(.plain)
            .frame(height: 310),
            variant, suffix: language.rawValue)
    }

    @Test("Project progress at zero, partway and complete", arguments: germanVariants)
    func projectProgressRing(_ variant: PreviewVariant) {
        snapshot(
            HStack(spacing: Spacing.l) {
                ProjectProgressRing(color: "#126BB9", progress: 0)
                ProjectProgressRing(color: "#FACC15", progress: 0.4)
                ProjectProgressRing(color: "#FFFFFF", progress: 0.72)
                ProjectProgressRing(color: "#156F35", progress: 1)
            },
            variant)
    }

    @Test("Chip", arguments: matrix)
    func chip(_ variant: PreviewVariant) {
        snapshot(ChipGallery(), variant)
    }

    @Test("CompletionButton", arguments: matrix)
    func completionButton(_ variant: PreviewVariant) {
        snapshot(CompletionButtonGallery(), variant, width: nil)
    }

    @Test("DueLabel", arguments: matrix)
    func dueLabel(_ variant: PreviewVariant) {
        snapshot(DueLabelGallery(), variant)
    }

    @Test("DueLabel in German", arguments: germanVariants)
    func dueLabelGerman(_ variant: PreviewVariant) {
        snapshot(DueLabelGallery(language: .german), variant, suffix: "de")
    }

    @Test("SyncStatusBadge", arguments: matrix)
    func syncStatusBadge(_ variant: PreviewVariant) {
        snapshot(SyncStatusBadgeGallery(), variant)
    }

    @Test("EmptyState Today", arguments: matrix)
    func emptyStateToday(_ variant: PreviewVariant) {
        snapshot(EmptyStateGallery(kind: .today), variant)
    }

    @Test("EmptyState Inbox", arguments: matrix)
    func emptyStateInbox(_ variant: PreviewVariant) {
        snapshot(EmptyStateGallery(kind: .inbox), variant)
    }

    @Test("EmptyState in German", arguments: germanVariants)
    func emptyStateGerman(_ variant: PreviewVariant) {
        snapshot(EmptyStateGallery(kind: .today, language: .german), variant, suffix: "de-today")
        snapshot(EmptyStateGallery(kind: .inbox, language: .german), variant, suffix: "de-inbox")
    }

    @Test("TaskRowPlaceholder", arguments: matrix)
    func taskRowPlaceholder(_ variant: PreviewVariant) {
        snapshot(TaskRowPlaceholderGallery(), variant)
    }

    @Test("ErrorBanner", arguments: matrix)
    func errorBanner(_ variant: PreviewVariant) {
        snapshot(ErrorBannerGallery(), variant)
    }

    @Test("ErrorBanner for every error", arguments: Gallery.errors.indices)
    func errorBannerEveryError(_ index: Int) {
        let error = Gallery.errors[index]
        for variant in [PreviewVariant.standard, PreviewVariant.extremes[0]] {
            snapshot(ErrorBannerGallery(errors: [error]), variant, suffix: "error\(index)")
        }
    }

    @Test("ErrorBanner in German", arguments: germanVariants)
    func errorBannerGerman(_ variant: PreviewVariant) {
        snapshot(ErrorBannerGallery(language: .german), variant, suffix: "de")
    }

    @Test("ErrorBanner for the storage notices, English and German")
    func storageNotices() {
        snapshot(StorageNoticeGallery(), .standard)
        snapshot(StorageNoticeGallery(language: .german), .standard, suffix: "de")
    }

    @Test("QuickAddField", arguments: matrix)
    func quickAddField(_ variant: PreviewVariant) {
        snapshot(QuickAddFieldGallery(), variant)
    }

    @Test("Comment thread", arguments: matrix)
    func commentThread(_ variant: PreviewVariant) {
        snapshot(CommentThreadGallery(), variant)
    }

    @Test("Comment thread in German", arguments: germanVariants)
    func commentThreadGerman(_ variant: PreviewVariant) {
        snapshot(CommentThreadGallery(language: .german), variant, suffix: "de")
    }

    @Test("Comment composer", arguments: matrix)
    func commentComposer(_ variant: PreviewVariant) {
        snapshot(CommentComposerGallery(), variant)
    }

    @Test("Comment composer in German", arguments: germanVariants)
    func commentComposerGerman(_ variant: PreviewVariant) {
        snapshot(CommentComposerGallery(language: .german), variant, suffix: "de")
    }

    // MARK: Helpers

    private func snapshot(
        _ view: some View,
        _ variant: PreviewVariant,
        width: CGFloat? = Gallery.width,
        suffix: String? = nil,
        fileID: StaticString = #fileID,
        filePath: StaticString = #filePath,
        testName: String = #function,
        line: UInt = #line,
        column: UInt = #column
    ) {
        // `.sizeThatFits` measures the view with a zero-size proposal, so without
        // `fixedSize` multi-line text gets one line and is truncated. A list or scroll
        // view proposes the width and no height; `fixedSize(vertical:)` does the same.
        // Without a width, the view gets its ideal width too.
        let content = view
            .padding()
            .frame(width: width)
            .fixedSize(horizontal: width == nil, vertical: true)
            .previewVariant(variant)
        let name = [variant.description, suffix].compactMap { $0 }.joined(separator: "-")
        assertSnapshot(
            of: content,
            as: .image(layout: .sizeThatFits, traits: variant.traits),
            named: name,
            fileID: fileID,
            file: filePath,
            testName: testName,
            line: line,
            column: column
        )
    }
}

extension PreviewVariant {
    /// The same settings as UIKit traits, so dynamic system colours and fonts resolve
    /// exactly as on a device with these settings.
    @MainActor var traits: UITraitCollection {
        UITraitCollection { traits in
            traits.userInterfaceStyle = colorScheme == .dark ? .dark : .light
            traits.preferredContentSizeCategory = dynamicTypeSize == PreviewVariant.largestTextSize
                ? .accessibilityExtraExtraExtraLarge
                : .large
            traits.accessibilityContrast = increasedContrast ? .high : .normal
            traits.displayScale = 2
        }
    }
}
#endif
