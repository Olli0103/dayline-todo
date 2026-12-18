#if os(iOS)
import OpenTodoDesignSystem
import OpenTodoFeatures
import OpenTodoModel
import SwiftUI

/// The content of the tab bar's bottom accessory (docs/design.md, "Add task";
/// docs/ux-concept.md §4.5):
///
/// - normally **Add task** with where the task goes (``QuickAddAccessoryButton``);
/// - after completing a task or another undoable change, "Completed: Buy milk · Undo";
/// - after a Quick Add save, "Added to Inbox · Undo".
///
/// The two status states are the system's own accessory, not a toast of our own. They
/// keep a compact Add task button next to Undo, so capture stays one tap away in
/// every state; a divider sets the two apart. The status text can time out while Undo
/// stays in place. At the accessibility text sizes the status shows above the accessory
/// instead, where it wraps (``PhoneAccessoryStatusBar``, ``CaptureStatusPlacement``).
struct PhoneAccessory: View {
    let context: QuickAddContext
    let undo: UndoCoordinator
    var hidesQuickAddConfirmation = false

    @Environment(\.quickAdd) private var quickAdd
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.phoneUndo) private var phoneUndo
    /// A wide capture bar has no tab bar. A tab bar gets the size of its enclosing
    /// scene, before UIKit caps it for the accessory.
    private var tabBarTextSize: DynamicTypeSize?

    func inTabBar(at size: DynamicTypeSize) -> Self {
        var copy = self
        copy.tabBarTextSize = size
        return copy
    }

    init(context: QuickAddContext, undo: UndoCoordinator, hidesQuickAddConfirmation: Bool = false) {
        self.context = context
        self.undo = undo
        self.hidesQuickAddConfirmation = hidesQuickAddConfirmation
    }

    var body: some View {
        let motion = AccessoryMotion(reduceMotion: reduceMotion)
        let message = AccessoryMessage.current(
            undo: undo, quickAdd: quickAdd, hidesQuickAddConfirmation: hidesQuickAddConfirmation)
        Group {
            if undo.latestUndo != nil, let message {
                AccessoryStatus(
                    message: message, tabBarTextSize: tabBarTextSize, context: context
                ) {
                    if phoneUndo?.undo() != true { Task { await undo.undo() } }
                }
                .accessibilityIdentifier("accessory-undo-status")
                .transition(motion.transition)
            } else if let quickAdd, let message {
                // No change to undo: the message is Quick Add's last save (AccessoryMessage).
                AccessoryStatus(
                    message: message, tabBarTextSize: tabBarTextSize, context: context
                ) {
                    if phoneUndo?.undo() != true { Task { await quickAdd.undoLastSave() } }
                }
                .accessibilityIdentifier("quick-add-confirmation")
                .transition(motion.transition)
            } else {
                QuickAddAccessoryButton(context: context)
                    .transition(motion.transition)
            }
        }
        .animation(motion.animation, value: undo.toast)
        .animation(motion.animation, value: quickAdd?.lastSaved)
        // Like the tab bar, the accessory stops growing at the largest standard size;
        // its buttons show in the large content viewer at accessibility sizes, and the
        // status moves above it (PhoneAccessoryStatusBar).
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
    }
}

/// What the accessory says beside its Undo, and whether it says it now.
@MainActor
struct AccessoryMessage {
    let text: Text
    /// The text times out after a few seconds while Undo stays; it stays while VoiceOver
    /// runs.
    let isShown: Bool

    /// The latest change's status, else that of Quick Add's last save; `nil` while the
    /// accessory offers Add Task.
    static func current(
        undo: UndoCoordinator, quickAdd: QuickAddModel?, hidesQuickAddConfirmation: Bool
    ) -> AccessoryMessage? {
        if let step = undo.latestUndo {
            return AccessoryMessage(text: UndoActionText.text(for: step.action), isShown: undo.toast != nil)
        }
        if let quickAdd, let saved = quickAdd.lastSaved {
            return AccessoryMessage(
                text: QuickAddStatusText.text(for: saved, in: quickAdd),
                isShown: !hidesQuickAddConfirmation || quickAdd.undoFailure != nil)
        }
        return nil
    }
}

/// How the accessory's states, and the status above it, come and go: with a blur, and
/// with Reduce Motion as a cross-fade, without scaling (docs/design.md: "With Reduce
/// Motion the same changes happen as cross-fades").
@MainActor
private struct AccessoryMotion {
    let reduceMotion: Bool

