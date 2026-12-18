#if os(iOS)
import OpenTodoDesignSystem
import OpenTodoFeatures
import OpenTodoModel
import SwiftUI

/// The week strip under the Upcoming title: the seven fixed days, the marked one on a
/// disc in the accent colour (Iris by default), a dot under days with tasks. The dot
/// is decoration; VoiceOver reads each day as a button "Friday, 13 March", value
/// "2 tasks", selected when marked. It sits in the top bar slot (`safeAreaBar`), so
/// the system's scroll edge effect keeps it legible over the list. Like the tab bar it
/// stops growing at the largest standard text size; at accessibility sizes a long
/// press shows the day's full date in the large content viewer ("Friday, 13 March"), as
/// VoiceOver reads it, not only the narrow weekday and number (plan U2). The cap sits on
/// each day's label (``WeekStripDayLabel``), so the disc's scaled size is read under it and stays
/// within the day's column (at AX5 it grew to twice the column, issue #272), while the
/// button with its VoiceOver label and the large content viewer keeps the user's size.
///
/// The strip spans the whole width at the top edge, so on iPhone Duo the fold (when
/// partly folded) or the inner display's camera can lie across it. The days then share
/// the free stretches beside them (``ReservedSpanSlots``), from the regions SwiftUI
/// reports (`GeometryProxy.reservedRegions(kind:options:layoutDirectionBehavior:)`,
/// iOS 27.1; issue #187). Earlier systems have no such regions and get the even split.
///
/// A task dragged onto a day moves to that day (issue #336, ``onDrop``).
struct UpcomingWeekStrip: View {
    let days: [UpcomingStripDay]
    let selection: CalendarDay
    let onSelect: (CalendarDay) -> Void
    /// A task dropped on a day (issue #336); `nil` takes no drops.
    var onDrop: (@Sendable (CalendarDay, [TaskDragItem]) -> Void)?

    @Environment(\.calendar) private var calendar
    /// The fold and a camera where they cross the strip, in the strip's coordinates.
    @State private var reservedSpans: [ReservedSpanSlots.Span] = []

    var body: some View {
        // Only a week that crosses into a new month names it, above that month's first day
        // (design review U-1); the subtitle names the marked day's month.
        let monthStarts = UpcomingStripDay.monthStarts(days.map(\.day))
        WeekStripLayout(reserved: reservedSpans, minimumSlotWidth: CompletionButton.minimumHitSize) {
            ForEach(days) { day in
                if let date = day.day.start(in: calendar) {
                    dayButton(
                        day, date: date, isSelected: day.day == selection,
                        month: monthStarts.isEmpty ? .absent : (monthStarts.contains(day.day) ? .shown : .blank))
                }
            }
        }
        .onGeometryChange(for: [ReservedSpanSlots.Span].self) { proxy in
            if #available(iOS 27.1, *) {
                // Active regions only: a fold that lies flat (fully open) divides nothing.
                let regions = proxy.reservedRegions(kind: .division) + proxy.reservedRegions(kind: .occlusion)
                return regions.map { region in
                    ReservedSpanSlots.Span(minX: Double(region.frame.minX), maxX: Double(region.frame.maxX))
                }
            }
            return []
        } action: { reservedSpans = $0 }
        .padding(.horizontal, 8)
        // Room between the title's subtitle and the strip, so they don't read as one block
        // (design review U-1).
        .padding(.top, 8)
        .padding(.bottom, 4)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("upcoming-week-strip")
    }

    private func dayButton(
        _ day: UpcomingStripDay, date: Date, isSelected: Bool, month: WeekStripDayLabel.MonthLine
    ) -> some View {
        Button {
            onSelect(day.day)
        } label: {
            WeekStripDayLabel(date: date, hasTasks: day.taskCount > 0, isSelected: isSelected, month: month)
                .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                .frame(maxWidth: .infinity, minHeight: 44)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .pointerHighlight()
        .accessibilityLabel(Text(date, format: .dateTime.weekday(.wide).day().month(.wide)))
        // Voice Control: the day's number as shown ("12"), then the full date (issue #413).
        .accessibilityInputLabels([
            Text(date, format: .dateTime.day()), Text(date, format: .dateTime.weekday(.wide).day().month(.wide)),
        ])
        .accessibilityValue(Text("\(day.taskCount) tasks", tableName: "Upcoming"))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        // The whole date, as VoiceOver reads it ("Friday, 13 March"): the day's own label
        // stops growing at the largest standard size and shows only the narrow weekday and
        // the day's number (plan U2).
        .accessibilityShowsLargeContentViewer {
            Text(date, format: .dateTime.weekday(.wide).day().month(.wide))
        }
        .accessibilityIdentifier("week-strip-\(day.day)")
        .dropDestination(for: TaskDragItem.self, isEnabled: onDrop != nil) {
            [onDrop, day = day.day] (items: [TaskDragItem], _: DropSession) in
            onDrop?(day, items)
        }
    }
}

