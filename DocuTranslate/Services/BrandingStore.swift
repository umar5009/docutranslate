import Foundation
import StoreKit
import SwiftUI
import UIKit

@MainActor
final class BrandingStore: ObservableObject {
    static let shared = BrandingStore()
    static let productID = "com.docutranslate.ios.remove_branding"

    nonisolated static let freeDocumentLimit = 1

    @Published private(set) var priceText = "$0.99"
    @Published private(set) var isLoading = false
    @Published private(set) var watermarkRevision = 0

    private let removedKey = "brandingRemovedDocumentIDs"
    private let pendingRemovalKey = "brandingPendingRemovalDocumentID"
    nonisolated private static let completedKey = "editedSignedStampedDocumentIDs"
    private var product: Product?
    private var updatesTask: Task<Void, Never>?

    private init() {
        updatesTask = Task { await listenForTransactions() }
        Task { await loadProduct() }
        Task { await finishUnfinishedPurchases() }
    }

    nonisolated static func hasRemovedTag(for id: UUID) -> Bool {
        removedIDs().contains(id.uuidString)
    }

    /// Records a processed document. The first one stays free of the watermark.
    nonisolated static func recordCompletedDocument(_ id: UUID) {
        var ids = completedIDs()
        let key = id.uuidString
        guard !ids.contains(key) else { return }
        ids.append(key)
        UserDefaults.standard.set(ids, forKey: completedKey)
        Task { @MainActor in
            shared.watermarkRevision += 1
        }
    }

    /// Adds saved documents that were never counted, oldest first, so only the first stays free.
    nonisolated static func seedCompletedDocumentsIfNeeded(_ documents: [TranslatedDocument]) {
        var ids = completedIDs()
        let known = Set(ids)
        let missing = documents
            .sorted { $0.createdAt < $1.createdAt }
            .map(\.id.uuidString)
            .filter { !known.contains($0) }
        guard !missing.isEmpty else { return }
        ids.append(contentsOf: missing)
        UserDefaults.standard.set(ids, forKey: completedKey)
        Task { @MainActor in
            shared.watermarkRevision += 1
        }
    }

    nonisolated static func showsWatermarkWhileEditing(_ id: UUID) -> Bool {
        if hasRemovedTag(for: id) { return false }
        let ids = completedIDs()
        if let index = ids.firstIndex(of: id.uuidString) {
            return index >= freeDocumentLimit
        }
        return ids.count >= freeDocumentLimit
    }

    nonisolated static func documentForShare(id: UUID, fileName: String, text: String, marked: Bool) -> TranslatedDocument {
        let english = Language.english
        return TranslatedDocument(
            id: id,
            fileName: fileName,
            originalLanguage: english,
            targetLanguage: english,
            documentType: .pdf,
            translatedText: text,
            originalText: text,
            wasSigned: marked ? true : nil,
            brandingRemoved: hasRemovedTag(for: id)
        )
    }

    nonisolated static func showsPaywallWatermark(for document: TranslatedDocument) -> Bool {
        if document.brandingRemoved == true || hasRemovedTag(for: document.id) { return false }
        return showsWatermarkWhileEditing(document.id)
    }

    func showsWatermarkWhileEditing(_ id: UUID) -> Bool {
        _ = watermarkRevision
        return Self.showsWatermarkWhileEditing(id)
    }

    nonisolated private static func completedIDs() -> [String] {
        UserDefaults.standard.stringArray(forKey: completedKey) ?? []
    }

    nonisolated private static func removedIDs() -> Set<String> {
        Set(UserDefaults.standard.stringArray(forKey: "brandingRemovedDocumentIDs") ?? [])
    }

    func loadProduct() async {
        if let match = await StorePurchase.loadProduct(id: Self.productID) {
            product = match
            priceText = match.displayPrice
        }
    }

    func logPurchaseButtonClick(source: String) {
        logPay("branding_buy", source: source)
    }

