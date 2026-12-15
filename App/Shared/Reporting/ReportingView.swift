import OpenTodoDesignSystem
import OpenTodoFeatures
import OpenTodoModel
import SwiftUI

/// Reporting on iPhone and Mac: what happened in the current workspace, by day, with sums
/// for the user and the team (``ReportingModel``).
///
/// The host gives it the window's `TaskLists`, already running, and a title bar (a
/// navigation stack or the Mac's detail column). It needs a fresh identity per account:
/// `.id(lists.owner)` where the host can swap `lists` in place.
struct ReportingView: View {
    private let lists: TaskLists
    private let onOpen: (TaskID) -> Void

    @State private var model: ReportingModel
    @State private var showsMissingTask = false
    @Environment(\.syncRefresh) private var syncRefresh

    init(lists: TaskLists, onOpen: @escaping (TaskID) -> Void) {
        self.lists = lists
        self.onOpen = onOpen
        _model = State(initialValue: lists.reportingModel())
    }

    var body: some View {
        List {
            ReportingFilters(model: model)
            if let limitation = model.limitation { notice(limitation) }
            if model.hasLoaded { report } else { loading }
        }
        #if os(iOS)
        .listKind(.navigation)
        #endif
        .accessibilityIdentifier("reporting-list")
        .navigationTitle(ReportingText.title)
        .refreshable {
            await syncRefresh?()
            await model.reload(asksServer: true)
        }
        .task(id: model.loadKey) { await model.reload() }
        .alert(
            Text("Task not on this device", tableName: "Reporting"), isPresented: $showsMissingTask
        ) {
            Button(role: .cancel) {
            } label: {
                Text("OK", tableName: "Reporting")
            }
        } message: {
            Text("It was deleted, or you no longer have access to its project.", tableName: "Reporting")
        }
    }

    private var loading: some View {
        Section {
            ProgressView { Text("Loading activity…", tableName: "Reporting") }
                .frame(maxWidth: .infinity)
                .accessibilityIdentifier("reporting-loading")
        }
    }

