import OpenTodoDesignSystem
import OpenTodoModel
import SwiftUI

enum TextSizePreference {
    static let key = "settings.taskTextSize"
    static let range = 80...150
    static let step = 10

    static func scale(_ value: Int?) -> CGFloat {
        guard let value, range.contains(value) else { return 1 }
        return CGFloat(value) / 100
    }
}

/// Only task rows opt in. Keep completion targets and surrounding controls at system size.
struct TaskRowSizing: ViewModifier {
    @AppStorage(TextSizePreference.key) private var value: Int?

    func body(content: Content) -> some View {
        let scale = TextSizePreference.scale(value)
        content
            .environment(\.taskRowScale, scale)
            #if os(macOS)
            .padding(.vertical, scale < 1 ? 1 : 4)
            #else
            .listRowInsets(.vertical, scale < 1 ? 3 : 8)
            #endif
    }
}

struct TextSizeSettings: View {
    @AppStorage(TextSizePreference.key) private var value: Int?
    @Environment(\.locale) private var locale

    private var scale: CGFloat { TextSizePreference.scale(value) }
    private var sizeLabel: Text { Text(scale, format: .percent) }

    var body: some View {
        Section {
            VStack(alignment: .leading, spacing: 8) {
                let title = String(localized: "Pick up groceries", table: "Settings", locale: locale)
                TaskRow(
                    task: TaskItem(
                        id: "text-size-preview", title: title,
                        due: .allDay(CalendarDay(Date(), in: .current)), createdAt: .distantPast),
                    isCompletionEnabled: false, onToggleCompletion: {}
                )
                .environment(\.taskRowScale, scale)
                .allowsHitTesting(false)
                .accessibilityIdentifier("settings-text-size-preview")
                Slider(
                    value: Binding(get: { Double((scale * 100).rounded()) }, set: { value = Int($0.rounded()) }),
                    in: Double(TextSizePreference.range.lowerBound)...Double(TextSizePreference.range.upperBound),
                    step: Double(TextSizePreference.step)
                ) {
                    Text("Task text size", tableName: "Settings")
                } minimumValueLabel: {
                    Image(systemName: "textformat.size.smaller")
                } maximumValueLabel: {
                    Image(systemName: "textformat.size.larger")
                }
                .labelsHidden()
                .accessibilityValue(sizeLabel)
                .accessibilityIdentifier("settings-text-size")
                sizeLabel.foregroundStyle(.secondaryText)
            }
            Button {
                value = nil
            } label: {
                Text("Restore Default", tableName: "Settings")
            }
            .disabled(scale == 1)
            .accessibilityIdentifier("settings-text-size-reset")
        } header: {
            Text("Task text size", tableName: "Settings")
        }
    }
}
