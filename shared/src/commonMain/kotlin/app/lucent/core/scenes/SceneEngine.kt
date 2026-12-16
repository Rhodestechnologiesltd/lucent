package app.lucent.core.scenes

import app.lucent.core.capabilities.ValueRange
import app.lucent.core.exposure.ExposureMath
import kotlin.math.abs
import kotlin.math.log2
import kotlin.math.pow

enum class SceneKind { SNOW_BEACH, ACTION, NIGHT, BACKLIT_PORTRAIT, CUSTOM }

/**
 * A scene profile: starting settings for a kind of shot. Every field is a suggestion the user
 * can override; null means "leave this control automatic".
 */
data class SceneProfile(
    /** Stable identifier ("builtin.night", or a generated id for the user's own profiles). */
    val profileId: String,
    val name: String,
    val kind: SceneKind,
    val builtIn: Boolean,
    /** Exposure compensation for automatic exposure. */
    val exposureBiasEv: Double? = null,
    /**
     * Shutter speed to hold while Lucent adjusts ISO from the light meter (shutter priority).
     * Neither iOS nor Camera2 offers shutter priority directly, so Lucent emulates it.
     */
    val shutterPrioritySeconds: Double? = null,
    /** A slower shutter to use instead when the phone is held still (tripod or braced). */
    val steadyShutterSeconds: Double? = null,
    /** Upper ISO limit for shutter priority, to cap noise. */
    val maxIso: Double? = null,
    /** Fixed white balance; null keeps auto white balance. */
    val whiteBalanceKelvin: Double? = null,
    /** Weight automatic exposure towards faces. */
    val faceDrivenExposure: Boolean = false,
    /** One or two sentences shown with the profile: what it does and how to adjust it. */
    val guidance: String = "",
)

/** Why emulated shutter priority could not reach the metered exposure. */
enum class PriorityLimit { WITHIN_RANGE, TOO_BRIGHT, TOO_DARK }

/** One step of emulated shutter priority: the exposure to send, and whether a limit was hit. */
data class PriorityStep(val iso: Double, val shutterSeconds: Double, val limit: PriorityLimit)

/** One line in "what this profile changes". */
data class SceneChange(val control: String, val value: String)

object SceneProfiles {
    const val SNOW_BEACH = "builtin.snow-beach"
    const val ACTION = "builtin.action"
    const val NIGHT = "builtin.night"
    const val BACKLIT_PORTRAIT = "builtin.backlit-portrait"

    val builtIns: List<SceneProfile> = listOf(
        SceneProfile(
            profileId = SNOW_BEACH, name = "Snow / Beach", kind = SceneKind.SNOW_BEACH, builtIn = true,
            exposureBiasEv = 2.0 / 3.0,
            guidance = "Bright scenes fool the meter into making them grey. +0.7 EV is a starting " +
                "point: raise it until snow or sand looks white, and stop when the histogram's right edge turns red.",
        ),
        SceneProfile(
            profileId = ACTION, name = "Action / Sport", kind = SceneKind.ACTION, builtIn = true,
            shutterPrioritySeconds = 1.0 / 1000, maxIso = 3200.0,
            guidance = "Holds 1/1000 s to freeze motion while ISO follows the light. In dim light ISO " +
                "climbs and the image gets noisier; use 1/500 s if movement allows.",
        ),
        SceneProfile(
            profileId = NIGHT, name = "Evening / Night", kind = SceneKind.NIGHT, builtIn = true,
            shutterPrioritySeconds = 1.0 / 15, steadyShutterSeconds = 1.0 / 2, maxIso = 3200.0,
            guidance = "Handheld: 1/15 s, ISO up to 3200. When the phone is held still (tripod or " +
                "braced), the shutter lengthens to 1/2 s for less noise. In bright light the shutter gets " +
                "faster automatically. Moving subjects will blur.",
        ),
        SceneProfile(
            profileId = BACKLIT_PORTRAIT, name = "Backlit Portrait", kind = SceneKind.BACKLIT_PORTRAIT, builtIn = true,
            exposureBiasEv = 1.0 / 3.0, faceDrivenExposure = true,
            guidance = "Exposure is weighted towards faces so they are not dark against a bright " +
                "background, plus +0.3 EV. If no face is found, tap the face to meter it. The background may clip.",
        ),
    )

    fun builtIn(profileId: String): SceneProfile? = builtIns.firstOrNull { it.profileId == profileId }
}

object SceneEngine {

    /** Smallest meter error (EV) the shutter-priority loop reacts to; avoids hunting. */
    const val DEAD_BAND_EV = 0.17

    /** Fraction of the error corrected per reading; damps oscillation at ~10 readings/s. */
    const val DAMPING = 0.6

