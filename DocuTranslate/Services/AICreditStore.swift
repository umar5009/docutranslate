import Foundation
import StoreKit
import SwiftUI

@MainActor
final class AICreditStore: ObservableObject {
    static let shared = AICreditStore()
    static let productID = "com.docutranslate.ios.ai_credits"
    static let creditsPerPurchase = 20
    static let starterCredits = 5

    @Published private(set) var balance: Int
    @Published private(set) var priceText = "$0.99"
    @Published private(set) var isLoading = false
    @Published private(set) var purchaseRequest = 0

    private let balanceKey = "aiCreditBalance"
    private let starterKey = "aiStarterCreditsGranted"
    private let finishedKey = "aiCreditFinishedTransactionIDs"
    private var product: Product?
    private var updatesTask: Task<Void, Never>?

    private init() {
        let defaults = UserDefaults.standard
        if defaults.bool(forKey: starterKey) {
            balance = defaults.integer(forKey: balanceKey)
        } else {
            balance = Self.starterCredits
            defaults.set(true, forKey: starterKey)
            defaults.set(balance, forKey: balanceKey)
        }
        updatesTask = Task { await listenForTransactions() }
        Task { await loadProduct() }
        Task { await finishUnfinishedPurchases() }
    }

    var balanceLabel: String {
        balance == 1 ? "1 AI answer left" : "\(balance) AI answers left"
    }

    var hasCredit: Bool { balance > 0 }

    /// Uses one credit. Returns false when the balance is empty and asks the screen to offer a purchase.
    func spend() -> Bool {
        guard balance > 0 else {
            purchaseRequest += 1
            AppAnalytics.log("ai_credit_blocked", ["balance": 0])
            return false
        }
        balance -= 1
        UserDefaults.standard.set(balance, forKey: balanceKey)
        AppAnalytics.log("ai_credit_spent", ["balance": balance])
        return true
    }

    func refundOne() {
        balance += 1
        UserDefaults.standard.set(balance, forKey: balanceKey)
    }

    func loadProduct() async {
        if let match = await StorePurchase.loadProduct(id: Self.productID) {
            product = match
            priceText = match.displayPrice
        }
    }

    func purchase(source: String) async throws {
        isLoading = true
        defer { isLoading = false }
        if product == nil { await loadProduct() }
        guard let product else {
            AppAnalytics.log("ai_credit_unavailable", ["source": source])
            AppAnalytics.paywall("unavailable", product: Self.productID, source: source, price: priceText, reason: "product_unavailable")
            throw AICreditPurchaseError.productUnavailable
        }
        AppAnalytics.log("ai_credit_purchase_started", ["source": source, "price": priceText])
        AppAnalytics.paywall("started", product: Self.productID, source: source, price: priceText)
        let result: Product.PurchaseResult
        do {
            result = try await StorePurchase.buy(product)
        } catch {
            if StorePurchase.isCancellation(error) {
                AppAnalytics.log("ai_credit_cancelled", ["source": source, "reason": "user_cancelled"])
                AppAnalytics.paywall("cancelled", product: Self.productID, source: source, price: priceText, reason: "user_cancelled")
                throw AICreditPurchaseError.cancelled
            }
            AppAnalytics.log("ai_credit_purchase_failed", ["source": source, "reason": "storekit"])
            AppAnalytics.paywall("failed", product: Self.productID, source: source, price: priceText, reason: "storekit")
            throw error
        }
        switch result {
        case .success(let verification):
            let transaction = try verified(verification, source: source)
            grant(transaction)
            await transaction.finish()
            AppAnalytics.log("ai_credit_purchase_success", ["source": source, "balance": balance, "price": priceText])
            AppAnalytics.paywall("success", product: Self.productID, source: source, price: priceText)
        case .userCancelled:
            AppAnalytics.log("ai_credit_cancelled", ["source": source, "reason": "user_cancelled"])
            AppAnalytics.paywall("cancelled", product: Self.productID, source: source, price: priceText, reason: "user_cancelled")
            throw AICreditPurchaseError.cancelled
        case .pending:
            AppAnalytics.log("ai_credit_pending", ["source": source, "reason": "pending"])
            AppAnalytics.paywall("pending", product: Self.productID, source: source, price: priceText, reason: "pending")
            throw AICreditPurchaseError.pending
        @unknown default:
            AppAnalytics.log("ai_credit_purchase_failed", ["source": source, "reason": "unknown"])
            AppAnalytics.paywall("failed", product: Self.productID, source: source, price: priceText, reason: "unknown")
            throw AICreditPurchaseError.failed
        }
    }

