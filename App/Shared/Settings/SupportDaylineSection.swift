import OpenTodoDesignSystem
import StoreKit
import SwiftUI

struct SupportDaylineSection: View {
    @State private var isPresented = false

    var body: some View {
        Section {
            Button {
                DaylineTips.shared.resetFeedback()
                isPresented = true
            } label: {
                Label {
                    Text("Support Dayline", tableName: "Settings")
                } icon: {
                    Image(systemName: "heart")
                }
                .foregroundStyle(.accentText)
            }
            .accessibilityIdentifier("settings-support-dayline")
            .sheet(isPresented: $isPresented) {
                SupportDaylineView()
            }
        }
    }
}

private struct SupportDaylineView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.purchase) private var purchase
    @State private var products: [Product]?
    @State private var attempt = 0

    private let tips = DaylineTips.shared

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text(
                        "Dayline is free and open source. A one-time tip helps fund development. All features stay free.",
                        tableName: "Settings"
                    )
                    .fixedSize(horizontal: false, vertical: true)
                }
                Section {
                    switch tips.status {
                    case .completed(isTest: true):
                        Text("Test purchase complete. You haven’t been charged.", tableName: "Settings")
                    case .completed(isTest: false):
                        Label {
                            Text("Thank you for supporting Dayline!", tableName: "Settings")
                        } icon: {
                            Image(systemName: "heart.fill").foregroundStyle(.accentText)
                        }
                    case .pending:
                        Text("Your purchase is awaiting approval.", tableName: "Settings")
                    case .unverified:
                        Text(
                            "The purchase couldn’t be verified. Check your App Store purchase history.",
                            tableName: "Settings")
                    case .purchasing:
                        ProgressView { Text("Processing purchase…", tableName: "Settings") }
                    case .ready, .failed:
                        if tips.status == .failed {
                            Text("The purchase couldn’t be completed.", tableName: "Settings")
                        }
                        options
                    }
                }
            }
            .formStyle(.grouped)
            .navigationTitle(Text("Support Dayline", tableName: "Settings"))
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        dismiss()
                    } label: {
                        Text("Done", tableName: "Settings")
                    }
                    .accessibilityIdentifier("support-dayline-done")
                }
            }
        }
        #if os(macOS)
        .frame(width: 460, height: 360)
        #endif
        .task(id: attempt) {
            guard AppStore.canMakePayments else { return }
            let loaded = try? await DaylineTips.products()
            guard !Task.isCancelled else { return }
            products = loaded ?? []
        }
    }

    @ViewBuilder private var options: some View {
        if !AppStore.canMakePayments {
            Text("In-app purchases are disabled on this device.", tableName: "Settings")
        } else if let products {
            if products.isEmpty {
                Text("Tips are currently unavailable.", tableName: "Settings")
                Button {
                    self.products = nil
                    attempt += 1
                } label: {
                    Text("Try Again", tableName: "Settings")
                }
            } else {
                ForEach(products) { product in
                    Button {
                        Task { await tips.purchase { try await purchase(product) } }
                    } label: {
                        LabeledContent {
                            Text(verbatim: product.displayPrice).foregroundStyle(.accentText)
                        } label: {
                            Text(verbatim: product.displayName)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier(product.id)
                }
            }
        } else {
            ProgressView { Text("Loading…", tableName: "Settings") }
        }
    }
}
