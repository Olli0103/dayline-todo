import Observation
import StoreKit

/// Tips belong to the App Store account. They never change the OpenTodo account or grant access.
@MainActor @Observable
final class DaylineTips {
    static let shared = DaylineTips()
    static let productIDs = ["dayline.tip.coffee", "dayline.tip.cake", "dayline.tip.generous"]

    enum Status: Equatable {
        case ready, purchasing, pending
        case completed(isTest: Bool)
        case failed, unverified
    }

    private(set) var status = Status.ready

    /// One listener for the life of the app, including approvals after the sheet closes
    /// and unfinished transactions delivered at the next launch.
    @discardableResult
    func observeTransactions() -> Task<Void, Never> {
        Task(priority: .background) {
            for await result in Transaction.updates {
                await complete(result, fromPurchase: false)
            }
        }
    }

    static func products() async throws -> [Product] {
        let products = try await Product.products(for: productIDs)
        return productIDs.compactMap { id in
            products.first { $0.id == id && $0.type == .consumable }
        }
    }

    func purchase(_ request: () async throws -> Product.PurchaseResult) async {
        guard status == .ready || status == .failed else { return }
        status = .purchasing
        do {
            switch try await request() {
            case .success(let result):
                await complete(result, fromPurchase: true)
            case .userCancelled:
                status = .ready
            case .pending:
                status = .pending
            @unknown default:
                status = .failed
            }
        } catch StoreKitError.userCancelled {
            status = .ready
        } catch {
            status = .failed
        }
    }

    func resetFeedback() {
        guard status != .purchasing else { return }
        status = .ready
    }

    private func complete(_ result: VerificationResult<Transaction>, fromPurchase: Bool) async {
        guard case .verified(let transaction) = result,
            Self.productIDs.contains(transaction.productID), transaction.productType == .consumable
        else {
            if fromPurchase { status = .unverified }
            return
        }
        if fromPurchase || status == .pending {
            status =
                transaction.revocationDate == nil
                ? .completed(isTest: transaction.environment != .production) : .ready
        }
        await transaction.finish()
    }
}