    /** Human-readable list of what a profile sets. Empty means fully automatic. */
    fun changes(profile: SceneProfile): List<SceneChange> = buildList {
        profile.shutterPrioritySeconds?.let { seconds ->
            val steady = profile.steadyShutterSeconds?.let { " (${ExposureMath.formatShutter(it)} held still)" } ?: ""
            add(SceneChange("Shutter", "${ExposureMath.formatShutter(seconds)}$steady, ISO follows the meter"))
        }
        profile.maxIso?.let { add(SceneChange("ISO", "up to ${it.toInt()}")) }
        profile.exposureBiasEv?.let { add(SceneChange("EV", ExposureMath.formatEv(it))) }
        profile.whiteBalanceKelvin?.let { add(SceneChange("WB", "${it.toInt()}K")) }
        if (profile.faceDrivenExposure) add(SceneChange("Metering", "Faces"))
    }

    /** The shutter to hold right now, or null if the profile leaves exposure automatic. */
    fun shutterFor(profile: SceneProfile, steady: Boolean): Double? =
        if (steady) profile.steadyShutterSeconds ?: profile.shutterPrioritySeconds
        else profile.shutterPrioritySeconds

    /** Slowest shutter that stays sharp handheld at a lens (35 mm equivalent), with stabilisation:
     *  3 / focal length, e.g. 1/8 s at 24 mm, 1/33 s at 100 mm, 1/67 s at 200 mm. */
    fun handheldShutterLimit(focalLength35mm: Double?): Double? =
        focalLength35mm?.takeIf { it > 0 }?.let { 3.0 / it }

    /** The shutter a scene holds on this lens. Handheld, it is never slower than the lens can hold
     *  steady (Night at 8× uses about 1/60 s, not 1/15 s); held still, the profile's own value. */
    fun heldShutter(profile: SceneProfile, steady: Boolean, focalLength35mm: Double?): Double? {
        val base = shutterFor(profile, steady) ?: return null
        if (steady) return base
        val limit = handheldShutterLimit(focalLength35mm) ?: return base
        return minOf(base, limit)
    }

    /** How far a scene may slow its shutter when the light is too low for it, instead of going
     *  dark: Action freezes at 1/1000 s in good light and gives way down to 1/250 s indoors. */
    fun dimLightShutter(profile: SceneProfile): Double? =
        if (profile.kind == SceneKind.ACTION) 1.0 / 250 else null

    /**
     * The held shutter for the next step. When ISO is at its cap and it is still too dark, it
     * slows by one stop at a time, down to [dimLimit]. When the light comes back (ISO well under
     * the cap), it returns one stop at a time towards [preferred].
     */
    fun adaptHeld(
        held: Double,
        preferred: Double,
        dimLimit: Double?,
        step: PriorityStep,
        isoRange: ValueRange,
        maxIso: Double?,
    ): Double {
        if (dimLimit == null || dimLimit <= preferred) return preferred
        val ceiling = maxIso?.let { minOf(it, isoRange.max) } ?: isoRange.max
        return when {
            step.limit == PriorityLimit.TOO_DARK && held < dimLimit -> minOf(held * 2, dimLimit)
            held > preferred && step.iso < ceiling / 2.5 -> maxOf(held / 2, preferred)
            else -> held
        }
    }

    /**
     * Next ISO for emulated shutter priority.
     *
     * [meterOffsetEv] is how far the current exposure is from what the camera's meter wants:
     * positive = brighter than metered. Each reading corrects part of the error, within the
     * lens's ISO range and the profile's cap. Returns [currentIso] when inside the dead band.
     */
    fun nextIso(currentIso: Double, meterOffsetEv: Double, isoRange: ValueRange, maxIso: Double?): Double {
        require(currentIso > 0)
        val ceiling = maxIso?.let { minOf(it, isoRange.max) } ?: isoRange.max
        val floor = minOf(isoRange.min, ceiling)
        if (abs(meterOffsetEv) < DEAD_BAND_EV) return currentIso.coerceIn(floor, ceiling)
        val target = currentIso * 2.0.pow(-meterOffsetEv * DAMPING)
        return target.coerceIn(floor, ceiling)
    }

    /** Starting ISO when shutter priority begins, from the exposure the camera had just metered. */
    fun startingIso(meteredIso: Double, meteredShutter: Double, heldShutter: Double, isoRange: ValueRange, maxIso: Double?): Double {
        val ceiling = maxIso?.let { minOf(it, isoRange.max) } ?: isoRange.max
        val floor = minOf(isoRange.min, ceiling)
        return ExposureMath.isoForShutter(meteredIso, meteredShutter, heldShutter).coerceIn(floor, ceiling)
    }

