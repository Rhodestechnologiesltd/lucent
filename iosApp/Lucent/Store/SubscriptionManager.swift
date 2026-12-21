import Foundation
import Observation
import StoreKit

/// Lucent Pro through the App Store (StoreKit 2): monthly and yearly subscriptions with a
/// 3-day free trial, and a one-time Lifetime purchase. Apple's own purchase sheet is used for
/// every payment; Lucent never sees payment details.
///
/// The App Store is the source of truth: `isPro` comes from the verified transactions iOS keeps
/// for this Apple Account (current subscriptions, including the trial, and Lifetime).
@MainActor
@Observable
final class SubscriptionManager {
    static let shared = SubscriptionManager()

    enum Plan: String, CaseIterable, Identifiable, Sendable {
        case yearly, monthly, lifetime

        var id: String { rawValue }

        /// Must match the products in App Store Connect (and Lucent.storekit for local testing).
        var productID: String {
            switch self {
            case .monthly: return "mu.rhodes.lucent.pro.monthly"
            case .yearly: return "mu.rhodes.lucent.pro.yearly"
            case .lifetime: return "mu.rhodes.lucent.pro.lifetime"
            }
        }

        var title: String {
            switch self {
            case .monthly: return "1 Month"
            case .yearly: return "1 Year"
            case .lifetime: return "Lifetime"
            }
        }

        var isSubscription: Bool { self != .lifetime }

        init?(productID: String) {
            guard let plan = Plan.allCases.first(where: { $0.productID == productID }) else { return nil }
            self = plan
        }
    }

    enum Outcome: Equatable {
        case purchased, pending, cancelled
        case failed(String)
    }

    private(set) var products: [Plan: Product] = [:]
    private(set) var isPro: Bool
    private(set) var activePlan: Plan?
    /// Whether this Apple Account can still get the free trial (once per subscription group).
    /// False until the App Store has answered, so no trial is ever promised before it is confirmed.
    private(set) var trialEligible = false
    private(set) var loadingProducts = false
    private(set) var productsError: String?

    @ObservationIgnored private var updatesTask: Task<Void, Never>?
    private static let cacheKey = "lucent.pro.cached"

    private init() {
        // The last known state, so Pro users are not shown the free version for a moment at launch.
        // It is replaced as soon as iOS reports the real entitlements.
        isPro = UserDefaults.standard.bool(forKey: Self.cacheKey)
    }

    /// Call once at launch.
    func start() {
        guard updatesTask == nil else { return }
        // Renewals, refunds, Ask to Buy approvals, purchases on other devices, cancellations.
        updatesTask = Task { [weak self] in
            for await update in Transaction.updates {
                if case .verified(let transaction) = update {
                    await transaction.finish()
                }
                await self?.refresh()
            }
        }
        Task {
            await loadProducts()
            await refresh()
        }
    }

    func loadProducts() async {
        guard products.isEmpty, !loadingProducts else { return }
        loadingProducts = true
        defer { loadingProducts = false }
        do {
            let loaded = try await Product.products(for: Plan.allCases.map(\.productID))
            var map: [Plan: Product] = [:]
            for product in loaded {
                if let plan = Plan(productID: product.id) { map[plan] = product }
            }
            products = map
            productsError = map.isEmpty ? "Plans are not available right now. Check your connection and try again." : nil
            await updateTrialEligibility()
        } catch {
            productsError = "Plans are not available right now. Check your connection and try again."
            AppLog.warning("Products did not load: \(error.localizedDescription)", .ui)
        }
    }

    /// Reads the current entitlements from iOS.
    func refresh() async {
        var plan: Plan?
        for await result in Transaction.currentEntitlements {
            guard case .verified(let transaction) = result, transaction.revocationDate == nil,
                  let owned = Plan(productID: transaction.productID) else { continue }
            // Lifetime wins over a subscription; a year over a month.
            if plan == nil || owned == .lifetime || (owned == .yearly && plan == .monthly) { plan = owned }
        }
        let wasPro = isPro
        activePlan = plan
        isPro = plan != nil
        UserDefaults.standard.set(isPro, forKey: Self.cacheKey)
        if wasPro != isPro { AppLog.info("Lensora Pro \(isPro ? "active (\(plan?.rawValue ?? ""))" : "not active")", .ui) }
        await updateTrialEligibility()
    }

