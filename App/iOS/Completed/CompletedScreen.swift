#if os(iOS)
import OpenTodoDesignSystem
import OpenTodoFeatures
import OpenTodoModel
import SwiftUI

/// The Completed list (issue #89; docs/ux-concept.md §3.2 and §6.3, owner decision Q8),
/// pushed from the Projects tab: every completed task of the local copy, newest first,
/// under day headings (Today, Yesterday, the weekday, then the date). The circle reopens
/// a task, with Undo in the accessory like every change. A plain list (Q4), like every
/// task list; it works offline, and its footer says the rows come from this device. It
/// shows one page and a Show More row while there is more (issue #168).
struct CompletedScreen: View {
    let lists: TaskLists
    @Binding var scrollAnchor: String?
    @State private var model: CompletedModel

    init(lists: TaskLists, scrollAnchor: Binding<String?>) {
        self.lists = lists
        _scrollAnchor = scrollAnchor
        _model = State(initialValue: lists.completedModel())
    }

    var body: some View {
        TaskListScaffold(
            phase: model.phase,
            status: lists.status,
            rowIDs: model.tasks.map(\.id.rawValue),
            scrollAnchor: $scrollAnchor
        ) {
            ContentUnavailableView {
                Label {
                    CompletedText.emptyTitle
                } icon: {
                    Image(systemName: "checkmark.circle")
                }
            } description: {
                CompletedText.emptyMessage
            }
        } rows: {
            let today = model.today
            ForEach(model.days) { day in
                Section {
                    ForEach(day.tasks) { task in
                        CompletedTaskRow(lists: lists, task: task, onReopen: { _ = await model.reopen(task) })
                    }
                } header: {
                    CompletedDayHeading(day: day.day, today: today)
                }
            }
            // A page at a time (issue #168), then where the rows come from.
            Section {
                if model.hasMore {
                    CompletedShowMoreButton(model: model)
                }
            } footer: {
                CompletedText.footer
                    .accessibilityIdentifier("completed-footer")
            }
        }
        .navigationTitle(CompletedText.title)
        .task { await model.run() }
    }
}

/// A completed task in the Completed list or under a project's open tasks: the shared
/// task row (circle filled, title struck through) linked to the task's detail. The circle
/// reopens it; the leading swipe does the same ("Mark as Not Done").
///
/// Every completed task reopens this way, a done occurrence record and a repeating task
/// that ended included (issue #221); a skipped occurrence record is not a completion and is
/// not listed (issue #83). Should the repository refuse a reopening
/// (``CompletedModel/reopenRefusal(for:)``), the row stays, with the circle off and a line
/// under it that says why; no write is offered for it.
struct CompletedTaskRow: View {
    let lists: TaskLists
    let task: TaskItem
    var context = TaskRowContext.standard
    let onReopen: @MainActor () async -> Void

    @Environment(\.scrollTracker) private var tracker
    @Environment(\.phoneTaskSelection) private var selection
    /// The accent the user chose, for the Mark as Not Done swipe button.
    @Environment(\.accentColorChoice) private var accent

    var body: some View {
        if selection?.isActive == true {
            let project = task.projectID.flatMap { lists.projects.project($0) }
            TaskListRow(
                task: task, projectName: project?.name, projectColor: project?.color,
                labelNames: lists.labels.names(for: task), context: context,
                onToggleCompletion: onReopen, onRetrySync: { await lists.status.retryFailedChanges() })
        } else if selection != nil {
            completedRow
                .contextMenu { PhoneSelectTaskButton(taskID: task.id) }
                .accessibilityActions { PhoneSelectTaskButton(taskID: task.id) }
        } else {
            completedRow
        }
    }

    private var completedRow: some View {
        let refusal = CompletedModel.reopenRefusal(for: task)
        let project = task.projectID.flatMap { lists.projects.project($0) }
        return NavigationLink(value: ListRoute.task(task.id)) {
            VStack(alignment: .leading, spacing: 4) {
                TimelineView(.everyMinute) { timeline in
                    TaskRow(
                        task: task,
                        projectName: project?.name,
                        projectColor: project?.color,
                        labelNames: lists.labels.names(for: task),
                        context: context,
                        now: timeline.date,
                        onToggleCompletion: { Task { await onReopen() } },
                        onRetrySync: { Task { await lists.status.retryFailedChanges() } }
                    )
                }
                // Only the circle: the link around it stays enabled (environment flows down).
                .disabled(refusal != nil)

                if let refusal {
                    CompletedText.refusal(refusal)
                        .font(.footnote)
                        .foregroundStyle(.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                        // Under the title, past the circle and the row's spacing.
                        .padding(.leading, CompletionButton.titleInset)
                        // VoiceOver reads it as the row's value, after the row.
                        .accessibilityHidden(true)
                }
            }
        }
        .accessibilityValue(refusal.map(CompletedText.refusal) ?? Text(verbatim: ""))
        .navigationLinkIndicatorVisibility(.hidden)
        .taskListRowInsets()
        .swipeActions(edge: .leading, allowsFullSwipe: true) {
            if refusal == nil {
                Button {
                    Task { await onReopen() }
                } label: {
                    Label {
                        CompletedText.markAsNotDone
                    } icon: {
                        Image(systemName: "arrow.uturn.backward.circle")
                    }
                }
                // The chosen accent, not the asset catalog's accent colour (the system
                // blue, issue #296).
                .tint(accent.dynamicColor)
            }
        }
        .accessibilityIdentifier("task-row-\(task.id.rawValue)")
        .id(task.id.rawValue)
        .onAppear { tracker?.appeared(task.id.rawValue) }
        .onDisappear { tracker?.disappeared(task.id.rawValue) }
    }
}

#Preview("Completed") {
    let lists = TaskLists(repository: FixtureScenario.sample.makeRepository())
    NavigationStack {
        CompletedScreen(lists: lists, scrollAnchor: .constant(nil))
    }
    .task { await lists.run() }
}

#Preview("Completed, German, dark, largest text") {
    let lists = TaskLists(repository: FixtureScenario.sample.makeRepository(language: .german))
    NavigationStack {
        CompletedScreen(lists: lists, scrollAnchor: .constant(nil))
    }
    .task { await lists.run() }
    .environment(\.locale, Locale(identifier: "de_DE"))
    .previewVariant(PreviewVariant(colorScheme: .dark, dynamicTypeSize: PreviewVariant.largestTextSize))
}

#Preview("Completed, empty") {
    let lists = TaskLists(repository: FixtureScenario.empty.makeRepository())
    NavigationStack {
        CompletedScreen(lists: lists, scrollAnchor: .constant(nil))
    }
    .task { await lists.run() }
}
#endif
