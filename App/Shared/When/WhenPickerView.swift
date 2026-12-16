import OpenTodoDesignSystem
import OpenTodoFeatures
import OpenTodoModel
import OpenTodoRepository
import SwiftUI

/// What the When picker plans.
enum WhenPickerMode {
    /// One or more tasks: every quick choice, applied as commands. Several tasks come
    /// from Overdue › Reschedule.
    case tasks([TaskItem])
    /// Quick Add's task before it exists (``QuickAddDraft/task(createdAt:)``): every quick
    /// choice too, This Evening and Someday included (issue #121), applied to the draft.
    case draft(TaskItem)
}

/// The **When** picker (WP-37b, issue #86; docs/ux-concept.md §3.2 "When"): compact
/// quick choices (Today, This Evening, Tomorrow, Weekend, Next Week, Someday, No Date),
/// the month calendar right below them, and an optional time.
///
/// - **iPhone** (``Style/sheet``): a sheet at the large detent
///   (``SwiftUI/View/whenSheetPresentation()``), so the quick choices and the calendar
///   are both on screen without scrolling (issue #406: the choices used to be two-line
///   tiles that filled a medium sheet and hid the calendar). The time (a switch,
///   **Include Time**, and below it the **Time** itself) and the note on Someday follow
///   the calendar. A quick choice, a day in the calendar or No
///   Date applies at once and closes the sheet ("A tap sets the date and closes the
///   sheet; a task keeps its time", upstream docs/phone-screens.md v1.15.0). Set a time
///   first to apply it with the day; Done (✓, shown only while a changed time waits,
///   W-6) applies it to the day selected in the calendar.
/// - **Mac** (``Style/popover``): a popover. The arrow keys move through the quick
///   choices and No Date (two columns, Tomorrow right below Today), Return applies the
///   highlighted one, Esc closes. ⌘S ↓ ↩ reschedules to tomorrow. A day in the calendar
///   is applied with Set Date, so arrow keys in the calendar don't apply every day they
///   pass.
///
/// VoiceOver reads each choice with the date it means ("Tomorrow, Tuesday 8 December",
/// ``WhenPlanner/accessibilityLabel(for:title:locale:)``); the current plan has the
/// Selected trait. At accessibility text sizes the choices stack in one column and the
/// sheet scrolls; a **Choose a Date…** row above them scrolls to the calendar, so it is
/// found without hunting (issue #406).
struct WhenPickerView: View {
    enum Style {
        case sheet
        case popover
    }

    let mode: WhenPickerMode
    var style = Style.sheet
    /// Applies a choice. The presenter closes the picker.
    let onPick: (WhenChoice, WhenTime) -> Void
    let onCancel: () -> Void

    @Environment(\.calendar) private var calendar
    @Environment(\.locale) private var locale
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The graphical calendar's height on iOS (``calendarPicker``): six weeks with the month
    /// header. The Mac's calendar keeps its own, smaller size.
    @ScaledMetric(relativeTo: .body) private var calendarHeight: CGFloat = 340
    /// Weekend's day (``WhenPreferences``); Settings (WP-42, #87) will change it.
    @AppStorage(WhenPreferences.weekendDayKey) private var weekend = WhenWeekendDay.default
    /// The account's week start, for Next Week (issue #121), and its day start, for Today
    /// and Tomorrow (issue #139).
    @Environment(\.repository) private var repository
    @State private var weekStart = WhenWeekStart.system
    @State private var clock = Date()
    /// The snapshot tests' fixed time (issue #252); `nil` in the app.
    @Environment(\.fixedNow) private var fixedNow
    /// The snapshot tests' changed time (``EnvironmentValues/whenPickerChangedTime``);
    /// `nil` in the app.
    @Environment(\.whenPickerChangedTime) private var changedTime
    @State private var selectedDate: Date?
    @State private var hasTime: Bool?
    @State private var time: Date?
    /// The keyboard highlight in the popover: an index into ``keyItems``.
    @State private var highlighted = 0
    @FocusState private var isChoicesFocused: Bool

    // MARK: - Model

    private var now: Date { fixedNow ?? clock }

    private var planner: WhenPlanner {
        WhenPlanner(
            now: now, calendar: calendar, weekStart: weekStart, weekend: weekend,
            dayStartMinutes: repository.dayStartMinutes)
    }

    private var tasks: [TaskItem] {
        if case let .tasks(tasks) = mode { return tasks }
        return []
    }

    /// The due date the picker starts from: the task's (one task) or Quick Add's.
    private var existingDue: Due? {
        switch mode {
        case let .tasks(tasks): tasks.count == 1 ? tasks[0].due : nil
        case let .draft(task): task.due
        }
    }

    private var options: [WhenOption] { planner.options(WhenChoice.taskQuickChoices) }

