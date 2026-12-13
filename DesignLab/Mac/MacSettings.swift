#if os(macOS)
import SwiftUI

/// The Mac Settings window (⌘,): the pages of ``SettingsPage`` as toolbar tabs, each a
/// grouped form. Help and About are not tabs on the Mac: they live in the Help and
/// app menus.
struct MacSettingsView: View {
    let store: LabStore

    @State private var selection: SettingsPage = .account

    private let tabs: [SettingsPage] = [.account, .sync, .today, .quickAdd, .shortcuts, .notifications, .privacy]

    var body: some View {
        TabView(selection: $selection) {
            ForEach(tabs) { page in
                Tab(value: page) {
                    Form {
                        SettingsPageContent(page: page)
                    }
                    .formStyle(.grouped)
                    .scrollDisabled(false)
                } label: {
                    Label { page.title } icon: { Image(systemName: macSymbol(page)) }
                }
            }
        }
        .frame(width: 620, height: 460)
    }

    private func macSymbol(_ page: SettingsPage) -> String {
        switch page {
        case .account: "person.crop.circle"
        case .sync: "arrow.triangle.2.circlepath"
        case .today: "sun.max"
        case .quickAdd: "plus.square"
        case .shortcuts: "command"
        case .notifications: "bell"
        case .privacy: "hand.raised"
        default: page.symbol
        }
    }
}
#endif
