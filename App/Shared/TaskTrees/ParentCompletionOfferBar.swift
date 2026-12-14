import OpenTodoDesignSystem
import OpenTodoFeatures
import SwiftUI

extension View {
    /// "Complete the parent too?" (issue #148): while `offer` has one, a bar at the bottom of
    /// this list with the question and **Keep Open** and **Complete**. Non-modal: the list
    /// stays usable, and the bar goes away by itself when the parent is completed elsewhere
    /// or a subtask is reopened (``ParentCompletionOffer``). Only on list screens, never on a
    /// task detail.
    func parentCompletionOffer(_ offer: ParentCompletionOffer) -> some View {
        modifier(ParentCompletionOfferModifier(model: offer))
    }
}

/// Implements `View.parentCompletionOffer(_:)`. The bar sits in the system's bottom bar
/// slot (`safeAreaBar`), so content scrolls under it with the scroll edge effect, and its
/// two buttons are system glass buttons in one container (docs/design.md, "Visual
/// language": a small cluster of related floating actions).
private struct ParentCompletionOfferModifier: ViewModifier {
    let model: ParentCompletionOffer

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .safeAreaBar(edge: .bottom) {
                if let offer = model.offer {
                    ParentCompletionOfferBar(offer: offer, model: model)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .animation(reduceMotion ? nil : .snappy, value: model.offer?.id)
            .onChange(of: model.offer?.id) { _, id in
                guard id != nil, let offer = model.offer else { return }
                AccessibilityNotification.Announcement(
                    String(
                        localized: "Complete “\(TaskTitlePresentation.text(offer.parent.title))” too?",
                        table: "TaskTrees")
                ).post()
            }
    }
}

/// The question, with the parent's title in full, and the two buttons. At accessibility
/// text sizes the buttons go below the text.
private struct ParentCompletionOfferBar: View {
    let offer: ParentCompletionOffer.Offer
    let model: ParentCompletionOffer

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        let layout =
            dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
            : AnyLayout(HStackLayout(alignment: .center, spacing: 12))
        layout {
            VStack(alignment: .leading, spacing: 2) {
                Text("Complete “\(TaskTitlePresentation.text(offer.parent.title))” too?", tableName: "TaskTrees")
                    .font(.subheadline.weight(.semibold))
                    .fixedSize(horizontal: false, vertical: true)
                Text("All its subtasks are done.", tableName: "TaskTrees")
                    .font(.footnote)
                    .foregroundStyle(.secondaryText)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("parent-offer-text")

            GlassEffectContainer(spacing: 8) {
                HStack(spacing: 8) {
                    Button {
                        model.keepOpen()
                    } label: {
                        Text("Keep Open", tableName: "TaskTrees")
                    }
                    .buttonStyle(.glass)
                    .accessibilityIdentifier("parent-offer-keep-open")

                    Button {
                        Task { await model.complete() }
                    } label: {
                        // On the accent fill: black on the light dark-mode accents.
                        Text("Complete", tableName: "TaskTrees")
                            .onAccentLabel()
                    }
                    .buttonStyle(.glassProminent)
                    .accessibilityIdentifier("parent-offer-complete")
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("parent-offer")
    }
}