    var transition: AnyTransition {
        reduceMotion ? .opacity : AnyTransition(.blurReplace)
    }

    var animation: Animation {
        reduceMotion ? .easeInOut(duration: 0.2) : .snappy
    }
}

/// "Completed: Buy milk" with Undo and a compact Add task button. While the tab bar is
/// minimised (inline placement) only the two buttons show; Undo then carries the
/// message for VoiceOver.
///
/// A vertical divider and some room set Undo and Add task apart: side by side in the same
/// tint they read as one control, and testers tapped one for the other (TestFlight
/// feedback). The message keeps to one line. At the accessibility text sizes it shows
/// above the tab bar's accessory instead, where it wraps (``PhoneAccessoryStatusBar``),
/// and Undo carries it; in the wide layout's capture bar a long press shows it whole in
/// the large content viewer (``CaptureStatusPlacement``).
private struct AccessoryStatus: View {
    let message: AccessoryMessage
    let tabBarTextSize: DynamicTypeSize?
    let context: QuickAddContext
    let onUndo: () -> Void

    @Environment(\.tabViewBottomAccessoryPlacement) private var placement

    /// Outside a tab bar the accessory is the wide layout's capture bar.
    private var host: CaptureStatusPlacement.Host {
        guard tabBarTextSize != nil else { return .captureBar }
        return placement == .inline ? .tabBarInline : .tabBar
    }

    var body: some View {
        let layout = CaptureStatusPlacement(
            host: host, showsText: message.isShown, isAccessibilitySize: tabBarTextSize?.isAccessibilitySize == true)
        HStack(spacing: 8) {
            if layout.showsTextBesideUndo {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(.tint)
                    .accessibilityHidden(true)
                message.text
                    .font(.subheadline)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityShowsLargeContentViewer {
                        Label {
                            message.text
                        } icon: {
                            Image(systemName: "checkmark.circle.fill")
                        }
                    }
                    .accessibilityIdentifier("undo-status-message")
            }
            Button(action: onUndo) {
                Text("Undo")
                    .fontWeight(.semibold)
                    .padding(.horizontal, 8)
                    .frame(minWidth: CompletionButton.minimumHitSize, minHeight: CompletionButton.minimumHitSize)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .buttonShapeWhenShown()
            .keyboardShortcut("z", modifiers: .command)
            .foregroundStyle(.tint)
            .accessibilityValue(layout.undoCarriesText ? message.text : Text(verbatim: ""))
            .accessibilityShowsLargeContentViewer()
            // The message gives way first: Undo's word is never cut ("Widerr…" at the
            // largest size in German).
            .layoutPriority(1)
            .accessibilityIdentifier("undo-button")
            Divider()
                .frame(height: 24)
                .padding(.horizontal, 4)
                .accessibilityHidden(true)
            CompactAddTaskButton(context: context)
        }
        .padding(.horizontal, 16)
        .frame(maxWidth: .infinity, alignment: layout.showsTextBesideUndo ? .leading : .center)
        .accessibilityElement(children: .contain)
    }
}

/// The status of the accessory's Undo at the accessibility text sizes, in a bar of its own
/// just above the accessory (``CaptureStatusPlacement``, plan U2). The accessory stops
/// growing at the largest standard size and its one line cut a long status short
/// ("Erledig…" at AX5); here it wraps at the user's text size over the full width, up to
/// a few lines. Undo and Add Task stay in the accessory, and Undo carries the status for
/// VoiceOver, also with the tab bar minimised.
///
/// It comes and goes with the accessory's status text: it times out after a few seconds
/// and stays while VoiceOver runs. The success is announced once, when the change is
/// stored (the shell's `onPerform`); this bar adds no announcement. It sits on the list
/// like the selection bar, in the bottom bar slot, so rows that scroll under it get the
/// scroll edge effect; no glass, it is no control.
struct PhoneAccessoryStatusBar: View {
    let undo: UndoCoordinator
    let hidesQuickAddConfirmation: Bool