    /** Meter error (EV) at an end stop above which a limit is reported. */
    const val LIMIT_EV = 0.5

    /**
     * Next exposure for emulated shutter priority, with a safety shift.
     *
     * The profile's [heldShutter] is the preferred (slowest) shutter. ISO moves first. When ISO
     * is already at its floor and the scene is still too bright (for example Night in daylight),
     * the shutter gets faster instead, as a camera's safety shift would. The shutter never goes
     * slower than [heldShutter], so Action keeps freezing motion; if ISO is at its cap and it is
     * still too dark, the step reports [PriorityLimit.TOO_DARK] rather than blurring the shot.
     *
     * [meterOffsetEv]: positive = brighter than metered.
     */
    fun nextExposure(
        currentIso: Double,
        currentShutter: Double,
        heldShutter: Double,
        meterOffsetEv: Double,
        isoRange: ValueRange,
        shutterRange: ValueRange,
        maxIso: Double?,
    ): PriorityStep {
        require(currentIso > 0 && currentShutter > 0 && heldShutter > 0)
        val ceiling = maxIso?.let { minOf(it, isoRange.max) } ?: isoRange.max
        val floor = minOf(isoRange.min, ceiling)
        val slowest = minOf(heldShutter, shutterRange.max)
        val fastest = minOf(shutterRange.min, slowest)
        var iso = currentIso.coerceIn(floor, ceiling)
        var shutter = currentShutter.coerceIn(fastest, slowest)
        if (abs(meterOffsetEv) < DEAD_BAND_EV) return PriorityStep(iso, shutter, PriorityLimit.WITHIN_RANGE)

        // Stops of light still wanted; positive = brighten.
        var wanted = -meterOffsetEv * DAMPING
        val limit: PriorityLimit
        if (wanted > 0) {
            // Brighten: give the shutter back first (towards the profile's speed), then raise ISO.
            if (shutter < slowest) {
                val used = minOf(log2(slowest / shutter), wanted)
                shutter = (shutter * 2.0.pow(used)).coerceAtMost(slowest)
                wanted -= used
            }
            if (wanted > 0) {
                val next = (iso * 2.0.pow(wanted)).coerceAtMost(ceiling)
                wanted -= log2(next / iso)
                iso = next
            }
            val atStop = iso >= ceiling * 0.999 && shutter >= slowest * 0.999
            limit = if (atStop && -meterOffsetEv > LIMIT_EV) PriorityLimit.TOO_DARK else PriorityLimit.WITHIN_RANGE
        } else {
            // Darken: lower ISO first, then shorten the shutter (safety shift).
            val nextIso = (iso * 2.0.pow(wanted)).coerceAtLeast(floor)
            wanted -= log2(nextIso / iso)
            iso = nextIso
            if (wanted < 0) {
                val next = (shutter * 2.0.pow(wanted)).coerceAtLeast(fastest)
                wanted -= log2(next / shutter)
                shutter = next
            }
            val atStop = iso <= floor * 1.001 && shutter <= fastest * 1.001
            limit = if (atStop && meterOffsetEv > LIMIT_EV) PriorityLimit.TOO_BRIGHT else PriorityLimit.WITHIN_RANGE
        }
        return PriorityStep(iso, shutter, limit)
    }

    /** Starting exposure for shutter priority, from what the camera had just metered. */
    fun startingExposure(
        meteredIso: Double,
        meteredShutter: Double,
        heldShutter: Double,
        isoRange: ValueRange,
        shutterRange: ValueRange,
        maxIso: Double?,
    ): PriorityStep {
        val ceiling = maxIso?.let { minOf(it, isoRange.max) } ?: isoRange.max
        val floor = minOf(isoRange.min, ceiling)
        val slowest = minOf(heldShutter, shutterRange.max)
        val fastest = minOf(shutterRange.min, slowest)
        val wantedIso = ExposureMath.isoForShutter(meteredIso, meteredShutter, slowest)
        if (wantedIso >= floor) {
            return PriorityStep(wantedIso.coerceAtMost(ceiling), slowest, PriorityLimit.WITHIN_RANGE)
        }
        // Too bright for the profile's shutter even at the lowest ISO: shorten the shutter.
        val shutter = (slowest * wantedIso / floor).coerceAtLeast(fastest)
        return PriorityStep(floor, shutter, PriorityLimit.WITHIN_RANGE)
    }

    /** A user-owned copy of any profile, to customise under a new name. */
    fun duplicate(profile: SceneProfile, newId: String, newName: String): SceneProfile =
        profile.copy(profileId = newId, name = newName, kind = SceneKind.CUSTOM, builtIn = false)
}
