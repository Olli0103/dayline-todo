import OpenTodoDesignSystem
import OpenTodoFeatures
import OpenTodoModel
import SwiftUI

/// "Keep Server's Version" (issue #299; docs/design.md, "States every screen must handle"
/// › Conflict): what the server refused of a task, field by field with the value the user
/// wanted (reminders included), why, and the action that keeps the server's version.
/// Opened from the "Change refused" notice in the iPhone task detail and the Mac
/// inspector. Cancel keeps the user's values on the device and the notice stays.
///
/// The words come from ``RefusedChangePresentation`` (tested on Linux in English and
/// German); the user's values are shown verbatim, so their words are kept whole.
struct RefusedChangeSheet: View {
    let presentation: RefusedChangePresentation
    /// The last attempt to keep the server's version did not work.
    var isFailed = false
    let onKeep: @MainActor () async -> Void
    let onCancel: () -> Void

    @Environment(\.locale) private var locale
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var isKeeping = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    header
                        .accessibilityElement(children: .combine)
                }

                Section {
                    if let noRowsText = presentation.noRowsText {
                        Text(verbatim: noRowsText)
                            .foregroundStyle(.secondaryText)
                    }
                    ForEach(presentation.rows) { row in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(verbatim: row.title)
                                .font(.subheadline)
                                .foregroundStyle(.secondaryText)
                            Text(verbatim: row.value)
                                .keepsWordsWhole(row.value)
                        }
                        .accessibilityElement(children: .combine)
                        .accessibilityIdentifier("refused-change-row-\(row.id)")
                    }
                } header: {
                    Text(verbatim: presentation.rowsTitle)
                } footer: {
                    Text(verbatim: presentation.keepFooter)
                }

                Section {
                    if isFailed {
                        Label {
                            Text(verbatim: presentation.keepFailedText)
                        } icon: {
                            Image(systemName: "exclamationmark.triangle")
                                .foregroundStyle(StatusTint(.attention))
                        }
                        .accessibilityIdentifier("refused-change-keep-failed")
                    }
                    Button(role: .destructive) {
                        isKeeping = true
                        Task {
                            await onKeep()
                            isKeeping = false
                        }
                    } label: {
                        Text(verbatim: presentation.keepTitle)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .disabled(isKeeping)
                    .accessibilityIdentifier("refused-change-keep")
                }
            }
            .formStyle(.grouped)
            .navigationTitle(Text(verbatim: presentation.title))
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(action: onCancel) {
                        Text(verbatim: presentation.cancelTitle)
                    }
                    .accessibilityIdentifier("refused-change-cancel")
                }
            }
        }
        .typesettingLanguage(locale.language)
        #if os(iOS)
        // Full height: the values and the action are what the sheet is for.
        .presentationDetents([.large])
        #else
        .frame(minWidth: 420, minHeight: 420)
        #endif
    }

    /// Why, and what happens to the user's values. At accessibility text sizes the symbol
    /// sits above the words, so they keep the full width (issue #268).
    @ViewBuilder
    private var header: some View {
        let symbol = Image(systemName: SyncStatusPresentation(.rejected(reason: ""), locale: locale).symbolName)
            .foregroundStyle(StatusTint(.attention))
        let words = VStack(alignment: .leading, spacing: 4) {
            Text(verbatim: presentation.reason)
                .font(.headline)
            Text(verbatim: presentation.explanation)
                .foregroundStyle(.secondaryText)
        }
        .fixedSize(horizontal: false, vertical: true)
        if dynamicTypeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 8) {
                symbol
                words
            }
        } else {
            Label {
                words
            } icon: {
                symbol
            }
        }
    }
}


extension View {
    /// Presents ``RefusedChangeSheet`` for `model`'s ``TaskDetailModel/refusedChange``:
    /// the Mac inspector, opened by "Keep Server's Version…". On iPhone and iPad the window
    /// presents it with the detail's other sheets, so it outlasts a change of layout.
    func refusedChangeSheet(_ model: TaskDetailModel) -> some View {
        modifier(RefusedChangeSheetModifier(model: model))
    }
}

private struct RefusedChangeSheetModifier: ViewModifier {
    let model: TaskDetailModel

    @Environment(\.calendar) private var calendar
    @Environment(\.locale) private var locale

    func body(content: Content) -> some View {
        content.sheet(
            isPresented: Binding(
                get: { model.refusedChange != nil },
                set: { isPresented in if !isPresented { model.hideRefusedChange() } })
        ) {
            if let change = model.refusedChange {
                RefusedChangeSheet(
                    presentation: RefusedChangePresentation(
                        items: change.items, reason: change.reason, now: .now, calendar: calendar, locale: locale),
                    isFailed: model.keepServerVersionFailed,
                    onKeep: { _ = await model.keepServerVersion() },
                    onCancel: { model.hideRefusedChange() })
            }
        }
    }
}
