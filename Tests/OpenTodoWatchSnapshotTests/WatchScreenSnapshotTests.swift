import OpenTodoFixtures
import OpenTodoModel
import OpenTodoWatchBridge
import SnapshotTesting
import SwiftUI
import Testing
import UIKit
@testable import OpenTodoWatch

@MainActor
struct WatchScreenSnapshotTests {
    enum Screen: String, CaseIterable {
        case today, detail, capture, confirmation, signedOut, allDone, overdue
        /// The review page of a dictation whose words named a date and a time (issue #350).
        case confirmationWithDate
    }

    /// Exercise the renderer and comparator independently of any recorded reference.
    @Test(arguments: WatchDisplay.allCases)
    func rendererRoundTrip(_ display: WatchDisplay) throws {
        let strategy: Snapshotting<Image, UIImage> = watchImage(on: display)
        var circle: UIImage?
        var square: UIImage?
        strategy.snapshot(Image(systemName: "circle.fill")).run { circle = $0 }
        strategy.snapshot(Image(systemName: "square.fill")).run { square = $0 }
        let image = try #require(circle)
        let other = try #require(square)
        #expect(image.cgImage?.width == Int(display.size.width * 2))
        #expect(image.cgImage?.height == Int(display.size.height * 2))
        let png = strategy.diffing.toData(image)
        #expect(!png.isEmpty)
        #expect(strategy.diffing.diffV2(image, strategy.diffing.fromData(png)) == nil)
        #expect(strategy.diffing.diffV2(image, other) != nil)
    }

    @Test(arguments: Screen.allCases, WatchDisplay.allCases)
    func screen(_ screen: Screen, _ display: WatchDisplay) throws {
        let locale = Locale(identifier: Bundle.main.preferredLocalizations.first ?? "en")
        let language = WatchFixtureFeed.language(for: locale)
        let now = Fixtures.referenceDate
        let calendar = Fixtures.referenceCalendar
        let fixture = WatchFixtureFeed.todaySnapshot(language: language, now: now, calendar: calendar)
        let taskID = Fixtures.SampleTask.callParents.id(language)
        let task = try #require(fixture.items.first { $0.id == taskID })
        let overdueID = Fixtures.SampleTask.renewPassport.id(language)
        let overdue = try #require(fixture.items.first { $0.id == overdueID })
        let snapshot: TodaySnapshot
        switch screen {
        case .signedOut:
            snapshot = .signedOut(at: now)
        case .today:
            snapshot = TodaySnapshot(generatedAt: now, items: fixture.items.filter { !$0.isOverdue })
        case .allDone:
            var completed = task
            completed.isCompleted = true
            completed.completedAt = now
            snapshot = TodaySnapshot(generatedAt: now, items: [completed])
        case .overdue:
            snapshot = TodaySnapshot(generatedAt: now, items: [overdue])
        default:
            snapshot = TodaySnapshot(generatedAt: now, items: [task])
        }
        let model = WatchTodayModel(
            store: .inMemory(snapshot: snapshot, calendar: calendar, now: { now }), link: SimulatedPhoneLink())
        let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("__Snapshots__/WatchScreenSnapshotTests")
        for size in [DynamicTypeSize.large, .accessibility3] {
            let view = content(for: screen, model: model, task: task)
                .padding(.horizontal, 8)
                .environment(\.dynamicTypeSize, size)
                .environment(\.locale, locale)
                .environment(\.calendar, calendar)
                .environment(\.timeZone, calendar.timeZone)
                .environment(\.watchReferenceTime, now)
            let name = [display.rawValue, size.isAccessibilitySize ? "ax3" : "default", language.rawValue]
                .joined(separator: "-")
            if let failure = verifySnapshot(
                of: view, as: watchImage(on: display), named: name, snapshotDirectory: folder.path,
                testName: screen.rawValue)
            {
                Issue.record(Comment(rawValue: failure))
            }
        }
    }

    @ViewBuilder
    private func content(for screen: Screen, model: WatchTodayModel, task: TodaySnapshot.Item) -> some View {
        switch screen {
        // ImageRenderer draws nothing for a ScrollView: the detail and the review page
        // are drawn as what they scroll.
        case .detail:
            WatchTaskDetailContent(model: model, taskID: task.id)
        case .capture:
            WatchCaptureEntry { _ in }
        case .confirmation:
            WatchCaptureConfirmationContent(title: task.title) {}
        case .confirmationWithDate:
            // "… tomorrow at 3pm", as the Watch read it at the reference time.
            let dictation = model.dictation(task.title + " tomorrow 15:00")
            WatchCaptureConfirmationContent(title: dictation.title, due: dictation.due, removeDate: {}, add: {})
        case .today, .signedOut, .allDone, .overdue:
            // ImageRenderer draws SwiftUI content. Unwrap the production List's sections
            // so system list hosting and navigation chrome do not become placeholders.
            VStack(alignment: .leading, spacing: 6) {
                ForEach(sections: WatchTodayView(model: model).sections) { section in
                    section.header.font(.headline)
                    ForEach(subviews: section.content) { row in
                        row.padding(6)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(.quaternary, in: RoundedRectangle(cornerRadius: 10))
                    }
                    section.footer.font(.footnote).foregroundStyle(.secondary)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .buttonStyle(.plain)
        }
    }
}
