import OpenTodoDesignSystem
import OpenTodoModel
import SwiftUI
import Testing
@testable import OpenTodo

@MainActor
@Suite("Appearance text size")
struct TextSizeTests {
    @Test func launchResetClearsOnlyWhenRequested() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(TextSizePreference.range.upperBound, forKey: TextSizePreference.key)
        defaults.set(false, forKey: "OpenTodoResetSettings")
        SettingsLaunchOptions.resetIfRequested(defaults)
        #expect(defaults.integer(forKey: TextSizePreference.key) == TextSizePreference.range.upperBound)
        defaults.set(true, forKey: "OpenTodoResetSettings")
        SettingsLaunchOptions.resetIfRequested(defaults)
        #expect(defaults.object(forKey: TextSizePreference.key) == nil)
    }

    @Test func scalePreservesSystemDefault() {
        #expect(TextSizePreference.scale(nil) == 1)
        #expect(TextSizePreference.scale(-1) == 1)
        #expect(TextSizePreference.scale(100) == 1)
        #expect(TextSizePreference.scale(80) == 0.8)
        #expect(TextSizePreference.scale(150) == 1.5)
    }

    #if os(macOS)
    @Test func taskRowsGetMoreCompact() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        func height(_ percent: Int?) -> CGFloat {
            defaults.set(percent, forKey: TextSizePreference.key)
            let sample = TaskRow(
                task: TaskItem(id: "sample", title: "Sample task title", notes: "Some notes", createdAt: .distantPast),
                onToggleCompletion: {}
            )
            .frame(width: 300)
            .modifier(TaskRowSizing())
            .defaultAppStorage(defaults)
            return NSHostingView(rootView: sample).fittingSize.height
        }

        let normal = height(nil)
        #expect(height(80) < normal)
        #expect(height(100) == normal)
        #expect(height(150) > normal)
    }
    #endif
}