    private func notice(_ limitation: ReportingLimitation) -> some View {
        Section {
            VStack(alignment: .leading, spacing: Spacing.s) {
                Label {
                    VStack(alignment: .leading, spacing: Spacing.xs) {
                        ReportingText.limitationTitle(limitation)
                            .font(.headline)
                        ReportingText.limitationMessage(showsEarlierAnswer: model.showsEarlierAnswer)
                            .font(.subheadline)
                            .foregroundStyle(.secondaryText)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                } icon: {
                    Image(systemName: "info.circle")
                        .accessibilityHidden(true)
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("reporting-notice")
                if limitation != .noServer {
                    Button {
                        Task { await model.reload(asksServer: true) }
                    } label: {
                        Text("Try Again", tableName: "Reporting")
                    }
                    .disabled(model.isLoading)
                    .accessibilityIdentifier("reporting-retry")
                }
            }
            .padding(.vertical, Spacing.xs)
        }
    }

    @ViewBuilder
    private var report: some View {
        let days = model.days
        if days.isEmpty {
            Section {
                if model.isLoading || model.isLoadingOlder {
                    ProgressView { Text("Loading activity…", tableName: "Reporting") }
                        .frame(maxWidth: .infinity)
                } else {
                    ContentUnavailableView {
                        Label {
                            Text("No activity", tableName: "Reporting")
                        } icon: {
                            Image(systemName: "clock.arrow.circlepath")
                        }
                    } description: {
                        Text("Nothing in this period matches the filters.", tableName: "Reporting")
                    }
                    .accessibilityIdentifier("reporting-empty")
                }
            }
        } else {
            ReportingSummarySection(model: model)
            let today = model.today
            ForEach(days) { day in
                Section {
                    ForEach(day.events) { event in
                        ReportingRow(event: event, model: model) { open(event) }
                    }
                } header: {
                    ReportingDayHeading(day: day.day, today: today)
                }
            }
        }
        if model.hasMore { older }
    }

    private var older: some View {
        Section {
            Button {
                Task { await model.loadOlder() }
            } label: {
                HStack(spacing: Spacing.s) {
                    Text("Load Older Activity", tableName: "Reporting")
                    if model.isLoadingOlder { ProgressView().controlSize(.small) }
                }
            }
            .disabled(model.isLoading || model.isLoadingOlder)
            .accessibilityIdentifier("reporting-load-older")
        } footer: {
            if model.olderFailed {
                Text("Older activity couldn’t be loaded.", tableName: "Reporting")
                    .accessibilityIdentifier("reporting-older-failed")
            }
        }
    }

    private func open(_ event: ActivityEvent) {
        Task {
            if let task = await model.taskToOpen(for: event) { onOpen(task) } else { showsMissingTask = true }
        }
    }
}

// MARK: - Filters

private struct ReportingFilters: View {
    @Bindable var model: ReportingModel
    @Environment(\.calendar) private var calendar

    /// The period picker's choices; a custom one carries its days elsewhere.
    private enum PeriodChoice: Hashable { case today, week, month, custom }

    var body: some View {
        Section {
            Picker(selection: period) {
                Text("Today", tableName: "Reporting").tag(PeriodChoice.today)
                Text("Last 7 Days", tableName: "Reporting").tag(PeriodChoice.week)
                Text("Last 30 Days", tableName: "Reporting").tag(PeriodChoice.month)
                Text("Custom", tableName: "Reporting").tag(PeriodChoice.custom)
            } label: {
                Text("Period", tableName: "Reporting")
            }
            .accessibilityIdentifier("reporting-filter-period")

            if case let .custom(first, last) = model.period {
                DatePicker(selection: day(first) { .custom($0, last) }, displayedComponents: .date) {
                    Text("From", tableName: "Reporting")
                }
                .accessibilityIdentifier("reporting-filter-from")
                DatePicker(selection: day(last) { .custom(first, $0) }, displayedComponents: .date) {
                    Text("To", tableName: "Reporting")
                }
                .accessibilityIdentifier("reporting-filter-to")
            }

            Picker(selection: $model.project) {
                Text("All Projects", tableName: "Reporting").tag(ActivityQuery.ProjectFilter.all)
                Text("Inbox", tableName: "Reporting").tag(ActivityQuery.ProjectFilter.inbox)
                ForEach(model.projectChoices) { project in
                    ReportingText.project(project.name).tag(ActivityQuery.ProjectFilter.project(project.id))
                }
            } label: {
                Text("Project", tableName: "Reporting")
            }
            .accessibilityIdentifier("reporting-filter-project")

            // Without the account's ID nobody can be told apart.
            if model.knowsPeople {
                Picker(selection: $model.person) {
                    Text("Everyone", tableName: "Reporting").tag(ReportingPerson.everyone)
                    Text("You", tableName: "Reporting").tag(ReportingPerson.me)
                    if model.hasTeam || model.person == .team {
                        Text("Team", tableName: "Reporting").tag(ReportingPerson.team)
                    }
                    ForEach(model.memberChoices) { member in
                        ReportingText.member(member).tag(ReportingPerson.member(member.id))
                    }
                } label: {
                    Text("Person", tableName: "Reporting")
                }
                .accessibilityIdentifier("reporting-filter-person")
            }

            LabeledContent {
                Menu {
                    Button {
                        model.categories = []
                    } label: {
                        Text("All Types", tableName: "Reporting")
                    }
                    .disabled(model.categories.isEmpty)
                    Divider()
                    ForEach(ActivityCategory.allCases, id: \.self) { category in
                        Toggle(isOn: shows(category)) { ReportingText.category(category) }
                    }
                } label: {
                    types
                }
                .fixedSize()
                .accessibilityLabel(Text("Type", tableName: "Reporting"))
                .accessibilityValue(types)
                .accessibilityIdentifier("reporting-filter-type")
            } label: {
                Text("Type", tableName: "Reporting")
            }
        }
        .pickerStyle(.menu)
    }

    private var types: Text {
        if model.categories.isEmpty { return Text("All Types", tableName: "Reporting") }
        if model.categories.count == 1, let only = model.categories.first { return ReportingText.category(only) }
        return Text("\(model.categories.count) selected", tableName: "Reporting")
    }

    private var period: Binding<PeriodChoice> {
        Binding {
            switch model.period {
            case .today: .today
            case .lastSevenDays: .week
            case .lastThirtyDays: .month
            case .custom: .custom
            }
        } set: { choice in
            switch choice {
            case .today: model.period = .today
            case .week: model.period = .lastSevenDays
            case .month: model.period = .lastThirtyDays
            case .custom:
                // Starts with the days shown so far.
                let days = model.period.days(today: model.today)
                model.period = .custom(days.first, days.last)
            }
        }
    }

    private func day(
        _ day: CalendarDay, _ period: @escaping (CalendarDay) -> ReportingPeriod
    ) -> Binding<Date> {
        Binding {
            day.start(in: calendar) ?? Date()
        } set: { date in
            model.period = period(CalendarDay(date, in: calendar))
        }
    }

    private func shows(_ category: ActivityCategory) -> Binding<Bool> {
        Binding {
            model.categories.contains(category)
        } set: { isOn in
            if isOn { model.categories.insert(category) } else { model.categories.remove(category) }
        }
    }
}

// MARK: - Sums

private struct ReportingSummarySection: View {
    let model: ReportingModel

    var body: some View {
        let summary = model.summary
        Section {
            if model.knowsPeople {
                if model.person == .everyone || model.person == .me {
                    row(Text("You", tableName: "Reporting"), summary.mine, id: "reporting-summary-you")
                }
                if model.person != .me, model.hasTeam || model.person == .team {
                    row(team, summary.others, id: "reporting-summary-team")
                }
                if summary.unattributed.changes > 0 {
                    row(
                        Text("Without a person", tableName: "Reporting"), summary.unattributed,
                        id: "reporting-summary-unattributed")
                }
            } else {
                row(Text("All changes", tableName: "Reporting"), summary.total, id: "reporting-summary-total")
            }
        } header: {
            ListHeading(Text("Summary", tableName: "Reporting"))
        } footer: {
            if model.hasMore {
                Text("Only the activity loaded so far is counted.", tableName: "Reporting")
                    .accessibilityIdentifier("reporting-summary-partial")
            }
        }
    }

    private var team: Text {
        guard case let .member(id) = model.person, let member = model.memberChoices.first(where: { $0.id == id })
        else { return Text("Team", tableName: "Reporting") }
        return ReportingText.member(member)
    }

    private func row(_ title: Text, _ counts: ActivityCounts, id: String) -> some View {
        VStack(alignment: .leading, spacing: Spacing.xxs) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: Spacing.s) {
                    title.font(.headline)
                    Spacer(minLength: Spacing.s)
                    ReportingText.changes(counts.changes).foregroundStyle(.secondaryText)
                }
                VStack(alignment: .leading, spacing: Spacing.xxs) {
                    title.font(.headline)
                    ReportingText.changes(counts.changes).foregroundStyle(.secondaryText)
                }
            }
            Text(verbatim: ReportingText.counts(counts))
                .font(.subheadline)
                .foregroundStyle(.secondaryText)
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(.vertical, Spacing.xxs)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier(id)
    }
}