    private func updateTrialEligibility() async {
        // Both plans share one subscription group, so either product answers for the account.
        if let subscription = products[.yearly]?.subscription ?? products[.monthly]?.subscription {
            trialEligible = await subscription.isEligibleForIntroOffer
        } else {
            trialEligible = false
        }
    }

    /// Shows Apple's purchase sheet.
    func purchase(_ plan: Plan) async -> Outcome {
        guard let product = products[plan] else {
            return .failed(productsError ?? "This plan is not available right now.")
        }
        do {
            let result = try await product.purchase()
            switch result {
            case .success(let verification):
                guard case .verified(let transaction) = verification else {
                    return .failed("The App Store could not verify this purchase.")
                }
                await transaction.finish()
                await refresh()
                AppLog.info("Purchased \(plan.rawValue)", .ui)
                return .purchased
            case .pending:
                // Ask to Buy or a payment that needs approval: Pro unlocks when it is approved.
                return .pending
            case .userCancelled:
                return .cancelled
            @unknown default:
                return .cancelled
            }
        } catch {
            return .failed(error.localizedDescription)
        }
    }

    /// Restore Purchases: asks the App Store for this account's purchases again.
    func restore() async -> Bool {
        do {
            try await AppStore.sync()
        } catch {
            AppLog.warning("Restore failed: \(error.localizedDescription)", .ui)
        }
        await refresh()
        return isPro
    }

    // MARK: - Text for the paywall

    func price(_ plan: Plan) -> String? { products[plan]?.displayPrice }

    /// Yearly price per month, e.g. "$1.66/month".
    func yearlyPerMonth() -> String? {
        guard let product = products[.yearly] else { return nil }
        let monthly = product.price / 12
        return monthly.formatted(product.priceFormatStyle) + "/month"
    }

    /// Days of free trial this account would get on `plan`, read from the App Store product.
    /// nil when the product is not loaded, has no free-trial offer, or the account already used it:
    /// the paywall then never mentions a trial.
    func trialDays(for plan: Plan) -> Int? {
        guard trialEligible, plan.isSubscription,
              let offer = products[plan]?.subscription?.introductoryOffer,
              offer.paymentMode == .freeTrial else { return nil }
        switch offer.period.unit {
        case .day: return offer.period.value * offer.periodCount
        case .week: return offer.period.value * 7 * offer.periodCount
        case .month: return offer.period.value * 30 * offer.periodCount
        default: return nil
        }
    }

    /// The trial to advertise in the paywall heading: the yearly plan's, else the monthly one's.
    var advertisedTrialDays: Int? { trialDays(for: .yearly) ?? trialDays(for: .monthly) }

    /// The renewal terms Apple requires next to the purchase button, with the real price.
    func disclosure(for plan: Plan) -> String {
        let price = price(plan) ?? "the listed price"
        switch plan {
        case .lifetime:
            return "Lifetime is a single payment of \(price). It is not a subscription and never renews."
        case .monthly, .yearly:
            let period = plan == .monthly ? "month" : "year"
            if let days = trialDays(for: plan) {
                return "After your \(days)-day free trial, your subscription will automatically renew at \(price) per \(period) unless cancelled at least 24 hours before the end of the trial period. Payment is charged to your Apple Account when the trial ends. Cancel anytime in Settings › Apple Account › Subscriptions."
            }
            return "Your subscription will automatically renew at \(price) per \(period) unless cancelled at least 24 hours before the end of the current period. Payment is charged to your Apple Account at confirmation of purchase. Cancel anytime in Settings › Apple Account › Subscriptions."
        }
    }
}