    /// What the arrow keys move through: the quick choices, then No Date.
    private var keyItems: [WhenOption] {
        options + [WhenOption(choice: .noDate, day: nil)]
    }

    private func isCurrent(_ choice: WhenChoice) -> Bool {
        switch mode {
        case let .tasks(tasks):
            guard tasks.count == 1 else { return false }
            return planner.isCurrent(choice, for: tasks[0])
        case let .draft(task):
            return planner.isCurrent(choice, for: task)
        }
    }

    // MARK: - Time

    private var initialWallTime: WallTime? { existingDue.flatMap { $0.local(in: calendar).time } }

    private var hasTimeBinding: Binding<Bool> {
        Binding { hasTime ?? (changedTime != nil || initialWallTime != nil) } set: { hasTime = $0 }
    }

    private var timeBinding: Binding<Date> {
        Binding {
            time ?? date(for: planner.today, at: changedTime ?? initialWallTime ?? WallTime(hour: 9))
        } set: { time = $0 }
    }

    /// The time the chosen day gets: kept unless the user changed the time row.
    private var whenTime: WhenTime {
        let isOn = hasTimeBinding.wrappedValue
        guard isOn else { return initialWallTime == nil ? .keep : .allDay }
        let comps = calendar.dateComponents([.hour, .minute], from: timeBinding.wrappedValue)
        let wallTime = WallTime(hour: comps.hour ?? 9, minute: comps.minute ?? 0)
        return wallTime == initialWallTime ? .keep : .at(wallTime)
    }

    private var selectedDay: CalendarDay {
        CalendarDay(selectedDateBinding.wrappedValue, in: calendar)
    }

    private var selectedDateBinding: Binding<Date> {
        Binding {
            selectedDate ?? date(for: existingDue?.local(in: calendar).date ?? planner.today, at: WallTime(hour: 12))
        } set: { newValue in
            let changed = CalendarDay(newValue, in: calendar) != selectedDay
            selectedDate = newValue
            // iPhone: a tap on a day applies it. The Mac waits for Set Date.
            if changed, style == .sheet {
                onPick(.date(CalendarDay(newValue, in: calendar)), whenTime)
            }
        }
    }

    private func date(for day: CalendarDay, at time: WallTime) -> Date {
        calendar.date(from: DateComponents(
            year: day.year, month: day.month, day: day.day, hour: time.hour, minute: time.minute)) ?? now
    }

    // MARK: - Body

    var body: some View {
        Group {
            switch style {
            case .sheet: sheet
            case .popover: popover
            }
        }
        .task {
            for await value in repository.weekStart() { weekStart = value }
        }
    }

    private var title: Text {
        tasks.count > 1 ? Text("Reschedule", tableName: "When") : Text("When", tableName: "When")
    }

