import OpenTodoDesignSystem
import OpenTodoFeatures
import OpenTodoModel
import OpenTodoRepository
import SwiftUI

/// A request to show the When picker for some tasks.
struct WhenRequest: Identifiable {
    let id = UUID()
    let tasks: [TaskItem]
    /// What the Mac's popover points at (``WhenAnchor``); `nil` for the top of the host.
    var anchor: WhenAnchor?
}

/// What the Mac's When popover points at (issue #121): the selected row for ⌘S, the
/// Overdue heading for Reschedule All…. A view marks itself with
/// ``SwiftUI/View/whenAnchor(_:)``; the iPhone's sheet ignores anchors.
enum WhenAnchor: Hashable {
    case task(TaskID)
    case overdue
}

/// The bounds of every view marked with ``SwiftUI/View/whenAnchor(_:)``.
struct WhenAnchorKey: PreferenceKey {
    static var defaultValue: [WhenAnchor: Anchor<CGRect>] { [:] }

    static func reduce(value: inout [WhenAnchor: Anchor<CGRect>], nextValue: () -> [WhenAnchor: Anchor<CGRect>]) {
        value.merge(nextValue()) { _, next in next }
    }
}

/// The single entry point to the When picker (WP-37b) for every scheduling path: the
/// Overdue › Reschedule action, the iPhone row's Schedule swipe, the Mac's ⌘S, and later
/// the row context menu (#64) and the task detail's When row (#66).
///
/// A screen installs the picker once with ``SwiftUI/View/whenPickerHost(lists:selectedTask:)``;
/// everything below it reads the presenter from the environment (``EnvironmentValues/whenPresenter``)
/// and calls ``present(_:anchor:)``. The host shows the sheet (iPhone, medium detent) or
/// the popover (Mac, pointing at the request's ``WhenAnchor``) and applies the choice as
/// one undo step (``TaskLists/applyWhen(_:time:to:calendar:weekStart:weekend:)``).
@Observable
@MainActor
final class WhenPresenter {
    /// The open request; `nil` while the picker is closed.
    var request: WhenRequest?

    /// Opens the picker for `tasks` (one task, or a group such as Overdue).
    /// - Parameter anchor: What the Mac's popover points at; `nil` for the top of the host.
    func present(_ tasks: [TaskItem], anchor: WhenAnchor? = nil) {
        guard !tasks.isEmpty else { return }
        request = WhenRequest(tasks: tasks, anchor: anchor)
    }

    func dismiss() {
        request = nil
    }
}

extension EnvironmentValues {
    /// The When picker of the enclosing ``WhenPickerHost``; `nil` outside one.
    @Entry var whenPresenter: WhenPresenter? = nil
}

extension View {
    /// Installs the When picker for this view and everything in it: a sheet with a
    /// medium detent on iPhone, a popover on the Mac. On the Mac it also publishes
    /// Task › When… (⌘S) for `selectedTask`, with the popover pointing at its row.
    ///
    /// Install it once per screen, as high as the entry points that use it (#64 and #66:
    /// at the root of the iPhone tab content, so pushed details share it).
    func whenPickerHost(lists: TaskLists, selectedTask: TaskItem? = nil) -> some View {
        modifier(WhenPickerHost(lists: lists, selectedTasks: selectedTask.map { [$0] } ?? []))
    }

    /// ``whenPickerHost(lists:selectedTask:)`` for the Mac's multi-selection (issue #194):
    /// Task › When… (⌘S) plans every open selected task as one undo step, with the popover
    /// pointing at the first one's row.
    func whenPickerHost(lists: TaskLists, selectedTasks: [TaskItem]) -> some View {
        modifier(WhenPickerHost(lists: lists, selectedTasks: selectedTasks))
    }

    /// Marks this view as what the Mac's When popover points at for `anchor`: a task's
    /// row (⌘S on the selection), or the Overdue heading. Needs a
    /// ``whenPickerHost(lists:selectedTask:)`` above it; without a marked view the popover
    /// points at the top of the host.
    func whenAnchor(_ anchor: WhenAnchor) -> some View {
        anchorPreference(key: WhenAnchorKey.self, value: .bounds) { [anchor: $0] }
    }
}

struct WhenPickerHost: ViewModifier {
    let lists: TaskLists
    /// The Mac list's selection, in display order: one task, or several (issue #194).
    let selectedTasks: [TaskItem]

    @State private var presenter = WhenPresenter()
    @Environment(\.calendar) private var calendar
    /// Weekend's day (``WhenPreferences``); Settings (WP-42, #87) will change it.
    @AppStorage(WhenPreferences.weekendDayKey) private var weekend = WhenWeekendDay.default

    @ViewBuilder
    func body(content: Content) -> some View {
        content
            .environment(\.whenPresenter, presenter)
            #if os(iOS)
            .sheet(item: requestBinding) { request in
                picker(for: request, style: .sheet)
                    .whenSheetPresentation()
            }
            // The iPad's menu bar commands are dimmed under it (audit E-1).
            .coversWindow(while: presenter.request != nil)
            #else
            // The popover points at the request's anchor (the selected row, the Overdue
            // heading) when that view is on screen, else at the top of the list (issue #121).
            .backgroundPreferenceValue(WhenAnchorKey.self) { anchors in
                GeometryReader { proxy in
                    let target = presenter.request?.anchor.flatMap { anchors[$0] }.map { proxy[$0] }
                    Color.clear
                        .popover(
                            item: requestBinding,
                            attachmentAnchor: target.map { PopoverAttachmentAnchor.rect(.rect($0)) } ?? .rect(.bounds),
                            arrowEdge: target == nil ? .top : .bottom
                        ) { request in
                            picker(for: request, style: .popover)
                        }
                }
            }
            .focusedSceneValue(\.whenCommand, whenCommand(selectedTasks))
            #endif
    }