    private func grant(_ transaction: StoreKit.Transaction) {
        guard transaction.productID == Self.productID else { return }
        let key = String(transaction.id)
        var finished = UserDefaults.standard.stringArray(forKey: finishedKey) ?? []
        guard !finished.contains(key) else { return }
        balance += Self.creditsPerPurchase
        UserDefaults.standard.set(balance, forKey: balanceKey)
        finished.append(key)
        if finished.count > 200 { finished.removeFirst(finished.count - 200) }
        UserDefaults.standard.set(finished, forKey: finishedKey)
    }

    private func verified<T>(_ result: VerificationResult<T>, source: String) throws -> T {
        switch result {
        case .unverified:
            AppAnalytics.log("ai_credit_purchase_failed", ["source": source, "reason": "unverified"])
            AppAnalytics.paywall("failed", product: Self.productID, source: source, price: priceText, reason: "unverified")
            throw AICreditPurchaseError.failed
        case .verified(let value):
            return value
        }
    }

    private func listenForTransactions() async {
        for await result in Transaction.updates {
            guard case .verified(let transaction) = result else { continue }
            guard transaction.productID == Self.productID else { continue }
            grant(transaction)
            await transaction.finish()
        }
    }

    private func finishUnfinishedPurchases() async {
        for await result in Transaction.unfinished {
            guard case .verified(let transaction) = result else { continue }
            guard transaction.productID == Self.productID else { continue }
            grant(transaction)
            await transaction.finish()
        }
    }
}

enum AICreditPurchaseError: LocalizedError {
    case productUnavailable, cancelled, pending, failed

    var errorDescription: String? {
        switch self {
        case .productUnavailable:
            return "AI answers are not available for purchase yet. Add com.docutranslate.ios.ai_credits as a consumable In-App Purchase in App Store Connect."
        case .cancelled:
            return nil
        case .pending:
            return "The purchase is pending approval."
        case .failed:
            return "The purchase could not be completed. Try again."
        }
    }
}

struct AICreditPaymentSheet: View {
    var source: String = "assistant"
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var store = AICreditStore.shared
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            VStack(spacing: 20) {
                Image(systemName: "sparkles")
                    .font(.system(size: 40))
                    .foregroundColor(.purple)

                Text("AI answers")
                    .font(.title3.weight(.semibold))

                Text(store.balanceLabel)
                    .font(.subheadline.weight(.semibold))
                    .foregroundColor(.secondary)

                Text("The first \(AICreditStore.starterCredits) answers are included. After that, \(AICreditStore.creditsPerPurchase) more answers are \(store.priceText). Sign, stamp, convert, and reminders stay available without a credit.")
                    .font(.subheadline)
                    .foregroundColor(.secondary)
                    .multilineTextAlignment(.center)

                Button {
                    Task { await buy() }
                } label: {
                    HStack {
                        if store.isLoading { ProgressView().tint(.white) }
                        Text("Buy \(AICreditStore.creditsPerPurchase) AI answers — \(store.priceText)")
                            .font(.headline)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 14)
                    .background(Color.blue)
                    .foregroundColor(.white)
                    .cornerRadius(12)
                }
                .disabled(store.isLoading)

                PurchaseLegalLinks()
                Spacer()
            }
            .padding(24)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                }
            }
            .alert("Purchase", isPresented: .init(
                get: { errorMessage != nil },
                set: { if !$0 { errorMessage = nil } }
            )) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(errorMessage ?? "")
            }
        }
        .presentationDetents([.medium])
        .onAppear {
            AppAnalytics.log("ai_credit_sheet_shown", ["source": source, "balance": store.balance, "price": store.priceText])
            AppAnalytics.paywall("shown", product: AICreditStore.productID, source: source, price: store.priceText)
        }
    }

    private func buy() async {
        do {
            try await store.purchase(source: source)
            dismiss()
        } catch AICreditPurchaseError.cancelled {
            return
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
