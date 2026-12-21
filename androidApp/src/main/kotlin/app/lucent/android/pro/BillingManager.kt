package app.lucent.android.pro

import android.app.Activity
import android.content.Context
import android.net.Uri
import app.lucent.android.log.AppLog
import app.lucent.android.logic.BillingText
import app.lucent.android.logic.Plan
import com.android.billingclient.api.AcknowledgePurchaseParams
import com.android.billingclient.api.BillingClient
import com.android.billingclient.api.BillingClientStateListener
import com.android.billingclient.api.BillingFlowParams
import com.android.billingclient.api.BillingResult
import com.android.billingclient.api.PendingPurchasesParams
import com.android.billingclient.api.ProductDetails
import com.android.billingclient.api.Purchase
import com.android.billingclient.api.PurchasesUpdatedListener
import com.android.billingclient.api.QueryProductDetailsParams
import com.android.billingclient.api.QueryPurchasesParams
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update

/**
 * Lucent Pro through Google Play Billing: one subscription ("lucent_pro") with monthly and
 * yearly base plans, each with a free-trial offer set in Play Console, and a one-time "lucent_pro_lifetime".
 * Google Play's own purchase sheet is used for every payment.
 *
 * Play Console setup must match these IDs (see the setup guide).
 */
object BillingManager : PurchasesUpdatedListener {
    const val SUBSCRIPTION_ID = "lucent_pro"
    const val LIFETIME_ID = "lucent_pro_lifetime"
    private const val PREFS = "lucent.billing"
    private const val CACHED_PRO = "pro.cached"

    data class Offer(
        val plan: Plan,
        /** Recurring price (or the one-time price), formatted by Google Play in the buyer's currency. */
        val price: String,
        /** Free-trial length when this account can still get it; Google Play only offers it to eligible accounts. */
        val trialDays: Int?,
        val offerToken: String?,
        val details: ProductDetails,
        val priceMicros: Long,
        /** ISO 4217 code of [price], e.g. "USD", "EUR". */
        val currencyCode: String,
    )

    data class State(
        val isPro: Boolean = false,
        /** Owns Lifetime. */
        val lifetime: Boolean = false,
        /** Has a running subscription (trial included); Play does not say which base plan here. */
        val subscribed: Boolean = false,
        val offers: Map<Plan, Offer> = emptyMap(),
        val loading: Boolean = true,
        val error: String? = null,
        val note: String? = null,
    ) {
        /** The trial to advertise in the paywall heading; null when Google Play offers none to this account. */
        val advertisedTrialDays: Int? get() = offers[Plan.YEARLY]?.trialDays ?: offers[Plan.MONTHLY]?.trialDays
        fun disclosure(plan: Plan): String {
            val days = offers[plan]?.trialDays
            return BillingText.disclosure(plan, offers[plan]?.price, days ?: 0, days != null)
        }
    }

    private val mutableState = MutableStateFlow(State())
    val state: StateFlow<State> = mutableState.asStateFlow()

    private var client: BillingClient? = null
    private var context: Context? = null
    /** Called after a purchase finishes (true) or fails/cancels (false). */
    var onPurchaseFinished: (Boolean) -> Unit = {}

