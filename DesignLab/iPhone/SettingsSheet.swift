#if os(iOS)
import SwiftUI

/// Settings on iPhone: a sheet from the account button, in the shape of the system
/// Settings app (symbol tiles, pushed pages, Done to close).
struct SettingsSheet: View {
    let store: LabStore

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    NavigationLink(value: SettingsPage.account) {
                        HStack(spacing: Spacing.medium) {
                            AccountAvatar(diameter: 52)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(verbatim: "Sam Example")
                                    .font(.title3.weight(.semibold))
                                Text(verbatim: "todo.example.com")
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                                Label {
                                    Text(lab: "Synced 10:58")
                                } icon: {
                                    Image(systemName: "checkmark.icloud")
                                }
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                            }
                        }
                        .padding(.vertical, Spacing.tight)
                    }
                }

                group([.sync])
                group([.today, .quickAdd, .shortcuts, .notifications, .watch])
                group([.appearance, .privacy])
                group([.help, .about])
            }
            .listStyle(.insetGrouped)
            .navigationTitle(Text(lab: "Settings"))
            .navigationBarTitleDisplayMode(.inline)
            .navigationDestination(for: SettingsPage.self) { page in
                List {
                    SettingsPageContent(page: page)
                }
                .listStyle(.insetGrouped)
                .navigationTitle(page.title)
                .navigationBarTitleDisplayMode(.inline)
            }
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(role: .close) { dismiss() }
                }
            }
        }
    }

    private func group(_ pages: [SettingsPage]) -> some View {
        Section {
            ForEach(pages) { page in
                NavigationLink(value: page) {
                    LabeledContent {
                        page.summary
                    } label: {
                        Label {
                            page.title
                        } icon: {
                            SettingsIcon(systemName: page.symbol, color: page.color)
                        }
                    }
                }
            }
        }
    }
}
#endif
