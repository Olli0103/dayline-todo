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
/// stays in place.
struct PhoneAccessory: View {
    let context: QuickAddContext
    let undo: UndoCoordinator
    var hidesQuickAddConfirmation = false

    @Environment(\.quickAdd) private var quickAdd
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.phoneUndo) private var phoneUndo

    var body: some View {
        Group {
            if let step = undo.latestUndo {
                AccessoryStatus(
                    message: UndoActionText.text(for: step.action), showsMessage: undo.toast != nil, context: context
                ) {
                    if phoneUndo?.undo() != true { Task { await undo.undo() } }
                }
                .accessibilityIdentifier("accessory-undo-status")
                .transition(stateTransition)
            } else if let quickAdd, let saved = quickAdd.lastSaved {
                AccessoryStatus(
                    message: QuickAddStatusText.text(for: saved, in: quickAdd),
                    showsMessage: !hidesQuickAddConfirmation || quickAdd.undoFailure != nil, context: context
                ) {
                    if phoneUndo?.undo() != true { Task { await quickAdd.undoLastSave() } }
                }
                .accessibilityIdentifier("quick-add-confirmation")
                .transition(stateTransition)
            } else {
                QuickAddAccessoryButton(context: context)
                    .transition(stateTransition)
            }
        }
        .animation(stateAnimation, value: undo.toast)
        .animation(stateAnimation, value: quickAdd?.lastSaved)
        // Like the tab bar, the accessory stops growing at the largest standard size;
        // its buttons show in the large content viewer at accessibility sizes.
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
    }

    /// Add task and the status replace each other with a blur; with Reduce Motion they
    /// cross-fade, without scaling (docs/design.md: "With Reduce Motion the same changes happen
    /// as cross-fades").
    private var stateTransition: AnyTransition {
        reduceMotion ? .opacity : AnyTransition(.blurReplace)
    }

    private var stateAnimation: Animation {
        reduceMotion ? .easeInOut(duration: 0.2) : .snappy
    }
}

/// "Completed: Buy milk" with Undo and a compact Add task button. While the tab bar is
/// minimised (inline placement) only the two buttons show; Undo then carries the
/// message for VoiceOver.
///
/// A vertical divider and some room set Undo and Add task apart: side by side in the same
/// tint they read as one control, and testers tapped one for the other (TestFlight
/// feedback). The message keeps to one line; at accessibility text sizes a long press
/// shows it whole in the large content viewer.
private struct AccessoryStatus: View {
    let message: Text
    let showsMessage: Bool
    let context: QuickAddContext
    let onUndo: () -> Void

    @Environment(\.tabViewBottomAccessoryPlacement) private var placement

    private var isInline: Bool { placement == .inline }

    var body: some View {
        HStack(spacing: 8) {
            if !isInline, showsMessage {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(.tint)
                    .accessibilityHidden(true)
                message
                    .font(.subheadline)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityShowsLargeContentViewer {
                        Label {
                            message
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
            .accessibilityValue(isInline || !showsMessage ? message : Text(verbatim: ""))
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
        .frame(maxWidth: .infinity, alignment: isInline || !showsMessage ? .center : .leading)
        .accessibilityElement(children: .contain)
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
        if let name = model.projects.name(for: task.projectID) {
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
}
#endif