    private var sheet: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                ScrollView {
                    // 12 pt between the parts: with 16 the note on Someday ended inside the
                    // sheet's bottom corner on an iPhone 17 (issue #428).
                    VStack(alignment: .leading, spacing: Spacing.m) {
                        if dynamicTypeSize.isAccessibilitySize {
                            chooseDateRow(proxy)
                        }
                        choices
                        calendarPicker
                            .id(Self.calendarID)
                        timeRow
                        footer
                    }
                    .padding(.horizontal, 20)
                    .padding(.vertical, Spacing.s)
                }
            }
            .navigationTitle(title)
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(action: onCancel) {
                        Label {
                            Text("Cancel", tableName: "When")
                        } icon: {
                            Image(systemName: "xmark")
                        }
                    }
                    .accessibilityIdentifier("when-cancel")
                }
                // Only while a changed time waits for its day: the quick choices, the
                // calendar's days and No Date apply at once (design review W-6).
                if whenTime != .keep {
                    ToolbarItem(placement: .confirmationAction) {
                        ConfirmingBarButton(title: Text("Done", tableName: "When")) {
                            onPick(.date(selectedDay), whenTime)
                        }
                        .accessibilityHint(
                            Text("Applies the time to the day selected in the calendar", tableName: "When"))
                        .accessibilityIdentifier("when-done")
                    }
                }
            }
        }
        .accessibilityIdentifier("when-picker")
    }

    private var popover: some View {
        VStack(alignment: .leading, spacing: 12) {
            title
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
            choices
                .focusable(interactions: .edit)
                .focusEffectDisabled()
                .focused($isChoicesFocused)
                .onKeyPress(keys: [.upArrow, .downArrow, .leftArrow, .rightArrow, .return]) { press in
                    handle(press.key)
                }
            Divider()
            calendarPicker
            timeRow
            HStack {
                Spacer()
                Button {
                    onPick(.date(selectedDay), whenTime)
                } label: {
                    Text("Set Date", tableName: "When")
                }
                .disabled(selectedDate == nil && whenTime == .keep)
                .accessibilityIdentifier("when-set-date")
            }
        }
        .padding(16)
        .frame(width: 320)
        .onAppear { isChoicesFocused = true }
        // A container of its own: on the Mac an identifier on a plain stack goes to every
        // element inside it and replaces theirs ("when-choice-tomorrow", issue #105).
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("when-picker")
    }

    /// The popover's arrow keys: two columns, so ↓ from Today is Tomorrow.
    private func handle(_ key: KeyEquivalent) -> KeyPress.Result {
        let last = keyItems.count - 1
        switch key {
        case .downArrow: highlighted = min(highlighted + 2, last)
        case .upArrow: highlighted = max(highlighted - 2, 0)
        case .rightArrow: highlighted = min(highlighted + 1, last)
        case .leftArrow: highlighted = max(highlighted - 1, 0)
        case .return:
            let choice = keyItems[min(highlighted, last)].choice
            onPick(choice, whenTime)
        default: return .ignored
        }
        return .handled
    }

    // MARK: - Parts

    /// Two columns; one at accessibility text sizes.
    private var columnCount: Int { dynamicTypeSize.isAccessibilitySize ? 1 : 2 }

    /// What the calendar is called for ``chooseDateRow(_:)``'s scrolling.
    private static let calendarID = "when-calendar"

    /// At accessibility text sizes the stacked choices push the calendar off the screen;
    /// this row above them scrolls to it (issue #406).
    private func chooseDateRow(_ proxy: ScrollViewProxy) -> some View {
        Button {
            withAnimation(reduceMotion ? nil : .default) { proxy.scrollTo(Self.calendarID, anchor: .top) }
        } label: {
            Label {
                Text("Choose a Date…", tableName: "When")
            } icon: {
                Image(systemName: "calendar")
            }
            .font(.body.weight(.semibold))
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityHint(Text("Scrolls to the calendar", tableName: "When"))
        .accessibilityIdentifier("when-choose-date")
    }

    /// The quick choices and No Date (``keyItems``) in a grid whose rows are as tall as
    /// their tallest tile (design review W-3), No Date last (W-5).
    private var choices: some View {
        let items = Array(keyItems.enumerated())
        let rows = stride(from: 0, to: items.count, by: columnCount).map {
            Array(items[$0..<min($0 + columnCount, items.count)])
        }
        return Grid(alignment: .topLeading, horizontalSpacing: Spacing.s, verticalSpacing: Spacing.s) {
            ForEach(rows, id: \.first?.offset) { row in
                GridRow {
                    ForEach(row, id: \.element.id) { index, option in
                        tile(option, isHighlighted: style == .popover && isChoicesFocused && highlighted == index)
                    }
                    if row.count < columnCount {
                        Color.clear
                            .gridCellUnsizedAxes([.horizontal, .vertical])
                    }
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private func tile(_ option: WhenOption, isHighlighted: Bool) -> some View {
        WhenChoiceTile(
            choice: option.choice,
            detail: planner.compactDetail(for: option, locale: locale),
            accessibilityLabel: option.choice == .noDate
                ? WhenChoice.noDate.localizedTitle(locale: locale)
                : planner.accessibilityLabel(
                    for: option, title: option.choice.localizedTitle(locale: locale), locale: locale),
            isCurrent: isCurrent(option.choice),
            isHighlighted: isHighlighted
        ) {
            // No Date keeps nothing of a time; a date keeps the task's time unless changed.
            onPick(option.choice, option.choice == .noDate ? .keep : whenTime)
        }
    }

    private var calendarPicker: some View {
        DatePicker(selection: selectedDateBinding, displayedComponents: .date) {
            Text("Date", tableName: "When")
        }
        .datePickerStyle(.graphical)
        // A set height, growing with the text size: left to itself the calendar settles on
        // one of two heights (rows of 42 or 46 points), and everything below it moves.
        #if os(iOS)
        .frame(height: calendarHeight)
        #endif
        .accessibilityIdentifier("when-calendar")
    }

    /// The switch says what it does ("Include Time" / "Mit Uhrzeit"), the row below it
    /// names its value ("Time" / "Uhrzeit"); both used to be called "Time" (issue #428).
    private var timeRow: some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle(isOn: hasTimeBinding) {
                Label {
                    Text("Include Time", tableName: "When")
                } icon: {
                    Image(systemName: "clock")
                        .foregroundStyle(.secondary)
                }
            }
            .accessibilityIdentifier("when-time-toggle")
            if hasTimeBinding.wrappedValue {
                DatePicker(selection: timeBinding, displayedComponents: .hourAndMinute) {
                    Text("Time", tableName: "When")
                }
                .accessibilityIdentifier("when-time")
            }
        }
    }

    @ViewBuilder
    private var footer: some View {
        Text("Someday parks a task: it leaves Today and the Inbox until you give it a date.", tableName: "When")
            .font(.footnote)
            .foregroundStyle(.secondaryText)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// One compact choice (issue #406): its symbol and name on one line, with the weekday it
/// means at the trailing edge where that helps and fits
/// (``WhenPlanner/compactDetail(for:locale:)``); the accent's fill, border and a checkmark
/// for the current plan, and a ring for the popover's keyboard highlight. VoiceOver reads
/// the name with the full date.
///
/// The name stays on one line while it fits. The weekday follows it on that line where
/// there is room ("Wochenende  Sa"), and moves below the name where there is not
/// ("Nächste Woche" over "Mo" in a German two-column tile, issue #428): every dated
/// choice says its weekday in every language. At the accessibility text sizes, where the
/// choices fill the screen in one column, a weekday that does not fit its line is left
/// out instead. Only a name that is wider than the tile wraps, between its words (any
/// name at the largest text sizes).
///
/// The name takes the room between the symbol and what follows it; there is no spacer,
/// which cost a second gap ("Nächste Woche" was half a point too wide for its tile and
/// wrapped, and "Wochenende" lost its weekday).
struct WhenChoiceTile: View {
    let choice: WhenChoice
    let detail: String?
    let accessibilityLabel: String
    let isCurrent: Bool
    let isHighlighted: Bool
    let action: () -> Void

    @Environment(\.locale) private var locale
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .callout) private var symbolWidth: CGFloat = 22

    /// Between the symbol's column and the name. More at the accessibility text sizes:
    /// a wide symbol (Weekend's sofa) is wider than its column and touched the name
    /// there (issue #428).
    private var symbolSpacing: CGFloat { dynamicTypeSize.isAccessibilitySize ? Spacing.l : Spacing.s }

    var body: some View {
        Button(action: action) {
            ViewThatFits(in: .horizontal) {
                label(showsDetail: true, wraps: false)
                if let detail {
                    if !dynamicTypeSize.isAccessibilitySize {
                        stackedLabel(detail: detail)
                    }
                    label(showsDetail: false, wraps: false)
                }
                label(showsDetail: false, wraps: true)
            }
            .choiceTileBackground(
                isCurrent: isCurrent, isHighlighted: isHighlighted, fillsHeight: true, isCompact: true)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(verbatim: accessibilityLabel))
        .accessibilityAddTraits(isCurrent ? .isSelected : [])
        .accessibilityIdentifier("when-choice-\(choice.identifier)")
    }

    private func label(showsDetail: Bool, wraps: Bool) -> some View {
        HStack(alignment: .center, spacing: symbolSpacing) {
            symbol
            HStack(alignment: .center, spacing: Spacing.s) {
                name(wraps: wraps)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if showsDetail, let detail {
                    detailText(detail)
                }
                checkmark
            }
        }
    }

    /// The name with its weekday below it, for a tile too narrow for both on one line.
    private func stackedLabel(detail: String) -> some View {
        HStack(alignment: .center, spacing: symbolSpacing) {
            symbol
            HStack(alignment: .center, spacing: Spacing.s) {
                VStack(alignment: .leading, spacing: 0) {
                    name(wraps: false)
                    detailText(detail)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                checkmark
            }
        }
    }

    private var symbol: some View {
        Image(systemName: choice.symbolName)
            .font(.callout)
            .foregroundStyle(choice.tint)
            .frame(width: symbolWidth, alignment: .center)
    }

    private func detailText(_ detail: String) -> some View {
        Text(verbatim: detail)
            .font(.footnote)
            // 4.5:1 on the tile's fill in both appearances (design review W-2).
            .foregroundStyle(.secondaryTextOnFill)
            .lineLimit(1)
            .fixedSize()
    }

    @ViewBuilder
    private var checkmark: some View {
        if isCurrent {
            Image(systemName: "checkmark")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.tint)
        }
    }

    @ViewBuilder
    private func name(wraps: Bool) -> some View {
        if wraps {
            choice.title
                .keepsWordsWhole(choice.localizedTitle(locale: locale))
                .font(.callout.weight(.medium))
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
        } else {
            choice.title
                .font(.callout.weight(.medium))
                .foregroundStyle(.primary)
                .lineLimit(1)
                .fixedSize()
        }
    }
}

extension View {
    /// How every iPhone When sheet is presented (issue #406): at the large detent, so the
    /// quick choices and the month calendar are on screen together, with the drag
    /// indicator. A medium detent showed the choices alone.
    func whenSheetPresentation() -> some View {
        presentationDetents([.large])
            .presentationDragIndicator(.visible)
    }
}
