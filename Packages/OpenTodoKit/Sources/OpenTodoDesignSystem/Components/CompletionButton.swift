#if canImport(SwiftUI)
import OpenTodoModel
import SwiftUI

/// The checkmark that completes a task, separate from the row (docs/design.md
/// principle 2: completing is not editing).
///
/// - The visible circle is ``circleSize`` (24 pt on iPhone, scaled with Dynamic Type)
///   and is the button's layout frame, so a row puts the circle's leading edge on the
///   list's margin and the title ``titleSpacing`` (12 pt) after it (design review L-2).
///   The hit area reaches past that frame to at least 44×44 pt on iPhone
///   (``minimumHitSize``; 28 pt on the Mac) and grows with Dynamic Type.
/// - The state is a symbol (empty circle, filled checkmark), never only a colour, and
///   VoiceOver names the action: "Complete" or "Mark as Not Done".
/// - Priority 1 tints the circle system red, priority 2 orange (``PriorityTint``:
///   #B34700 in light mode); priority 3 and 4 stay neutral (owner decisions,
///   docs/design.md "Task row"). An open tinted circle has a light inner fill of its
///   colour, as in Todoist (owner decision of 2026-12-10). A done circle is the accent
///   colour whatever the priority (design review L-8). The row says the priority in
///   words for VoiceOver and, with Differentiate Without Color, as "P1".
/// - Completing fills the circle (a symbol replace animation) and plays a success
///   haptic; with Reduce Motion the change is a cross-fade.
public struct CompletionButton: View {
    /// The smallest hit area: 44 pt (HIG minimum on iOS and watchOS); 28 pt on the Mac,
    /// where pointer targets are smaller.
    public static var minimumHitSize: CGFloat {
        #if os(macOS)
        28
        #else
        44
        #endif
    }

    /// The visible circle at the default text size: 24 pt on iPhone (design review L-2),
    /// 18 pt on the Mac. It scales with Dynamic Type.
    public static var circleSize: CGFloat {
        #if os(macOS)
        18
        #else
        24
        #endif
    }

    /// The gap between the circle and the title beside it (design review L-2).
    public static let titleSpacing: CGFloat = 12

    /// Where a title beside the circle starts, from the circle's leading edge, at the
    /// default text size: for rows under a title (notes, placeholders) that line up with it.
    public static var titleInset: CGFloat { circleSize + titleSpacing }

    private let isCompleted: Bool
    private let isSkipped: Bool
    private let priority: Int
    private let playsHaptic: Bool
    private let action: () -> Void

    @Environment(\.locale) private var locale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The circle's frame, scaled with the symbol's text style.
    @ScaledMetric(relativeTo: .title2) private var circle: CGFloat = CompletionButton.circleSize

    /// - Parameters:
    ///   - isCompleted: Whether the task is done.
    ///   - isSkipped: The task is a skipped occurrence record (issue #417): the control
    ///     shows the skip mark, neutral, and is named "Undo Skip".
    ///   - priority: The task's priority, 1 (highest) to 4 (none). Tints the circle
    ///     for 1 and 2.
    ///   - playsHaptic: Play the success haptic when `isCompleted` turns `true`. `false`
    ///     where `isCompleted` turns on the tap, before the write is stored (``TaskRow``,
    ///     issue #36): whoever stores the completion plays it then.
    ///   - action: Toggles completion. The caller completes or reopens the task and
    ///     offers undo.
    public init(
        isCompleted: Bool, isSkipped: Bool = false, priority: Int = TaskItem.defaultPriority,
        playsHaptic: Bool = true, action: @escaping () -> Void
    ) {
        self.isCompleted = isCompleted
        self.isSkipped = isSkipped
        self.priority = priority
        self.playsHaptic = playsHaptic
        self.action = action
    }

    @Environment(\.taskHapticsEnabled) private var haptics

    public var body: some View {
        let presentation = CompletionPresentation(
            isCompleted: isCompleted, isSkipped: isSkipped, priority: priority, locale: locale)
        Button(action: action) {
            Image(systemName: presentation.symbolName)
                .font(.title2)
                .foregroundStyle(
                    Self.style(tint: presentation.tint, isCompleted: isCompleted && !presentation.isSkipped))
                .background {
                    if let tint = presentation.tint, !isCompleted {
                        Image(systemName: "circle.fill")
                            .font(.title2)
                            .foregroundStyle(RowTint(.priority(tint)).opacity(PriorityPalette.innerFillOpacity))
                            .accessibilityHidden(true)
                    }
                }
                .contentTransition(reduceMotion ? .opacity : .symbolEffect(.replace.magic(fallback: .replace)))
                .symbolEffect(.bounce, value: !reduceMotion && isCompleted)
                .animation(reduceMotion ? .easeInOut(duration: 0.2) : .snappy, value: isCompleted)
                .frame(width: circle, height: circle)
                // The hit area reaches past the circle to the minimum target size; the
                // layout keeps the circle's own size (design review L-2).
                .padding(hitOutset)
                .contentShape(.rect)
                .padding(-hitOutset)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(verbatim: presentation.actionName))
        .accessibilityIdentifier("completion-button")
        .sensoryFeedback(trigger: isCompleted) { old, new in
            haptics && playsHaptic && !old && new ? .success : nil
        }
    }

    /// How far the hit area reaches past the circle on each side.
    private var hitOutset: CGFloat {
        max(0, (Self.minimumHitSize - circle) / 2)
    }

    /// Priority colour when tinted; otherwise neutral when open and the accent colour
    /// when done. The colours give way to the selected-row foreground on a selected row
    /// (``RowTint``); the neutral system style does that by itself.
    static func style(tint: PriorityPresentation.Tint?, isCompleted: Bool) -> AnyShapeStyle {
        if let tint { return AnyShapeStyle(RowTint(.priority(tint))) }
        return isCompleted ? AnyShapeStyle(RowTint(.accent)) : AnyShapeStyle(.secondary)
    }
}
#endif