    fun start(context: Context) {
        if (client != null) return
        this.context = context.applicationContext
        val cached = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE).getBoolean(CACHED_PRO, false)
        mutableState.update { it.copy(isPro = cached) }
        client = BillingClient.newBuilder(context.applicationContext)
            .setListener(this)
            .enablePendingPurchases(PendingPurchasesParams.newBuilder().enableOneTimeProducts().build())
            .enableAutoServiceReconnection()
            .build()
        connect()
    }

    private fun connect() {
        client?.startConnection(object : BillingClientStateListener {
            override fun onBillingSetupFinished(result: BillingResult) {
                if (result.responseCode == BillingClient.BillingResponseCode.OK) {
                    loadProducts()
                    refresh()
                } else {
                    AppLog.warning("Billing not available: ${result.debugMessage}", AppLog.Category.BILLING)
                    mutableState.update { it.copy(loading = false, error = "Google Play is not available right now. Check your connection and try again.") }
                }
            }

            override fun onBillingServiceDisconnected() = Unit // Reconnects automatically.
        })
    }

    fun retry() {
        mutableState.update { it.copy(loading = true, error = null) }
        if (client?.isReady == true) { loadProducts(); refresh() } else connect()
    }

    // MARK: Products

    private fun loadProducts() {
        val billing = client ?: return
        query(billing, SUBSCRIPTION_ID, BillingClient.ProductType.SUBS) { details ->
            val offers = mutableMapOf<Plan, Offer>()
            for ((plan, basePlan) in listOf(Plan.MONTHLY to "monthly", Plan.YEARLY to "yearly")) {
                val forPlan = details?.subscriptionOfferDetails?.filter { it.basePlanId == basePlan }.orEmpty()
                // A free-trial offer is listed only if this account can still use it.
                val trial = forPlan.firstOrNull { o ->
                    o.offerId != null && o.pricingPhases.pricingPhaseList.firstOrNull()?.priceAmountMicros == 0L
                }
                val chosen = trial ?: forPlan.firstOrNull { it.offerId == null } ?: forPlan.firstOrNull() ?: continue
                val recurring = chosen.pricingPhases.pricingPhaseList.last()
                val trialDays = trial?.pricingPhases?.pricingPhaseList?.firstOrNull()?.billingPeriod?.let { BillingText.days(it) }
                offers[plan] = Offer(plan, recurring.formattedPrice, trialDays, chosen.offerToken, details!!, recurring.priceAmountMicros, recurring.priceCurrencyCode)
            }
            mutableState.update { it.copy(offers = it.offers + offers, loading = false, error = if (offers.isEmpty() && it.offers.isEmpty()) "Plans are not available right now." else null) }
        }
        query(billing, LIFETIME_ID, BillingClient.ProductType.INAPP) { details ->
            val price = details?.oneTimePurchaseOfferDetails ?: return@query
            val offer = Offer(Plan.LIFETIME, price.formattedPrice, null, null, details, price.priceAmountMicros, price.priceCurrencyCode)
            mutableState.update { it.copy(offers = it.offers + (Plan.LIFETIME to offer), loading = false) }
        }
    }

    private fun query(billing: BillingClient, id: String, type: String, done: (ProductDetails?) -> Unit) {
        val params = QueryProductDetailsParams.newBuilder()
            .setProductList(listOf(QueryProductDetailsParams.Product.newBuilder().setProductId(id).setProductType(type).build()))
            .build()
        billing.queryProductDetailsAsync(params) { result, products ->
            if (result.responseCode != BillingClient.BillingResponseCode.OK) {
                AppLog.warning("Products ($id) did not load: ${result.debugMessage}", AppLog.Category.BILLING)
                mutableState.update { it.copy(loading = false, error = "Plans are not available right now. Check your connection and try again.") }
                return@queryProductDetailsAsync
            }
            done(products.productDetailsList.firstOrNull())
        }
    }

    /** Yearly price per month, in the yearly price's currency, formatted for the phone's language. */
    fun yearlyPerMonth(): String? {
        val yearly = state.value.offers[Plan.YEARLY] ?: return null
        return BillingText.perMonth(yearly.priceMicros, yearly.currencyCode, java.util.Locale.getDefault())
    }

    // MARK: Entitlements

    /** Asks Google Play which purchases this account owns (also "Restore Purchases"). */
    fun refresh(done: (Boolean) -> Unit = {}) {
        val billing = client ?: return done(state.value.isPro)
        val owned = mutableListOf<Purchase>()
        var failed = false
        var remaining = 2
        for (type in listOf(BillingClient.ProductType.SUBS, BillingClient.ProductType.INAPP)) {
            billing.queryPurchasesAsync(QueryPurchasesParams.newBuilder().setProductType(type).build()) { result, purchases ->
                synchronized(owned) {
                    if (result.responseCode == BillingClient.BillingResponseCode.OK) owned += purchases
                    else failed = true
                    remaining--
                    if (remaining == 0) {
                        if (failed && !BillingText.ownsPro(owned.filter { it.purchaseState == Purchase.PurchaseState.PURCHASED }.flatMap { it.products }, SUBSCRIPTION_ID, LIFETIME_ID)) {
                            // Offline or Play busy: an unanswered question is not “owns nothing”.
                            // Keep the last known state and ask again on the next resume.
                            AppLog.warning("Purchase check incomplete; keeping last known state", AppLog.Category.BILLING)
                        } else {
                            apply(owned)
                        }
                        done(state.value.isPro)
                    }
                }
            }
        }
    }

    private fun apply(purchases: List<Purchase>) {
        val active = purchases.filter { it.purchaseState == Purchase.PurchaseState.PURCHASED }
        active.filter { !it.isAcknowledged }.forEach(::acknowledge)
        val lifetime = active.any { LIFETIME_ID in it.products }
        val subscribed = active.any { SUBSCRIPTION_ID in it.products }
        val isPro = lifetime || subscribed
        if (isPro != state.value.isPro) AppLog.info("Lensora Pro ${if (isPro) "active" else "not active"}", AppLog.Category.BILLING)
        context?.getSharedPreferences(PREFS, Context.MODE_PRIVATE)?.edit()?.putBoolean(CACHED_PRO, isPro)?.apply()
        mutableState.update { it.copy(isPro = isPro, lifetime = lifetime, subscribed = subscribed) }
    }

    /** Google Play refunds purchases that are not acknowledged within 3 days. */
    private fun acknowledge(purchase: Purchase) {
        client?.acknowledgePurchase(AcknowledgePurchaseParams.newBuilder().setPurchaseToken(purchase.purchaseToken).build()) { result ->
            if (result.responseCode != BillingClient.BillingResponseCode.OK) {
                AppLog.error("Acknowledge failed: ${result.debugMessage}", AppLog.Category.BILLING)
            }
        }
    }

    // MARK: Buying

    /** Opens Google Play's purchase sheet. */
    fun purchase(activity: Activity, plan: Plan): Boolean {
        val billing = client ?: return false
        val offer = state.value.offers[plan] ?: return false
        val params = BillingFlowParams.ProductDetailsParams.newBuilder().setProductDetails(offer.details).apply {
            offer.offerToken?.let { setOfferToken(it) }
        }.build()
        val result = billing.launchBillingFlow(activity, BillingFlowParams.newBuilder().setProductDetailsParamsList(listOf(params)).build())
        return result.responseCode == BillingClient.BillingResponseCode.OK
    }

    override fun onPurchasesUpdated(result: BillingResult, purchases: MutableList<Purchase>?) {
        when (result.responseCode) {
            BillingClient.BillingResponseCode.OK -> {
                val list = purchases.orEmpty()
                if (list.any { it.purchaseState == Purchase.PurchaseState.PENDING }) {
                    mutableState.update { it.copy(note = "Waiting for approval. Lensora Pro unlocks as soon as the payment is approved.") }
                }
                refresh { pro -> onPurchaseFinished(pro) }
            }
            BillingClient.BillingResponseCode.ITEM_ALREADY_OWNED -> refresh { pro -> onPurchaseFinished(pro) }
            BillingClient.BillingResponseCode.USER_CANCELED -> onPurchaseFinished(false)
            else -> {
                AppLog.warning("Purchase failed: ${result.responseCode} ${result.debugMessage}", AppLog.Category.BILLING)
                mutableState.update { it.copy(note = "The purchase did not go through. Try again.") }
                onPurchaseFinished(false)
            }
        }
    }

    fun clearNote() = mutableState.update { it.copy(note = null) }

    /** Google Play's subscription page for Lucent (manage or cancel). */
    fun manageUri(packageName: String): Uri =
        Uri.parse("https://play.google.com/store/account/subscriptions?sku=$SUBSCRIPTION_ID&package=$packageName")

}
