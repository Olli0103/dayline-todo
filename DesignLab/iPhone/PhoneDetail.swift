#if os(iOS)
import OpenTodoFixtures
import OpenTodoModel
import SwiftUI

// MARK: - Task detail

/// The task as a document: title and notes first, then subtasks as a checklist, then
/// the properties. Every edit saves at once (docs/design.md "Editing model").
struct TaskDetailScreen: View {
    let store: LabStore
    let taskID: TaskID
    let actions: PhoneActions

    @State private var title = ""
    @State private var notes = ""
    @State private var newSubtask = ""

    @Environment(\.calendar) private var calendar
    @Environment(\.locale) private var locale

    var body: some View {
        if let task = store.task(taskID) {
            form(task)
                .onAppear {
                    title = task.title
                    notes = task.notes ?? ""
                }
        }
    }

    private func form(_ task: TaskItem) -> some View {
        let subtasks = store.subtasks(of: task.id)
        let project = store.project(task.projectID)
        let extra = store.extra(for: task)
        return List {
            Section {
                HStack(alignment: .firstTextBaseline, spacing: Spacing.small) {
                    CompletionCircle(isCompleted: task.isCompleted, priority: task.priority) {
                        withAnimation(.snappy) { store.toggleCompletion(task.id) }
                    }
                    TextField(text: $title, axis: .vertical) { Text(lab: "Title") }
                        .font(.title3.weight(.semibold))
                }
                TextField(text: $notes, axis: .vertical) { Text(lab: "Notes") }
                    .lineLimit(2...8)
                    .foregroundStyle(.secondary)
                    .padding(.leading, 44 + Spacing.small)
            }
            .listRowSeparator(.hidden)

            Section {
                ForEach(subtasks) { subtask in
                    HStack(alignment: .firstTextBaseline, spacing: Spacing.small) {
                        CompletionCircle(isCompleted: subtask.isCompleted, priority: subtask.priority) {
                            withAnimation(.snappy) { store.toggleCompletion(subtask.id) }
                        }
                        Text(verbatim: subtask.title)
                            .strikethrough(subtask.isCompleted, color: .secondary)
                            .foregroundStyle(subtask.isCompleted ? .secondary : .primary)
                    }
                    .listRowInsets(EdgeInsets(top: 0, leading: Spacing.small, bottom: 0, trailing: Spacing.regular))
                }
                HStack(spacing: Spacing.small) {
                    Image(systemName: Symbol.add)
                        .foregroundStyle(.iris)
                        .frame(width: 44)
                    TextField(text: $newSubtask) { Text(lab: "Add subtask") }
                        .onSubmit {
                            guard !newSubtask.isEmpty else { return }
                            let subtask = store.add(TaskDraft(title: newSubtask, projectID: task.projectID))
                            if let index = store.tasks.firstIndex(where: { $0.id == subtask.id }) {
                                store.tasks[index].parentID = task.id
                            }
                            newSubtask = ""
                        }
                }
                .listRowInsets(EdgeInsets(top: 0, leading: Spacing.small, bottom: 0, trailing: Spacing.regular))
            } header: {
                HStack {
                    Text(lab: "Subtasks")
                    Spacer()
                    if !subtasks.isEmpty {
                        Text(verbatim: "\(subtasks.filter(\.isCompleted).count)/\(subtasks.count)")
                            .monospacedDigit()
                    }
                }
            }

            Section {
                Button {
                    actions.schedule(task.id)
                } label: {
                    LabeledContent {
                        whenText(task, evening: extra.evening)
                    } label: {
                        Label { Text(lab: "When") } icon: { Image(systemName: "calendar").foregroundStyle(.red) }
                    }
                }
                .foregroundStyle(.primary)

                LabeledContent {
                    if let deadline = extra.deadline, let date = deadline.start(in: calendar) {
                        Text(date, format: .dateTime.weekday(.abbreviated).day().month(.abbreviated))
                    } else {
                        Text(lab: "None")
                    }
                } label: {
                    Label { Text(lab: "Deadline") } icon: { Image(systemName: Symbol.deadline).foregroundStyle(.orange) }
                }

                Picker(selection: Binding(get: { task.priority }, set: { store.setPriority($0, for: task.id) })) {
                    ForEach(1...4, id: \.self) { level in
                        (level == 4 ? Text(lab: "No priority") : Text(lab: "Priority \(level)")).tag(level)
                    }
                } label: {
                    Label {
                        Text(lab: "Priority")
                    } icon: {
                        Image(systemName: PriorityStyle.symbol(task.priority))
                            .foregroundStyle(PriorityStyle.tint(task.priority) ?? .secondary)
                    }
                }
                .pickerStyle(.menu)

                LabeledContent {
                    HStack(spacing: 6) {
                        ColorDot(color: project?.color)
                        Text(verbatim: [project?.name, store.section(task.sectionID)?.name].compactMap { $0 }
                            .joined(separator: " › "))
                    }
                } label: {
                    Label { Text(lab: "Project") } icon: { Image(systemName: Symbol.projects).foregroundStyle(.iris) }
                }

                LabeledContent {
                    let labels = store.labels(for: task)
                    if labels.isEmpty {
                        Text(lab: "None")
                    } else {
                        Text(verbatim: labels.map(\.name).joined(separator: ", "))
                    }
                } label: {
                    Label { Text(lab: "Labels") } icon: { Image(systemName: Symbol.labels).foregroundStyle(.teal) }
                }
            }

            Section {
                LabeledContent {
                    Text(lab: "Not yet")
                } label: {
                    Label { Text(lab: "Reminder") } icon: { Image(systemName: "bell") }
                }
                .foregroundStyle(.secondary)
            } footer: {
                Text(lab: "Reminders arrive with push support. Created \(task.createdAt.formatted(.dateTime.day().month(.abbreviated))) · Synced")
            }
        }
        .listStyle(.insetGrouped)
        .listSectionSpacing(.compact)
        .navigationTitle(Text(verbatim: project?.name ?? ""))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    TaskMenu(task: task, store: store, actions: actions)
                    Divider()
                    Button(role: .destructive) {} label: {
                        Label { Text(lab: "Delete") } icon: { Image(systemName: "trash") }
                    }
                } label: {
                    Label { Text(lab: "More") } icon: { Image(systemName: "ellipsis") }
                }
            }
        }
    }

    private func whenText(_ task: TaskItem, evening: Bool) -> Text {
        guard let due = task.due else { return Text(lab: "Anytime") }
        if evening { return Text(lab: "This Evening") }
        let local = due.local(in: calendar)
        let offset = store.today.days(until: local.date)
        let date = local.date.start(in: calendar) ?? LabStore.now
        switch offset {
        case 0: return Text(lab: "Today")
        case 1: return Text(lab: "Tomorrow")
        default: return Text(date, format: .dateTime.weekday(.abbreviated).day().month(.abbreviated))
        }
    }
}

