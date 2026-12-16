package app.lucent.core.suggest

import kotlin.math.log2
import kotlin.math.roundToInt

/**
 * What the camera is seeing, from readings Lucent already takes. No location, network or
 * weather: "temperature" is the colour temperature of the light.
 * Same rules as the iOS app's SuggestionEngine.swift.
 */
data class SceneSnapshot(
    val iso: Double,
    val shutterSeconds: Double,
    val fNumber: Double,
    val kelvin: Double,
    val exposureBias: Double,
    val highlightsClipped: Double?,
    val shadowsClipped: Double?,
    val darkShare: Double?,
    val hour: Int,
    val isVideo: Boolean,
    val isFrontCamera: Boolean,
    val isManualExposure: Boolean,
    val activeSceneId: String?,
) {
    /** EV at ISO 100: about 15 in sun, 12 overcast, 7 indoors, 3 at night. Compensation added back. */
    val sceneEv: Double
        get() = if (shutterSeconds <= 0 || iso <= 0 || fNumber <= 0) 10.0
        else log2(fNumber * fNumber / shutterSeconds) - log2(iso / 100.0) + exposureBias

    val isNightTime: Boolean get() = hour >= 19 || hour < 6
    val looksIndoors: Boolean get() = kelvin < 4200 && sceneEv < 9

    companion object {
        /** Share of the frame in the darkest quarter, from a 64-bin square-root-scaled histogram. */
        fun darkShare(bins: FloatArray): Double? {
            if (bins.size < 4) return null
            val counts = bins.map { it.toDouble() * it }
            val total = counts.sum()
            if (total <= 0) return null
            return counts.take(bins.size / 4).sum() / total
        }
    }
}

sealed interface SuggestionAction {
    data class SceneProfile(val id: String) : SuggestionAction
    data class VideoPreset(val id: String) : SuggestionAction
    data class ExposureBias(val step: Double) : SuggestionAction
}

data class Suggestion(val id: String, val title: String, val reason: String, val action: SuggestionAction)

object SuggestionEngine {

    fun suggest(s: SceneSnapshot): Suggestion? {
        if (s.isManualExposure) return null
        val ev = s.sceneEv
        val sceneChosen = s.activeSceneId != null
        val place = if (s.looksIndoors) "indoors" else if (s.isNightTime) "outside at night" else "outside"

        val dimLimit = if (s.isNightTime) 5.5 else 4.5
        if (!sceneChosen && ev < dimLimit) {
            val reason = "Dim light $place (about EV ${ev.roundToInt()}). Slower shutter, less noise; hold steady."
            return if (s.isVideo) Suggestion("night", "Night / Dark", reason, SuggestionAction.VideoPreset("video.lowlight"))
            else Suggestion("night", "Evening / Night", reason, SuggestionAction.SceneProfile("builtin.night"))
        }

        val high = s.highlightsClipped
        val dark = s.darkShare
        if (!sceneChosen && ev >= 9 && high != null && dark != null && high > 0.03 && dark > 0.35) {
            val reason = "Bright background, dark subject. Exposes for the face instead of the sky."
            return if (s.isVideo) Suggestion("backlit", "Backlit", reason, SuggestionAction.VideoPreset("video.backlit"))
            else Suggestion("backlit", "Backlit Portrait", reason, SuggestionAction.SceneProfile("builtin.backlit-portrait"))
        }

        if (!sceneChosen && !s.isFrontCamera && ev >= 15.5 && s.kelvin >= 5000 && (high ?: 0.0) < 0.02) {
            val reason = "Very bright light (about EV ${ev.roundToInt()}). Keeps snow, sand and water white, not grey."
            return if (s.isVideo) Suggestion("bright", "Snow / Beach", reason, SuggestionAction.VideoPreset("video.snowbeach"))
            else Suggestion("bright", "Snow / Beach", reason, SuggestionAction.SceneProfile("builtin.snow-beach"))
        }

        if (high != null && high > 0.04 && s.exposureBias > -2) {
            val step = if (s.exposureBias - 0.7 < -2) -2 - s.exposureBias else -0.7
            return Suggestion("highlights", "${format(step)} EV",
                "Bright areas are losing detail (${(high * 100).roundToInt()}% pure white).",
                SuggestionAction.ExposureBias(step))
        }

        val low = s.shadowsClipped
        if (ev >= dimLimit && low != null && low > 0.10 && (high ?: 0.0) < 0.005 && s.exposureBias < 2) {
            val step = if (s.exposureBias + 0.7 > 2) 2 - s.exposureBias else 0.7
            return Suggestion("shadows", "${format(step)} EV",
                "Dark areas are losing detail (${(low * 100).roundToInt()}% pure black).",
                SuggestionAction.ExposureBias(step))
        }
        return null
    }

    fun format(ev: Double): String {
        val tenths = (ev * 10).roundToInt()
        val body = "${kotlin.math.abs(tenths) / 10}.${kotlin.math.abs(tenths) % 10}"
        return if (tenths > 0) "+$body" else if (tenths < 0) "−$body" else "0.0"
    }
}

/**
 * Keeps suggestions calm: shown after the scene holds for 1.2 s, hidden 1.5 s after it changes,
 * quiet for 2 minutes once dismissed. Times are in milliseconds.
 */
class SuggestionTracker {
    var shown: Suggestion? = null
        private set
    private var candidate: Suggestion? = null
    private var candidateSince: Long? = null
    private var missingSince: Long? = null
    private val dismissed = mutableMapOf<String, Long>()

    fun update(latest: Suggestion?, nowMs: Long): Suggestion? {
        val usable = latest?.takeUnless { s -> dismissed[s.id]?.let { nowMs - it < QUIET_MS } == true }
        if (usable != null) {
            missingSince = null
            if (candidate?.id != usable.id) {
                candidate = usable
                candidateSince = nowMs
            }
            if (candidateSince?.let { nowMs - it >= SETTLE_MS } == true) shown = usable
        } else {
            candidate = null
            candidateSince = null
            if (shown != null) {
                val since = missingSince
                if (since == null) missingSince = nowMs
                else if (nowMs - since >= LINGER_MS) shown = null
            }
        }
        return shown
    }

    fun dismiss(id: String, nowMs: Long) {
        dismissed[id] = nowMs
        if (shown?.id == id) shown = null
        if (candidate?.id == id) { candidate = null; candidateSince = null }
    }

    companion object {
        const val SETTLE_MS = 1_200L
        const val LINGER_MS = 1_500L
        const val QUIET_MS = 120_000L
    }
}