    func purchaseRemoval(for documentID: UUID, source: String = "unknown") async throws {
        isLoading = true
        defer { isLoading = false }

        if product == nil {
            await loadProduct()
        }
        guard let product else {
            logPay("pay_product_unavailable", source: source)
            AppAnalytics.paywall("unavailable", product: Self.productID, source: source, price: priceText, reason: "product_unavailable")
            throw BrandingPurchaseError.productUnavailable
        }

        UserDefaults.standard.set(documentID.uuidString, forKey: pendingRemovalKey)
        logPay("pay_purchase_started", source: source)
        AppAnalytics.paywall("started", product: Self.productID, source: source, price: priceText)
        let result: Product.PurchaseResult
        do {
            result = try await StorePurchase.buy(product)
        } catch {
            if StorePurchase.isCancellation(error) {
                UserDefaults.standard.removeObject(forKey: pendingRemovalKey)
                logPay("pay_purchase_discarded", source: source)
                AppAnalytics.paywall("cancelled", product: Self.productID, source: source, price: priceText, reason: "user_cancelled")
                throw BrandingPurchaseError.cancelled
            }
            logPay("pay_purchase_failed", source: source, extra: ["reason": "storekit"])
            AppAnalytics.paywall("failed", product: Self.productID, source: source, price: priceText, reason: "storekit")
            throw error
        }
        switch result {
        case .success(let verification):
            let transaction = try checkVerified(verification, source: source)
            markRemoved(documentID)
            UserDefaults.standard.removeObject(forKey: pendingRemovalKey)
            await transaction.finish()
            logPay("branding_removed", source: source)
            logPay("pay_purchase_success", source: source)
            AppAnalytics.paywall("success", product: Self.productID, source: source, price: priceText)
        case .userCancelled:
            UserDefaults.standard.removeObject(forKey: pendingRemovalKey)
            logPay("pay_purchase_discarded", source: source)
            AppAnalytics.paywall("cancelled", product: Self.productID, source: source, price: priceText, reason: "user_cancelled")
            throw BrandingPurchaseError.cancelled
        case .pending:
            logPay("pay_purchase_pending", source: source)
            AppAnalytics.paywall("pending", product: Self.productID, source: source, price: priceText, reason: "pending")
            throw BrandingPurchaseError.pending
        @unknown default:
            logPay("pay_purchase_failed", source: source, extra: ["reason": "unknown"])
            AppAnalytics.paywall("failed", product: Self.productID, source: source, price: priceText, reason: "unknown")
            throw BrandingPurchaseError.failed
        }
    }

    private func logPay(_ name: String, source: String, extra: [String: Any] = [:]) {
        var params: [String: Any] = [
            "product": Self.productID,
            "price": priceText,
            "source": source
        ]
        extra.forEach { params[$0.key] = $0.value }
        if name == "branding_buy" {
            AppAnalytics.tap(name, params)
        } else {
            AppAnalytics.log(name, params)
        }
    }

    private func markRemoved(_ id: UUID) {
        var ids = Self.removedIDs()
        ids.insert(id.uuidString)
        UserDefaults.standard.set(Array(ids), forKey: removedKey)
        watermarkRevision += 1
    }

    private func checkVerified<T>(_ result: VerificationResult<T>, source: String = "unknown") throws -> T {
        switch result {
        case .unverified:
            logPay("pay_purchase_failed", source: source, extra: ["reason": "unverified"])
            AppAnalytics.paywall("failed", product: Self.productID, source: source, price: priceText, reason: "unverified")
            throw BrandingPurchaseError.failed
        case .verified(let value):
            return value
        }
    }

    private func listenForTransactions() async {
        for await result in Transaction.updates {
            await deliver(result)
        }
    }

    private func finishUnfinishedPurchases() async {
        for await result in Transaction.unfinished {
            await deliver(result)
        }
    }

    private func deliver(_ result: VerificationResult<StoreKit.Transaction>) async {
        guard case .verified(let transaction) = result else { return }
        guard transaction.productID == Self.productID else { return }
        if let raw = UserDefaults.standard.string(forKey: pendingRemovalKey),
           let id = UUID(uuidString: raw) {
            markRemoved(id)
            UserDefaults.standard.removeObject(forKey: pendingRemovalKey)
        }
        await transaction.finish()
    }
}

enum StorePurchase {
    @MainActor
    static func loadProduct(id: String) async -> Product? {
        for attempt in 0..<3 {
            if let product = try? await Product.products(for: [id]).first {
                return product
            }
            if attempt < 2 {
                try? await Task.sleep(nanoseconds: UInt64(400_000_000 * (attempt + 1)))
            }
        }
        return nil
    }

    @MainActor
    static func buy(_ product: Product) async throws -> Product.PurchaseResult {
        let scene = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive }
            ?? UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        if let scene {
            return try await product.purchase(confirmIn: scene)
        }
        return try await product.purchase()
    }

    static func isCancellation(_ error: Error) -> Bool {
        if error is CancellationError { return true }
        if let storeError = error as? StoreKitError, case .userCancelled = storeError { return true }
        let nsError = error as NSError
        return nsError.domain == "SKErrorDomain" && nsError.code == 2
    }
}

