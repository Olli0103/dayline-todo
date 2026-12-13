#if DEBUG && canImport(SwiftUI) && os(iOS)
import Foundation
import OpenTodoFixtures
import OpenTodoModel
import SwiftUI

/// iPhone Duo's two displays (issue #187), for the previews and snapshot tests of the
/// Today list and a row with long metadata. The simulator (Xcode 27.2) shows only the
/// folded state, so the open state is checked here.
///
/// The size classes are an assumption until checked on a device: compact width folded
/// like an iPhone in portrait; regular width and height open, as Apple asks the inner
/// display to look like a natural extension of the iPad layout.
enum DuoDisplay: String, CaseIterable, Sendable, CustomStringConvertible {
    /// The cover display: 466 × 678 pt.
    case folded
    /// The inner display: 951 × 669 pt, wider than tall.
    case open

    var size: CGSize {
        switch self {
        case .folded: CGSize(width: 466, height: 678)
        case .open: CGSize(width: 951, height: 669)
        }
    }

    var horizontalSizeClass: UserInterfaceSizeClass {
        switch self {
        case .folded: .compact
        case .open: .regular
        }
    }

    var verticalSizeClass: UserInterfaceSizeClass { .regular }

    var description: String { "duo-\(rawValue)" }
}

extension Gallery {
    /// A row with every metadata item, the longest of each: a weekday ("Friday"), a
    /// passed deadline, a long project name, three labels and a pending change. On
    /// main this row broke "Thurs-day" and "Deadline passed yester-day" at 466 pt.
    static func longMetadataRow(_ language: FixtureLanguage) -> Row? {
        // Due in two days (Friday 13 March), deadline yesterday (fixture).
        guard var task = Gallery.task(.cancelMembership, language) else { return nil }
        task.syncState = .notSynced
        task.priority = 2
        let project = switch language {
        case .english: "Household paperwork and garden"
        case .german: "Haushaltspapierkram und Garten"
        }
        return Row(task: task, projectName: project, projectColor: "#4f8a3c", labelNames: labelNames(language).more)
    }

    /// The headings of the Today list. The app owns these strings (App/Shared
    /// Localizable); the gallery only needs them in its two fixture languages.
    static func todayHeadings(_ language: FixtureLanguage) -> [TodayGroup: String] {
        switch language {
        case .english: [.overdue: "Overdue", .today: "Today", .evening: "This Evening"]
        case .german: [.overdue: "Überfällig", .today: "Heute", .evening: "Heute Abend"]
        }
    }
}

/// The Today list as the iPhone app composes it from design-system parts: a plain list
/// under the large title "Today", Overdue, the day's tasks and This Evening
/// (``TodayBucketing/buckets(for:now:calendar:)``), rows in the Today context. The tab
/// bar and the bottom accessory are the system's and the app's, not part of it.
struct TodayGallery: View {
    var language: FixtureLanguage = .english

    /// One group of the list: its heading and its rows.
    private struct ListGroup: Identifiable {
        var id: TodayGroup
        var heading: String
        var rows: [Gallery.Row]
    }

    private var groups: [ListGroup] {
        let data = Fixtures.sample(language, now: Gallery.now, calendar: Gallery.calendar)
        let projects = Dictionary(uniqueKeysWithValues: data.projects.map { ($0.id, $0) })
        let buckets = TodayBucketing.buckets(for: data.tasks, now: Gallery.now, calendar: Gallery.calendar)
        let headings = Gallery.todayHeadings(language)
        let byGroup: [(TodayGroup, [TaskItem])] = [
            (.overdue, buckets.overdue), (.today, buckets.today), (.evening, buckets.evening),
        ]
        return byGroup.compactMap { (group, tasks) -> ListGroup? in
            guard !tasks.isEmpty else { return nil }
            let rows = tasks.map { task in
                let project = task.projectID.flatMap { projects[$0] }
                return Gallery.Row(task: task, projectName: project?.name, projectColor: project?.color)
            }
            return ListGroup(id: group, heading: headings[group] ?? "", rows: rows)
        }
    }

    var body: some View {
        NavigationStack {
            List {
                ForEach(groups) { group in
                    Section {
                        ForEach(group.rows, id: \.task.id) { row in
                            TaskRow(
                                task: row.task, projectName: row.projectName, projectColor: row.projectColor,
                                context: group.id == .overdue ? .overdueGroup : .today, now: Gallery.now,
                                onToggleCompletion: {}, onRetrySync: {})
                                .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
                        }
                    } header: {
                        ListHeading(Text(verbatim: group.heading))
                    }
                }
            }
            .listStyle(.plain)
            .navigationTitle(Text(verbatim: Localizer(locale: Gallery.locale(language))(.today)))
        }
        .galleryContext(language)
    }
}

/// The row with the longest metadata (``Gallery/longMetadataRow(_:)``).
struct LongMetadataRowGallery: View {
    var language: FixtureLanguage = .english

    var body: some View {
        if let row = Gallery.longMetadataRow(language) {
            TaskRow(
                task: row.task, projectName: row.projectName, projectColor: row.projectColor,
                labelNames: row.labelNames, now: Gallery.now,
                onToggleCompletion: {}, onRetrySync: {})
                .galleryContext(language)
        }
    }
}

extension View {
    /// The size classes of `display`, for previews.
    func duoSizeClasses(_ display: DuoDisplay) -> some View {
        self
            .environment(\.horizontalSizeClass, display.horizontalSizeClass)
            .environment(\.verticalSizeClass, display.verticalSizeClass)
    }
}

// MARK: - Previews

#Preview("Today · iPhone Duo folded", traits: .fixedLayout(width: 466, height: 678)) {
    TodayGallery().duoSizeClasses(.folded)
}

#Preview("Today · iPhone Duo open", traits: .fixedLayout(width: 951, height: 669)) {
    TodayGallery().duoSizeClasses(.open)
}

#Preview("Today · iPhone Duo folded · German · AX5", traits: .fixedLayout(width: 466, height: 678)) {
    TodayGallery(language: .german)
        .duoSizeClasses(.folded)
        .previewVariant(PreviewVariant.extremes[0])
}

#Preview("Long metadata · iPhone Duo widths") {
    ScrollView {
        VStack(alignment: .leading, spacing: 24) {
            ForEach(DuoDisplay.allCases, id: \.self) { display in
                ForEach([PreviewVariant.standard, PreviewVariant.extremes[0]]) { variant in
                    LongMetadataRowGallery()
                        .padding()
                        .frame(width: display.size.width)
                        .previewVariant(variant)
                }
            }
        }
    }
}
#endif
