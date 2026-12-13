import SwiftUI

#if os(iOS)
import UIKit

struct TaskDetailTitleField: View {
    @Binding var text: String
    var isFocused: Bool
    var onFocusChange: (Bool) -> Void

    var body: some View {
        TitleTextView(text: $text, isFocused: isFocused, onFocusChange: onFocusChange)
            .overlay(alignment: .topLeading) {
                if text.isEmpty {
                    Text("Title")
                        .foregroundStyle(.placeholder)
                        .accessibilityHidden(true)
                        .allowsHitTesting(false)
                }
            }
            .keepsWordsWhole(text)
            .font(.title3.weight(.semibold))
    }
}

/// Use the same paragraph for sizing, drawing and typing. A standard label can
/// push a word onto the last line even when it fits on the preceding line.
private struct TitleTextView: UIViewRepresentable {
    @Binding var text: String
    var isFocused: Bool
    var onFocusChange: (Bool) -> Void

    private static let paragraph: NSParagraphStyle = {
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byWordWrapping
        style.lineBreakStrategy = []
        return style
    }()

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> UITextView {
        let view = UITextView(usingTextLayoutManager: true)
        view.backgroundColor = .clear
        view.isScrollEnabled = false
        view.textContainerInset = .zero
        view.textContainer.lineFragmentPadding = 0
        view.returnKeyType = .done
        view.delegate = context.coordinator
        view.accessibilityLabel = String(localized: "Title")
        return view
    }

    func updateUIView(_ view: UITextView, context: Context) {
        context.coordinator.field = self
        let environment = context.environment
        let font = (environment.font ?? .body).resolve(in: environment.fontResolutionContext).ctFont as UIFont
        let color: UIColor = environment.isEnabled ? .label : .secondaryLabel
        view.isEditable = environment.isEnabled
        view.isSelectable = environment.isEnabled
        if view.font != font { view.font = font }
        if view.textColor != color { view.textColor = color }
        if view.text != text {
            view.attributedText = NSAttributedString(string: text, attributes: [
                .font: font, .foregroundColor: color, .paragraphStyle: Self.paragraph,
            ])
        }
        if view.typingAttributes[.paragraphStyle] as? NSParagraphStyle != Self.paragraph {
            view.typingAttributes[.paragraphStyle] = Self.paragraph
        }
        if view.isFirstResponder && !isFocused { view.resignFirstResponder() }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UITextView, context: Context) -> CGSize? {
        guard let width = proposal.width, width.isFinite else { return nil }
        let size = uiView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
        return CGSize(width: width, height: size.height)
    }

    final class Coordinator: NSObject, UITextViewDelegate {
        var field: TitleTextView

        init(_ field: TitleTextView) { self.field = field }

        func textView(
            _ textView: UITextView, shouldChangeTextInRanges ranges: [NSValue], replacementText: String
        ) -> Bool {
            guard replacementText == "\n", textView.markedTextRange == nil else { return true }
            textView.resignFirstResponder()
            return false
        }

        func textViewDidChange(_ textView: UITextView) { field.text = textView.text }

        func textViewDidBeginEditing(_ textView: UITextView) { field.onFocusChange(true) }

        func textViewDidEndEditing(_ textView: UITextView) { field.onFocusChange(false) }
    }
}
#elseif os(macOS)
/// The native editable AppKit field uses late word wrapping in the inspector.
struct TaskDetailTitleField: View {
    @Binding var text: String

    var body: some View {
        TextField(text: $text, prompt: Text("Title", tableName: "Mac"), axis: .vertical) {
            Text("Title", tableName: "Mac")
        }
        .labelsHidden()
        .font(.title3.weight(.semibold))
    }
}
#endif