enum BrandingPurchaseError: LocalizedError {
    case productUnavailable, cancelled, pending, failed

    var errorDescription: String? {
        switch self {
        case .productUnavailable:
            return "The $0.99 tag removal product is not available yet. Add com.docutranslate.ios.remove_branding as a consumable In-App Purchase in App Store Connect."
        case .cancelled:
            return nil
        case .pending:
            return "The purchase is pending approval."
        case .failed:
            return "The purchase could not be completed. Try again."
        }
    }
}

enum LegalURLs {
    static let privacy = URL(string: "https://github.com/umar5009/docutranslate-privacy-support-page/blob/main/PRIVACY.md")!
    static let termsOfUse = URL(string: "https://www.apple.com/legal/internet-services/itunes/dev/stdeula/")!
}

struct PurchaseLegalLinks: View {
    var body: some View {
        VStack(spacing: 8) {
            Text("By purchasing, you agree to the Terms of Use (EULA) and Privacy Policy.")
                .font(.caption2)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)

            HStack(spacing: 6) {
                Link("Privacy Policy", destination: LegalURLs.privacy)
                    .simultaneousGesture(TapGesture().onEnded {
                        AppAnalytics.tap("purchase_privacy")
                    })
                Text("·")
                    .foregroundColor(.secondary)
                Link("Terms of Use (EULA)", destination: LegalURLs.termsOfUse)
                    .simultaneousGesture(TapGesture().onEnded {
                        AppAnalytics.tap("purchase_eula")
                    })
            }
            .font(.caption.weight(.semibold))
        }
        .frame(maxWidth: .infinity)
    }
}