    private var requestBinding: Binding<WhenRequest?> {
        Binding { presenter.request } set: { presenter.request = $0 }
    }

    #if os(macOS)
    /// Task › When… (⌘S) for the selection: the popover points at the first task's row.
    /// One task is planned as it is; of several, the open ones (``BulkSelection/openTasks``,
    /// issue #194). `nil` (disabled) without a task to plan.
    private func whenCommand(_ tasks: [TaskItem]) -> WhenCommand? {
        let planned = tasks.count == 1 ? tasks : tasks.filter { !$0.isCompleted && !$0.isDeleted }
        guard !planned.isEmpty else { return nil }
        return WhenCommand(presenter: presenter, tasks: planned)
    }
    #endif

    /// Applies the choice to every task of the request as one undo step, with the
    /// account's week start (read by ``TaskLists/applyWhen(_:time:to:calendar:weekStart:weekend:)``).
    private func picker(for request: WhenRequest, style: WhenPickerView.Style) -> some View {
        WhenPickerView(mode: .tasks(request.tasks), style: style) { choice, time in
            presenter.dismiss()
            Task { await lists.applyWhen(choice, time: time, to: request.tasks, calendar: calendar, weekend: weekend) }
        } onCancel: {
            presenter.dismiss()
        }
    }
}

/// The Overdue heading with its group action (docs/ux-concept.md §3.2: "Overdue header:
/// **Reschedule** (Move all to Today / Pick date…)"; upstream docs/bulk-actions.md
/// v1.15.0: Earlier's header has "**Move all to today** and **Reschedule…**"). Side by
/// side, or stacked when they don't fit (accessibility text sizes). The Mac's popover for
/// Reschedule All… points at it.
struct WhenOverdueHeader: View {
    let tasks: [TaskItem]
    let lists: TaskLists
    let title: Text

    var body: some View {
        ListHeading(title) {
            WhenRescheduleMenu(tasks: tasks, lists: lists)
        }
        .whenAnchor(.overdue)
        .accessibilityIdentifier("today-overdue-header")
    }
}

/// **Reschedule** for a group of tasks: Move All to Today at once, or the When picker
/// for all of them. Either is one undo step (issue #121): one toast ("Moved to Today")
/// whose Undo reverts every task, and one Edit › Undo entry on the Mac.
struct WhenRescheduleMenu: View {
    let tasks: [TaskItem]
    let lists: TaskLists

    @Environment(\.whenPresenter) private var presenter
    @Environment(\.calendar) private var calendar

    var body: some View {
        Menu {
            Button {
                Task { await lists.applyWhen(.today, to: tasks, calendar: calendar) }
            } label: {
                Label {
                    Text("Move All to Today", tableName: "When")
                } icon: {
                    Image(systemName: WhenChoice.today.symbolName)
                }
            }
            .accessibilityIdentifier("when-move-all-to-today")
            if let presenter {
                Button {
                    presenter.present(tasks, anchor: .overdue)
                } label: {
                    Label {
                        Text("Reschedule All…", tableName: "When")
                    } icon: {
                        Image(systemName: "calendar")
                    }
                }
                .accessibilityIdentifier("when-reschedule-all")
            }
        } label: {
            Text("Reschedule", tableName: "When")
                .font(.subheadline.weight(.semibold))
                .fixedSize(horizontal: false, vertical: true)
        }
        #if os(macOS)
        .menuStyle(.button)
        .buttonStyle(.borderless)
        .fixedSize()
        #endif
        .textCase(nil)
        .accessibilityHint(Text("Plans every overdue task at once", tableName: "When"))
        .accessibilityIdentifier("when-reschedule-overdue")
    }
}

extension View {
    /// Quick Add's date chip (iPhone and Mac): the When picker for the task being
    /// captured, with every quick choice, This Evening and Someday included (issue #121).
    /// The choice plans the draft (``QuickAddModel/applyWhen(_:time:weekStart:weekend:)``)
    /// and the picker closes.
    func whenDraftPicker(isPresented: Binding<Bool>, model: QuickAddModel) -> some View {
        modifier(WhenDraftPicker(isPresented: isPresented, model: model))
    }
}

struct WhenDraftPicker: ViewModifier {
    @Binding var isPresented: Bool
    let model: QuickAddModel

    /// Weekend's day (``WhenPreferences``); Settings (WP-42, #87) will change it.
    @AppStorage(WhenPreferences.weekendDayKey) private var weekend = WhenWeekendDay.default
    /// The account's week start, for Next Week (issue #121).
    @Environment(\.repository) private var repository
    @State private var weekStart = WhenWeekStart.system

    @ViewBuilder
    func body(content: Content) -> some View {
        #if os(iOS)
        content
            .sheet(isPresented: $isPresented) {
                picker(style: .sheet)
                    .whenSheetPresentation()
            }
            .task { for await value in repository.weekStart() { weekStart = value } }
        #else
        content
            .popover(isPresented: $isPresented, arrowEdge: .bottom) {
                picker(style: .popover)
            }
            .task { for await value in repository.weekStart() { weekStart = value } }
        #endif
    }

    private func picker(style: WhenPickerView.Style) -> some View {
        WhenPickerView(mode: .draft(model.draft.task(createdAt: Date())), style: style) { choice, time in
            model.applyWhen(choice, time: time, weekStart: weekStart, weekend: weekend)
            isPresented = false
        } onCancel: {
            isPresented = false
        }
    }
}