// MARK: - Rows

/// One change: what it was about, what happened, who did it and when. A task's row opens
/// the task; a project's, and a task that was deleted, is only text.
private struct ReportingRow: View {
    let event: ActivityEvent
    let model: ReportingModel
    let open: () -> Void

    @Environment(\.timeZone) private var timeZone
    @Environment(\.locale) private var locale

    private var opensTask: Bool { event.taskID != nil && event.kind != .deleted }

    var body: some View {
        if opensTask {
            Button(action: open) { content }
                .buttonStyle(.plain)
                .accessibilityHint(Text("Opens the task", tableName: "Reporting"))
                .accessibilityIdentifier("reporting-event-\(event.id)")
        } else {
            content
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("reporting-event-\(event.id)")
        }
    }

    private var content: some View {
        HStack(alignment: .firstTextBaseline, spacing: Spacing.m) {
            Image(systemName: ReportingText.symbol(event))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: Spacing.xxs) {
                Text(verbatim: ReportingText.subject(event))
                Text(verbatim: "\(change) · \(ReportingText.actor(model.actor(of: event)))")
                    .font(.subheadline)
                    .foregroundStyle(.secondaryText)
                Text(verbatim: [time, ReportingText.place(event)].compactMap { $0 }.joined(separator: " · "))
                    .font(.footnote)
                    .foregroundStyle(.secondaryText)
            }
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .padding(.vertical, Spacing.xxs)
    }

    private var change: String { ReportingText.change(event, assignee: model.assignee(of: event)) }

    private var time: String {
        var style = Date.FormatStyle(date: .omitted, time: .shortened).locale(locale)
        style.timeZone = timeZone
        return event.date.formatted(style)
    }
}

/// "Today", "Yesterday", a weekday, then the date (``CompletedSchedule``, the rule of the
/// Completed list).
private struct ReportingDayHeading: View {
    let day: CalendarDay
    let today: CalendarDay

    @Environment(\.calendar) private var calendar

    var body: some View {
        if let date = day.start(in: calendar) {
            heading(date).accessibilityIdentifier("reporting-day-\(day)")
        }
    }

    private func heading(_ date: Date) -> ListHeading<EmptyView> {
        let shortDate = Text(date, format: .dateTime.day().month(.abbreviated))
            .accessibilityLabel(Text(date, format: .dateTime.day().month(.wide)))
        return switch CompletedSchedule.title(for: day, today: today) {
        case .today: ListHeading(Text("Today", tableName: "Reporting"), detail: shortDate)
        case .yesterday: ListHeading(Text("Yesterday", tableName: "Reporting"), detail: shortDate)
        case .weekday: ListHeading(Text(date, format: .dateTime.weekday(.wide)), detail: shortDate)
        case .date(showsYear: true): ListHeading(Text(date, format: .dateTime.day().month(.wide).year()))
        case .date(showsYear: false): ListHeading(Text(date, format: .dateTime.day().month(.wide)))
        }
    }
}

#if DEBUG
#Preview("Reporting, device data") {
    let lists = TaskLists(repository: FixtureScenario.team.makeRepository())
    NavigationStack {
        ReportingView(lists: lists) { _ in }
    }
    .task { await lists.run() }
}
#endif
