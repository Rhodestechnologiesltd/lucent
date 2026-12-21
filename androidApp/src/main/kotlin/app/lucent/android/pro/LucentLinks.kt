package app.lucent.android.pro

import android.net.Uri

/**
 * Lucent's published pages, shown on the paywall.
 *
 * Set both to the pages Rhodes Technologies Ltd publishes before a release. While either still
 * contains "placeholder", a release build stops with an error (see androidApp/build.gradle.kts),
 * so a placeholder can never reach Google Play.
 */
object LucentLinks {
    val privacy: Uri = Uri.parse("https://lensora.rhodesemea.com/privacy/")
    val terms: Uri = Uri.parse("https://play.google.com/about/play-terms/")
    const val SUPPORT_EMAIL = "support@rhodes.mu"
}
