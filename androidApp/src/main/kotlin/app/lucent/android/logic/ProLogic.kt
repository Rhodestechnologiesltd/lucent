package app.lucent.android.logic

import kotlin.math.ln
import kotlin.math.pow
import kotlin.math.roundToInt

/**
 * Size and place of the free version's "SHOT ON LUCENT" mark (same as iOS): centred on the
 * picture, along its diagonal rising from bottom-left to top-right, about 60% of the diagonal long.
 * [angleDegrees] is counter-clockwise as seen; Android canvases turn clockwise, so draw with -angle.
 */
data class WatermarkLayout(val markHeight: Int, val angleDegrees: Double) {
    /** Centre of a [width] × [height] picture, where the mark's centre goes. */
    fun center(width: Int, height: Int): Pair<Float, Float> = width / 2f to height / 2f

    companion object {
        /** 0.6 × 255: the mark shows over the picture without hiding it. */
        const val ALPHA = 153

        fun forPicture(width: Int, height: Int): WatermarkLayout {
            val diagonal = kotlin.math.hypot(width.toDouble(), height.toDouble())
            val angle = Math.toDegrees(kotlin.math.atan2(height.toDouble(), width.toDouble()))
            return WatermarkLayout((diagonal * 0.08).roundToInt(), angle)
        }
    }
}

enum class Plan(val title: String) {
    YEARLY("1 Year"), MONTHLY("1 Month"), LIFETIME("Lifetime");

    val isSubscription get() = this != LIFETIME
}

/** The renewal terms shown next to the purchase button, with the real price from Google Play. */
object BillingText {
    fun disclosure(plan: Plan, price: String?, trialDays: Int, trialEligible: Boolean): String {
        val shown = price ?: "the listed price"
        return when (plan) {
            Plan.LIFETIME -> "Lifetime is a single payment of $shown. It is not a subscription and never renews."
            Plan.MONTHLY, Plan.YEARLY -> {
                val period = if (plan == Plan.MONTHLY) "month" else "year"
                if (trialEligible) {
                    "After your $trialDays-day free trial, your subscription will automatically renew at $shown per $period " +
                        "unless cancelled at least 24 hours before the end of the trial period. Payment is charged to your " +
                        "Google Play account when the trial ends. Cancel anytime in Google Play › Payments & subscriptions › Subscriptions."
                } else {
                    "Your subscription will automatically renew at $shown per $period unless cancelled at least 24 hours " +
                        "before the end of the current period. Payment is charged to your Google Play account at confirmation " +
                        "of purchase. Cancel anytime in Google Play › Payments & subscriptions › Subscriptions."
                }
            }
        }
    }

    /** [micros] a year as a monthly amount, e.g. "$1.67/month" or "1,67 €/month", in [currencyCode]. */
    fun perMonth(micros: Long, currencyCode: String, locale: java.util.Locale): String? {
        val currency = runCatching { java.util.Currency.getInstance(currencyCode) }.getOrNull() ?: return null
        val format = java.text.NumberFormat.getCurrencyInstance(locale).apply {
            this.currency = currency
            maximumFractionDigits = currency.defaultFractionDigits.coerceAtLeast(0)
            minimumFractionDigits = currency.defaultFractionDigits.coerceAtLeast(0)
        }
        return format.format(micros / 12 / 1_000_000.0) + "/month"
    }

    /** Whether any of these owned product IDs is Lucent Pro. */
    fun ownsPro(productIds: List<String>, subscriptionId: String, lifetimeId: String): Boolean =
        subscriptionId in productIds || lifetimeId in productIds

    /** Days in an ISO-8601 period such as "P3D" or "P1W". */
    fun days(period: String): Int? {
        val match = Regex("""P(?:(\d+)W)?(?:(\d+)D)?""").matchEntire(period) ?: return null
        val weeks = match.groupValues[1].toIntOrNull() ?: 0
        val days = match.groupValues[2].toIntOrNull() ?: 0
        return (weeks * 7 + days).takeIf { it > 0 }
    }
}

/** Exposure helpers for Android's camera readings. */
object MeterMath {
    /**
     * Approximate colour temperature from the white-balance gains the camera applied: warm
     * light needs more blue gain. Within a few hundred kelvin, enough for suggestions and the WB chip.
     */
    fun kelvinFromGains(redGain: Double, blueGain: Double): Double {
        if (redGain <= 0 || blueGain <= 0) return 5500.0
        return (6500.0 / (blueGain / redGain).pow(0.9)).coerceIn(2000.0, 12000.0)
    }

    /**
     * How far the picture is from a correct exposure, in stops (positive = too bright), from the
     * mean of the image's tone (0…1, display-encoded). Middle grey displays at about 0.46.
     */
    fun meterOffset(meanTone: Double): Double {
        val linear = meanTone.coerceIn(0.002, 1.0).pow(2.2)
        return ln(linear / 0.18) / ln(2.0)
    }

    /** The white-balance presets Android cameras offer, with their nominal temperature. */
    val whiteBalancePresets: List<Pair<String, Double>> = listOf(
        "Tungsten" to 2850.0, "Fluorescent" to 4000.0, "Daylight" to 5500.0, "Cloudy" to 6500.0, "Shade" to 7500.0,
    )
}