    @Environment(\.quickAdd) private var quickAdd
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let motion = AccessoryMotion(reduceMotion: reduceMotion)
        let shown = shownMessage()
        let lineLimit = CaptureStatusPlacement.lineLimitAbove(isCompactHeight: verticalSizeClass == .compact)
        Group {
            if let shown {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(.tint)
                        .accessibilityHidden(true)
                    shown.text
                        .font(.subheadline)
                        .lineLimit(lineLimit)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 8)
                // Large letters in the list can still be read through the scroll edge.
                // Cover only the message, leaving the system tab bar transparent.
                .background(.background, ignoresSafeAreaEdges: [])
                .overlay(alignment: .top) { Divider() }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("accessory-status-above")
                .transition(motion.transition)
            }
        }
        .animation(motion.animation, value: shown != nil)
    }

    /// The accessory's status while it shows and the text size is an accessibility size.
    private func shownMessage() -> AccessoryMessage? {
        guard
            let message = AccessoryMessage.current(
                undo: undo, quickAdd: quickAdd, hidesQuickAddConfirmation: hidesQuickAddConfirmation),
            CaptureStatusPlacement.showsTextAboveTabBar(
                showsText: message.isShown, isAccessibilitySize: dynamicTypeSize.isAccessibilitySize)
        else { return nil }
        return message
    }
}

/// A "+" that opens Quick Add like the full Add task control, for the status states.
private struct CompactAddTaskButton: View {
    let context: QuickAddContext

    @Environment(\.quickAdd) private var quickAdd
    @Environment(\.quickAddNamespace) private var namespace

    var body: some View {
        if let quickAdd {
            Button {
                quickAdd.present(in: context, from: QuickAddAccessoryButton.sourceID)
            } label: {
                Image(systemName: "plus")
                    .fontWeight(.semibold)
                    .frame(minWidth: CompletionButton.minimumHitSize, minHeight: CompletionButton.minimumHitSize)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .buttonShapeWhenShown(in: .circle)
            .foregroundStyle(.tint)
            .modifier(QuickAddTransitionSource(id: QuickAddAccessoryButton.sourceID, namespace: namespace))
            .accessibilityLabel(Text("Add Task", tableName: "QuickAdd"))
            .accessibilityShowsLargeContentViewer {
                Label {
                    Text("Add Task", tableName: "QuickAdd")
                } icon: {
                    Image(systemName: "plus")
                }
            }
            .accessibilityIdentifier("quick-add-open")
        }
    }
}

/// What the accessory says after a Quick Add save: where the task went ("Added to
/// Inbox", "Added to Home", "Added, due Tomorrow"), or that undoing it failed. Uses
/// Quick Add's own strings.
@MainActor
enum QuickAddStatusText {
    static func text(for saved: QuickAddSavedTask, in model: QuickAddModel) -> Text {
        if model.undoFailure != nil {
            return Text("Couldn't undo", tableName: "QuickAdd")
        }
        return Text(verbatim: destination(saved.task, in: model))
    }

    /// The VoiceOver announcement: where the task went and its title.
    static func announcement(for saved: QuickAddSavedTask, in model: QuickAddModel) -> String {
        destination(saved.task, in: model) + ": " + saved.task.title
    }

    private static func destination(_ task: TaskItem, in model: QuickAddModel) -> String {
        if let name = StructureNamePresentation.text(.project, model.projects.name(for: task.projectID)) {
            return String(localized: "Added to \(name)", table: "QuickAdd")
        }
        if let due = task.due {
            let text = DuePresentation(due: due, now: model.dayNow, calendar: .current, locale: .current).text
            return String(localized: "Added, due \(text)", table: "QuickAdd")
        }
        return String(localized: "Added to Inbox", table: "QuickAdd")
    }
}

extension View {
    /// The bottom accessory, turned off where it would cover content (a pushed task
    /// detail, finding F4). Turning it off needs iOS 26.1; on 26.0 it stays.
    @ViewBuilder
    func phoneBottomAccessory(isEnabled: Bool, _ accessory: PhoneAccessory) -> some View {
        if #available(iOS 26.1, *) {
            tabViewBottomAccessory(isEnabled: isEnabled) {
                accessory
            }
        } else {
            tabViewBottomAccessory {
                accessory
            }
        }
    }

    /// The bar above the tab bar's accessory that holds its status at the accessibility
    /// text sizes (``PhoneAccessoryStatusBar``), for a tab's lists and the screens they
    /// push. Empty, and taking no room, while the accessory is off (a pushed task detail
    /// has its Undo in the toolbar; Select mode has its own bar) or the status doesn't show.
    func phoneAccessoryStatus(_ accessory: PhoneAccessory, isEnabled: Bool) -> some View {
        safeAreaBar(edge: .bottom, spacing: 0) {
            if isEnabled {
                PhoneAccessoryStatusBar(
                    undo: accessory.undo, hidesQuickAddConfirmation: accessory.hidesQuickAddConfirmation)
            }
        }
    }
}
#endif