/// One day of the week strip: the month's short name where a new month begins, the
/// narrow weekday, the day number (on the accent disc when marked) and the dot for days
/// with tasks. A view of its own, so `disc` is scaled with the text size the strip caps it
/// to, not the screen's.
private struct WeekStripDayLabel: View {
    /// The line above the weekday that names a month.
    enum MonthLine {
        /// The week stays in one month: no such line.
        case absent
        /// Another day begins the month: the line is kept empty, so the days line up.
        case blank
        /// This day begins a month: "Apr".
        case shown
    }

    let date: Date
    let hasTasks: Bool
    let isSelected: Bool
    let month: MonthLine

    @ScaledMetric(relativeTo: .body) private var disc: CGFloat = 36

    var body: some View {
        VStack(spacing: 4) {
            if month != .absent {
                Text(date, format: .dateTime.month(.abbreviated))
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.tint)
                    .opacity(month == .shown ? 1 : 0)
            }
            Text(date, format: .dateTime.weekday(.narrow))
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.secondaryText)
            Text(date, format: .dateTime.day())
                .font(.body.weight(isSelected ? .bold : .regular))
                .fontDesign(.rounded)
                .monospacedDigit()
                .foregroundStyle(isSelected ? AnyShapeStyle(.onAccent) : AnyShapeStyle(.primary))
                .frame(minWidth: disc, minHeight: disc)
                .background {
                    if isSelected {
                        Circle().fill(.tint)
                    }
                }
            Circle()
                .fill(hasTasks ? AnyShapeStyle(.secondary) : AnyShapeStyle(.clear))
                .frame(width: 4, height: 4)
        }
    }
}

/// The week strip's days side by side, each in its slot from ``ReservedSpanSlots``: an
/// even split, or around the fold and a camera. The slots come from the width the
/// strip gets, so they follow every resize (folding, rotating).
private struct WeekStripLayout: Layout {
    var reserved: [ReservedSpanSlots.Span]
    var minimumSlotWidth: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let ideal = subviews.map { $0.sizeThatFits(.unspecified).width }.reduce(0, +)
        let width = proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? ideal
        let slotWidth = width / CGFloat(max(subviews.count, 1))
        let height = subviews.map { $0.sizeThatFits(ProposedViewSize(width: slotWidth, height: nil)).height }.max()
        return CGSize(width: width, height: height ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let slots = ReservedSpanSlots.slots(
            count: subviews.count, width: Double(bounds.width), reserved: reserved,
            minimumWidth: Double(minimumSlotWidth))
        for (subview, slot) in zip(subviews, slots) {
            subview.place(
                at: CGPoint(x: bounds.minX + CGFloat(slot.minX), y: bounds.minY),
                anchor: .topLeading,
                proposal: ProposedViewSize(width: CGFloat(slot.width), height: bounds.height))
        }
    }
}
#endif
