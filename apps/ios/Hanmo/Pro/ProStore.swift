import StoreKit
import SwiftUI

/// 翰墨 Pro: bought once, kept for good. It lifts the limit on works, exports the writing as a
/// video, and syncs the library through iCloud.
@MainActor
final class ProStore: ObservableObject {
    /// The one thing on sale: a non-consumable. Keep in step with App Store Connect and `Hanmo.storekit`.
    nonisolated static let productID = "so.oooo.hanmo.pro"
    /// How many works of one's own the free plan holds. The samples are not counted.
    nonisolated static let freeWorks = 5

    private static let unlockedKey = "proUnlocked"
    private static let cloudKey = "cloudSync"

    @Published private(set) var isPro: Bool
    /// The product as the App Store describes it, once it has answered.
    @Published private(set) var product: Product?
    /// The App Store was asked for the product and did not give it: no price can be shown, and
    /// nothing can be bought until it does.
    @Published private(set) var productMissing = false
    private var loadingProduct = false
    /// Buying or restoring is under way.
    @Published private(set) var busy = false
    /// What went wrong last, in words for the user.
    @Published var problem: String?
    /// The user wants the library synced through iCloud. Only does anything with Pro.
    @Published var cloudWanted: Bool {
        didSet { UserDefaults.standard.set(cloudWanted, forKey: Self.cloudKey) }
    }

    private var updates: Task<Void, Never>?

    /// Launch arguments for UI checks: `-pro` and `-free` settle the matter without the store.
    private static var forced: Bool? {
        #if DEBUG
        let args = ProcessInfo.processInfo.arguments
        if args.contains("-pro") { return true }
        if args.contains("-free") { return false }
        #endif
        return nil
    }

    /// What was known at the last launch, so the app does not start as if nothing was bought.
    private static var remembered: Bool { forced ?? UserDefaults.standard.bool(forKey: unlockedKey) }

    /// Whether syncing should be running, for the library to read before any view is up.
    static var cloudWanted: Bool { remembered && UserDefaults.standard.bool(forKey: cloudKey) }

    /// Syncing is on: asked for, and paid for.
    var cloudOn: Bool { isPro && cloudWanted }

    init() {
        isPro = Self.remembered
        cloudWanted = UserDefaults.standard.bool(forKey: Self.cloudKey)
        guard Self.forced == nil else { return }
        // Purchases made elsewhere, refunds, and ones that finish after the app was left.
        updates = Task { [weak self] in
            for await result in Transaction.updates {
                if case .verified(let transaction) = result { await transaction.finish() }
                await self?.refresh()
            }
        }
        Task {
            await refresh()
            await loadProduct()
        }
    }

    deinit { updates?.cancel() }

    /// Whether another work may be added to a library that has `count` of the user's own.
    func canAdd(to count: Int) -> Bool { isPro || count < Self.freeWorks }

    /// Asks the system what has been bought. It answers from what it keeps on the device, so
    /// this works offline too.
    func refresh() async {
        guard Self.forced == nil else { return }
        var owned = false
        for await result in Transaction.currentEntitlements {
            if case .verified(let transaction) = result,
               transaction.productID == Self.productID, transaction.revocationDate == nil {
                owned = true
            }
        }
        set(owned)
    }

    private func set(_ owned: Bool) {
        UserDefaults.standard.set(owned, forKey: Self.unlockedKey)
        if isPro != owned { isPro = owned }
    }

    func loadProduct() async {
        guard product == nil, !loadingProduct else { return }
        loadingProduct = true
        productMissing = false
        product = try? await Product.products(for: [Self.productID]).first
        loadingProduct = false
        productMissing = product == nil
    }

    func buy() async {
        guard !busy else { return }
        busy = true
        problem = nil
        defer { busy = false }
        await loadProduct()
        guard let product else {
            problem = String(localized: "暂时连不上 App Store，请稍后再试。")
            return
        }
        do {
            switch try await product.purchase() {
            case .success(.verified(let transaction)):
                // Tell AirPayment about the sale; it never decides the entitlement.
                PurchaseReporter.report(
                    .verified(transaction),
                    attribution: PurchaseAttributionContext(source: "paywall")
                )
                await transaction.finish()
                set(true)
            case .success(.unverified):
                problem = String(localized: "这笔购买没有通过验证。")
            case .pending:
                problem = String(localized: "购买正在等待批准，批准后会自动解锁。")
            case .userCancelled:
                break
            @unknown default:
                break
            }
        } catch {
            problem = String(localized: "购买没有完成：\(error.localizedDescription)")
        }
    }

    /// Asks the App Store again for what this account has bought.
    func restore() async {
        guard !busy else { return }
        busy = true
        problem = nil
        defer { busy = false }
        do {
            try await AppStore.sync()
            await refresh()
            if !isPro { problem = String(localized: "这个 Apple 账户下没有找到购买记录。") }
        } catch {
            // Backing out of the sign-in is not a failure worth a message.
            if case StoreKitError.userCancelled = error { return }
            problem = String(localized: "恢复购买没有完成：\(error.localizedDescription)")
        }
    }
}