// MARK: - When

/// The When picker: one place to plan a task (docs/ux-concept.md §2 "When").
/// Quick choices first, a calendar below, Someday and No Date last.
struct WhenSheet: View {
    let store: LabStore
    let taskID: TaskID

    @State private var date = LabStore.now
    @State private var addsTime = false
    @State private var time = LabStore.now
    @Environment(\.dismiss) private var dismiss
    @Environment(\.calendar) private var calendar

    var body: some View {
        NavigationStack {
            List {
                Section {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 96), spacing: Spacing.small)], spacing: Spacing.small) {
                        choice(Text(lab: "Today"), symbol: Symbol.today, tint: .orange, offset: 0)
                        choice(Text(lab: "This Evening"), symbol: Symbol.evening, tint: .indigo, offset: 0, evening: true)
                        choice(Text(lab: "Tomorrow"), symbol: "sunrise.fill", tint: .pink, offset: 1)
                        choice(Text(lab: "Weekend"), symbol: "sofa.fill", tint: .teal, offset: 3)
                        choice(Text(lab: "Next Week"), symbol: "calendar.badge.clock", tint: .iris, offset: 5)
                        choice(Text(lab: "Someday"), symbol: Symbol.someday, tint: .brown, offset: nil)
                    }
                    .listRowInsets(EdgeInsets(top: Spacing.small, leading: Spacing.small, bottom: Spacing.small, trailing: Spacing.small))
                    .listRowBackground(Color.clear)
                }

                Section {
                    DatePicker(selection: $date, displayedComponents: .date) { Text(lab: "Date") }
                        .datePickerStyle(.graphical)
                    Toggle(isOn: $addsTime.animation()) {
                        Label { Text(lab: "Time") } icon: { Image(systemName: "clock") }
                    }
                    if addsTime {
                        DatePicker(selection: $time, displayedComponents: .hourAndMinute) { Text(lab: "Time") }
                    }
                }

                Section {
                    Button(role: .destructive) {
                        store.setDue(nil, for: taskID)
                        dismiss()
                    } label: {
                        Label { Text(lab: "No Date") } icon: { Image(systemName: "calendar.badge.minus") }
                    }
                } footer: {
                    Text(lab: "This Evening and Someday use the server's evening and start fields; the app's model gains them in WP-27.")
                }
            }
            .listSectionSpacing(.compact)
            .navigationTitle(Text(lab: "When"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(role: .cancel) { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(role: .confirm) {
                        let day = CalendarDay(date, in: calendar)
                        if addsTime {
                            let parts = calendar.dateComponents([.hour, .minute], from: time)
                            store.setDue(.floating(day, hour: parts.hour ?? 9, minute: parts.minute ?? 0), for: taskID)
                        } else {
                            store.setDue(.allDay(day), for: taskID)
                        }
                        dismiss()
                    }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    private func choice(_ title: Text, symbol: String, tint: Color, offset: Int?, evening: Bool = false) -> some View {
        Button {
            if let offset {
                store.setDue(.allDay(store.today.adding(days: offset)), evening: evening, for: taskID)
            }
            dismiss()
        } label: {
            VStack(alignment: .leading, spacing: Spacing.small) {
                Image(systemName: symbol)
                    .font(.title3)
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(tint)
                title
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                if let offset, let date = store.today.adding(days: offset).start(in: calendar) {
                    Text(date, format: .dateTime.weekday(.abbreviated).day())
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    Text(lab: "No date")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(Spacing.medium)
            .background(.fill.tertiary, in: .rect(cornerRadius: 16))
            .contentShape(.rect(cornerRadius: 16))
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Quick Add

/// Quick Add: grows from the accessory, keyboard up, title first. What the server's
/// parse route recognises is highlighted in the line and shown as chips; × on a chip
/// keeps the words as text. Ramble appears only when available.
struct QuickAddSheet: View {
    let store: LabStore
    let target: CaptureTarget
    let prefill: Bool

    @State private var text = AttributedString()
    @State private var notes = ""
    @State private var recognised: [RecognisedToken] = []
    @FocusState private var focused: Bool
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.medium) {
            TextEditor(text: $text)
                .focused($focused)
                .font(.title3)
                .scrollContentBackground(.hidden)
                .frame(minHeight: 34, maxHeight: 76)
                .overlay(alignment: .topLeading) {
                    if text.characters.isEmpty {
                        Text(lab: "New task")
                            .font(.title3)
                            .foregroundStyle(.tertiary)
                            .padding(.top, 8)
                            .padding(.leading, 5)
                            .allowsHitTesting(false)
                    }
                }
                .accessibilityLabel(Text(lab: "Title"))
            TextField(text: $notes) { Text(lab: "Notes") }
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .padding(.leading, 5)

            ScrollView(.horizontal) {
                HStack(spacing: Spacing.small) {
                    ForEach(recognised) { token in
                        Chip(symbol: token.symbol, title: Text(verbatim: token.title), tint: token.tint, isSet: true) {
                            recognised.removeAll { $0.id == token.id }
                        }
                    }
                    if !recognised.contains(where: { $0.kind == .date }) {
                        Chip(symbol: "calendar", title: Text(lab: "Date"))
                    }
                    if !recognised.contains(where: { $0.kind == .priority }) {
                        Chip(symbol: "flag", title: Text(lab: "Priority"))
                    }
                    Chip(symbol: Symbol.labels, title: Text(lab: "Labels"))
                    Chip(symbol: Symbol.ramble, title: Text(lab: "Ramble"))
                }
            }
            .scrollIndicators(.hidden)

            HStack {
                Menu {
                    Button {} label: { Label { Text(lab: "Inbox") } icon: { Image(systemName: Symbol.inbox) } }
                    ForEach(store.projectTree) { entry in
                        Button {} label: { Text(verbatim: entry.project.name) }
                    }
                } label: {
                    HStack(spacing: 6) {
                        if case let .project(project) = projectTarget {
                            ColorDot(color: project.color)
                        } else {
                            Image(systemName: projectTarget.symbol)
                        }
                        projectTarget.title
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.caption2)
                    }
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.secondary)
                }
                Spacer()
                Button {
                    dismiss()
                } label: {
                    Image(systemName: "arrow.up")
                        .font(.body.weight(.bold))
                        .frame(width: 24, height: 24)
                }
                .buttonStyle(.glassProminent)
                .buttonBorderShape(.circle)
                .disabled(text.characters.isEmpty)
                .accessibilityLabel(Text(lab: "Add task"))
            }
        }
        .padding(.horizontal, Spacing.regular)
        .padding(.top, Spacing.large)
        .padding(.bottom, Spacing.small)
        .presentationDetents([.height(260), .large])
        .presentationDragIndicator(.visible)
        .onAppear {
            focused = true
            if prefill { fillExample() }
        }
    }

    /// The project the task lands in: a recognised #project wins over the context.
    private var projectTarget: CaptureTarget {
        if let token = recognised.first(where: { $0.kind == .project }), let project = token.project {
            return .project(project)
        }
        return target
    }

    /// A sample line as the server's parse route would read it (the prototype fakes
    /// the response).
    private func fillExample() {
        let german = store.language == .german
        let home = store.project(Fixtures.SampleProject.home.id(store.language))
        let parts: [(String, RecognisedToken.Kind?)] = german
            ? [("Klempner ", nil), ("morgen um 9", .date), (" anrufen ", nil), ("p1", .priority), (" ", nil),
               ("#\(home?.name ?? "Zuhause")", .project)]
            : [("Call the plumber ", nil), ("tomorrow at 9", .date), (" ", nil), ("p1", .priority), (" ", nil),
               ("#\(home?.name ?? "Home")", .project)]
        var line = AttributedString()
        for (part, kind) in parts {
            var piece = AttributedString(part)
            if kind != nil {
                piece.foregroundColor = Color.iris
                piece.backgroundColor = Color.iris.opacity(0.12)
            }
            line += piece
        }
        text = line
        recognised = [
            RecognisedToken(kind: .date, title: german ? "Morgen, 09:00" : "Tomorrow, 9:00", symbol: "calendar",
                            tint: .iris),
            RecognisedToken(kind: .priority, title: german ? "Priorität 1" : "Priority 1", symbol: "flag.fill",
                            tint: .red),
            RecognisedToken(kind: .project, title: home?.name ?? "", symbol: "circle.fill",
                            tint: UserColor.color(home?.color) ?? .secondary, project: home),
        ]
    }
}

/// Something the parse route recognised in the typed line.
struct RecognisedToken: Identifiable, Hashable {
    enum Kind: Hashable {
        case date
        case priority
        case project
    }

    let id = UUID()
    var kind: Kind
    var title: String
    var symbol: String
    var tint: Color
    var project: Project?
}

/// A Quick Add chip: a set value (tinted, with ×) or an empty slot to fill.
struct Chip: View {
    let symbol: String
    let title: Text
    var tint: Color = .secondary
    var isSet = false
    var onClear: (() -> Void)?

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: symbol)
                .foregroundStyle(tint)
            title
                .foregroundStyle(isSet ? .primary : .secondary)
            if isSet, let onClear {
                Button(action: onClear) {
                    Image(systemName: "xmark")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(lab: "Keep as text"))
            }
        }
        .font(.subheadline.weight(.medium))
        .padding(.horizontal, Spacing.medium)
        .padding(.vertical, 7)
        .background(
            Capsule().fill(isSet ? AnyShapeStyle(tint.opacity(0.14)) : AnyShapeStyle(.fill.tertiary)))
        .frame(minHeight: 44)
    }
}
#endif