struct RemoveTagPaymentSheet: View {
    let documentID: UUID
    var onPurchased: () -> Void

    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var store = BrandingStore.shared
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            VStack(spacing: 20) {
                Image(systemName: "tag.slash.fill")
                    .font(.system(size: 40))
                    .foregroundColor(.orange)

                Text("Remove the watermark")
                    .font(.title3.weight(.semibold))
                    .multilineTextAlignment(.center)

                Text("Pay \(store.priceText) for this document only. The watermark comes off this file. Signatures, stamps, and your edits stay.")
                    .font(.subheadline)
                    .foregroundColor(.secondary)
                    .multilineTextAlignment(.center)

                Button {
                    store.logPurchaseButtonClick(source: "sheet")
                    Task { await buy() }
                } label: {
                    HStack {
                        if store.isLoading {
                            ProgressView().tint(.white)
                        }
                        Text("Remove watermark — \(store.priceText)")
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
                    Button("Cancel", action: AppAnalytics.action("branding_cancel") { dismiss() })
                }
            }
            .alert("Purchase", isPresented: .init(
                get: { errorMessage != nil },
                set: { if !$0 { errorMessage = nil } }
            )) {
                Button("OK", role: .cancel, action: AppAnalytics.action("branding_error_ok") {})
            } message: {
                Text(errorMessage ?? "")
            }
        }
        .presentationDetents([.medium])
        .onAppear {
            AppAnalytics.log("pay_sheet_shown", [
                "product": BrandingStore.productID,
                "price": store.priceText,
                "source": "sheet"
            ])
            AppAnalytics.paywall("shown", product: BrandingStore.productID, source: "sheet", price: store.priceText)
        }
    }

    private func buy() async {
        do {
            try await store.purchaseRemoval(for: documentID, source: "sheet")
            onPurchased()
            dismiss()
        } catch BrandingPurchaseError.cancelled {
            return
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

struct RemoveBrandingBanner: View {
    @Binding var document: TranslatedDocument
    var compact: Bool = false
    var onRemoved: ((TranslatedDocument) -> Void)? = nil

    @ObservedObject private var store = BrandingStore.shared
    @State private var errorMessage: String?
    @State private var expanded = false

    var body: some View {
        if document.showsBrandingTag {
            if compact && !expanded {
                compactBanner
            } else {
                fullBanner
            }
        }
    }

    private var compactBanner: some View {
        HStack(spacing: 8) {
            Image(systemName: "tag.fill")
                .font(.caption)
            Text("Watermark")
                .font(.caption.weight(.semibold))
            Spacer()
            Button("Remove \(store.priceText)") {
                store.logPurchaseButtonClick(source: "banner")
                Task { await buy() }
            }
            .font(.caption.weight(.semibold))
            Button {
                AppAnalytics.tap("branding_info_expand")
                withAnimation { expanded = true }
            } label: {
                Image(systemName: "info.circle")
            }
            .font(.caption)
        }
        .foregroundColor(.orange)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Color.orange.opacity(0.12))
        .cornerRadius(10)
        .alert("Purchase", isPresented: .init(
            get: { errorMessage != nil },
            set: { if !$0 { errorMessage = nil } }
        )) {
            Button("OK", role: .cancel, action: AppAnalytics.action("branding_error_ok") {})
        } message: {
            Text(errorMessage ?? "")
        }
    }

    private var fullBanner: some View {
        VStack(alignment: .leading, spacing: 10) {
            if compact {
                Button {
                    AppAnalytics.tap("branding_info_collapse")
                    withAnimation { expanded = false }
                } label: {
                    HStack {
                        Text("Pay-per-document watermark")
                            .font(.subheadline.weight(.semibold))
                        Spacer()
                        Image(systemName: "chevron.up")
                            .font(.caption)
                    }
                }
                .foregroundColor(.primary)
            } else {
                Text("Pay-per-document watermark")
                    .font(.subheadline.weight(.semibold))
            }
            Text("The first document stays clean. From the second one, “Processed by DocuTranslate” stays at the bottom until you pay \(store.priceText) to remove it from that document.")
                .font(.caption)
                .foregroundColor(.secondary)

            Button {
                store.logPurchaseButtonClick(source: "banner")
                Task { await buy() }
            } label: {
                HStack {
                    if store.isLoading {
                        ProgressView().tint(.white)
                    }
                    Text("Remove watermark — \(store.priceText)")
                        .font(.subheadline.weight(.semibold))
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
                .background(Color.blue)
                .foregroundColor(.white)
                .cornerRadius(12)
            }
            .disabled(store.isLoading)

            PurchaseLegalLinks()
        }
        .padding()
        .background(Color.orange.opacity(0.12))
        .cornerRadius(14)
        .alert("Purchase", isPresented: .init(
            get: { errorMessage != nil },
            set: { if !$0 { errorMessage = nil } }
        )) {
            Button("OK", role: .cancel, action: AppAnalytics.action("branding_error_ok") {})
        } message: {
            Text(errorMessage ?? "")
        }
    }

    private func buy() async {
        do {
            try await store.purchaseRemoval(for: document.id, source: "banner")
            document.brandingRemoved = true
            onRemoved?(document)
        } catch BrandingPurchaseError.cancelled {
            return
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

struct PaywallWatermarkBadge: View {
    var canvasSize: CGSize
    var onClose: () -> Void

    var body: some View {
        DiagonalGlassWatermark(onRemove: onClose)
            .frame(width: canvasSize.width, height: canvasSize.height)
    }
}

struct DiagonalGlassWatermark: View {
    var onRemove: (() -> Void)? = nil

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Canvas { context, size in
                let fontSize = max(16, min(size.width, size.height) * 0.052)
                let sample = DocumentBranding.tag
                let textWidth = CGFloat(sample.count) * fontSize * 0.52
                let stepX = textWidth + fontSize * 1.3
                let stepY = fontSize * 3.4
                let span = hypot(size.width, size.height)
                context.translateBy(x: size.width / 2, y: size.height / 2)
                context.rotate(by: .degrees(DocumentBranding.angleDegrees))
                let frost = Text(sample)
                    .font(.system(size: fontSize, weight: .semibold))
                    .foregroundStyle(Color.white.opacity(0.55))
                let tint = Text(sample)
                    .font(.system(size: fontSize, weight: .semibold))
                    .foregroundStyle(Color.black.opacity(0.18))
                var row = 0
                var y = -span
                while y < span {
                    var x = -span
                    let shift = row.isMultiple(of: 2) ? 0 : stepX / 2
                    while x < span {
                        let point = CGPoint(x: x + shift + textWidth / 2, y: y)
                        context.draw(frost, at: point, anchor: .center)
                        context.draw(tint, at: point, anchor: .center)
                        x += stepX
                    }
                    y += stepY
                    row += 1
                }
            }
            .allowsHitTesting(false)

            if let onRemove {
                Button(action: onRemove) {
                    Image(systemName: "xmark.circle.fill")
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(.white, Color.red)
                        .font(.title3)
                        .shadow(color: .black.opacity(0.35), radius: 1, y: 1)
                }
                .buttonStyle(.plain)
                .padding(12)
                .accessibilityLabel("Remove watermark")
            }
        }
    }
}
