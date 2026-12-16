package app.lucent.android.logic

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.util.Locale

/** Release fixes: localized per-month price, purchase checks, trial wording. */
class BillingTextTest {

    @Test fun perMonthInDollars() {
        assertEquals("$1.67/month", BillingText.perMonth(19_990_000L, "USD", Locale.US))
    }

    @Test fun perMonthWithTheSymbolAfterTheNumber() {
        val text = BillingText.perMonth(19_990_000L, "EUR", Locale.GERMANY)!!
        assertTrue(text, text.startsWith("1,67") && text.contains("€") && text.endsWith("/month"))
    }

    @Test fun perMonthWithoutDecimals() {
        // Yen has no minor unit: 3,000 a year is 250 a month, with no ",00".
        val text = BillingText.perMonth(3_000_000_000L, "JPY", Locale.JAPAN)!!
        assertTrue(text, text.contains("250") && !text.contains(".00"))
    }

    @Test fun unknownCurrencyShowsNothing() {
        assertEquals(null, BillingText.perMonth(1_000_000L, "XXQ", Locale.US))
    }

    @Test fun proFromEitherProduct() {
        assertTrue(BillingText.ownsPro(listOf("lucent_pro"), "lucent_pro", "lucent_pro_lifetime"))
        assertTrue(BillingText.ownsPro(listOf("lucent_pro_lifetime"), "lucent_pro", "lucent_pro_lifetime"))
        assertFalse(BillingText.ownsPro(emptyList(), "lucent_pro", "lucent_pro_lifetime"))
    }

    @Test fun noTrialMeansNoTrialWording() {
        val text = BillingText.disclosure(Plan.YEARLY, "$19.99", 0, false)
        assertFalse(text, text.contains("trial"))
        assertTrue(text, text.contains("automatically renew at $19.99 per year"))
    }
}
