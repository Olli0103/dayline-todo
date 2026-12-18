import OpenTodoFixtures
import OpenTodoModel
import OpenTodoWatchBridge
import SnapshotTesting
import SwiftUI
import Testing
import UIKit
import WidgetKit
@testable import OpenTodoWatch

/// The complications and the Smart Stack card (audit G-20), each family in its frame on the
/// smallest and the largest display, as the complication extension draws them
/// (`TodayComplicationContent`, `DueTaskCardContent`; the extension hosts no tests). One gallery
/// per state, display, variant and language. The outline marks each family's size; the corner's
/// curved label, which only the watch face draws, is drawn straight under it.
@MainActor
struct WatchComplicationSnapshotTests {
    enum State: String, CaseIterable {
        /// The sample tasks as an account's Today, with one overdue and one due at a time.
        case today
        /// Nothing open today.
        case allDone
        /// Signed out on the iPhone, or its sample data.
        case signIn
        /// Before the first Today, or past the days it covers.
        case openPhone
    }

    /// At the default text size, at a large accessibility size, and in Always On (default
    /// size), where the titles are redacted.
    enum Variant: String, CaseIterable {
        case regular = "default"
        case ax3
        case alwaysOn
    }

    @Test(arguments: State.allCases, WatchDisplay.allCases)
    func complications(_ state: State, _ display: WatchDisplay) {
        let locale = Locale(identifier: Bundle.main.preferredLocalizations.first ?? "en")
        let language = WatchFixtureFeed.language(for: locale)
        let now = Fixtures.referenceDate
        let calendar = Fixtures.referenceCalendar
        let (shown, card) = Self.display(for: state, language: language, now: now, calendar: calendar)
        let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("__Snapshots__/WatchComplicationSnapshotTests")
        for variant in Variant.allCases {
            let view = ComplicationGallery(display: shown, card: card, sizes: display)
                .environment(\.isLuminanceReduced, variant == .alwaysOn)
                .environment(\.dynamicTypeSize, variant == .ax3 ? .accessibility3 : .large)
                .environment(\.locale, locale)
                .environment(\.calendar, calendar)
                .environment(\.timeZone, calendar.timeZone)
            let name = [display.rawValue, variant.rawValue, language.rawValue].joined(separator: "-")
            if let failure = verifySnapshot(
                of: view, as: watchImage(size: display.gallery), named: name, snapshotDirectory: folder.path,
                testName: state.rawValue)
            {
                Issue.record(Comment(rawValue: failure))
            }
        }
    }

    /// What the complications show in `state`, and the task of the Smart Stack card.
    private static func display(
        for state: State, language: FixtureLanguage, now: Date, calendar: Calendar
    ) -> (WatchComplicationSnapshot.Display, WatchComplicationSnapshot.Item?) {
        switch state {
        case .today:
            var snapshot = WatchFixtureFeed.todaySnapshot(language: language, now: now, calendar: calendar)
            snapshot.accountKey = "fixture-account"
            let complication = WatchComplicationSnapshot(
                snapshot: snapshot, queue: WatchCommandQueue(), now: now, calendar: calendar)
            return (
                complication.display(at: now, calendar: calendar),
                complication.relevantTasks(now: now, calendar: calendar).first?.item
            )
        case .allDone:
            let day = WatchComplicationSnapshot.Day(
                day: CalendarDay(now, in: calendar), openCount: 0, next: [], scheduled: [])
            return (.day(day), nil)
        case .signIn:
            return (.signIn, nil)
        case .openPhone:
            return (.openPhone, nil)
        }
    }
}

extension WatchDisplay {
    // The families' sizes in points (Human Interface Guidelines, "Complications" and "Widgets":
    // 40 mm, and 45 mm for 46 mm where the guidelines list no 46 mm size).
    var circular: CGSize { self == .small ? CGSize(width: 42, height: 42) : CGSize(width: 50, height: 50) }
    var corner: CGSize { self == .small ? CGSize(width: 32, height: 32) : CGSize(width: 38, height: 38) }
    var rectangular: CGSize { self == .small ? CGSize(width: 162, height: 69) : CGSize(width: 193, height: 82) }
    var smartStack: CGSize { self == .small ? CGSize(width: 152, height: 69.5) : CGSize(width: 194, height: 80.5) }
    /// The gallery's canvas: every family with room around it.
    var gallery: CGSize { self == .small ? CGSize(width: 178, height: 300) : CGSize(width: 210, height: 340) }
}

/// Every family of the Today complication and the Smart Stack card, each in its frame.
private struct ComplicationGallery: View {
    let display: WatchComplicationSnapshot.Display
    let card: WatchComplicationSnapshot.Item?
    let sizes: WatchDisplay

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 12) {
                family(.accessoryCircular, size: sizes.circular)
                VStack(spacing: 2) {
                    family(.accessoryCorner, size: sizes.corner)
                    TodayComplicationContent.cornerLabel(for: display)
                        .font(.caption2)
                        .widgetAccentable()
                }
            }
            TodayComplicationContent(display: display, family: .accessoryInline)
                .lineLimit(1)
                .frame(width: sizes.rectangular.width, alignment: .leading)
                .outlined()
            family(.accessoryRectangular, size: sizes.rectangular)
            DueTaskCardContent(item: card, display: display)
                .padding(8)
                .frame(width: sizes.smartStack.width, height: sizes.smartStack.height)
                .background(.white.opacity(0.12), in: RoundedRectangle(cornerRadius: 16))
        }
        .padding(8)
    }

    private func family(_ family: WidgetFamily, size: CGSize) -> some View {
        TodayComplicationContent(display: display, family: family)
            .frame(width: size.width, height: size.height)
            .outlined()
    }
}

extension View {
    /// A thin outline of the family's frame, so its size shows in the picture.
    fileprivate func outlined() -> some View {
        overlay(Rectangle().strokeBorder(.gray.opacity(0.5), lineWidth: 1))
    }
}
