package app.lucent.core.exposure

import app.lucent.core.capabilities.ValueRange
import kotlin.math.abs
import kotlin.math.ln
import kotlin.math.log2
import kotlin.math.roundToLong

/** A shutter speed on the standard third-stop scale, with the label photographers expect. */
data class ShutterStop(val seconds: Double, val label: String)

/**
 * Pure exposure arithmetic shared by both apps. No platform types, no side effects.
 */
object ExposureMath {

    /** Standard third-stop shutter speeds from 30 s to 1/16000 s, longest first. */
    val shutterStops: List<ShutterStop> = buildList {
        listOf(30.0, 25.0, 20.0, 15.0, 13.0, 10.0, 8.0, 6.0, 5.0, 4.0, 3.2, 2.5, 2.0, 1.6, 1.3, 1.0, 0.8, 0.6, 0.5, 0.4, 0.3)
            .forEach { add(ShutterStop(it, secondsLabel(it))) }
        listOf(
            4, 5, 6, 8, 10, 13, 15, 20, 25, 30, 40, 50, 60, 80, 100, 125, 160, 200, 250, 320, 400, 500,
            640, 800, 1000, 1250, 1600, 2000, 2500, 3200, 4000, 5000, 6400, 8000, 10000, 12800, 16000,
        ).forEach { add(ShutterStop(1.0 / it, "1/$it")) }
    }

    /** Standard third-stop ISO values. */
    val isoStops: List<Double> = listOf(
        25.0, 32.0, 40.0, 50.0, 64.0, 80.0, 100.0, 125.0, 160.0, 200.0, 250.0, 320.0, 400.0, 500.0,
        640.0, 800.0, 1000.0, 1250.0, 1600.0, 2000.0, 2500.0, 3200.0, 4000.0, 5000.0, 6400.0,
        8000.0, 10000.0, 12800.0, 16000.0, 20000.0, 25600.0,
    )

    /**
     * Exposure value normalised to ISO 100: EV100 = log2(N² / t) − log2(ISO / 100).
     * Phones have a fixed aperture, so N is the lens's f-number.
     */
    fun ev100(aperture: Double, shutterSeconds: Double, iso: Double): Double {
        require(aperture > 0 && shutterSeconds > 0 && iso > 0) { "aperture, shutter and ISO must be positive" }
        return log2(aperture * aperture / shutterSeconds) - log2(iso / 100.0)
    }

    /** ISO that keeps the same exposure when the shutter changes (aperture is fixed on phones). */
    fun isoForShutter(currentIso: Double, currentShutter: Double, newShutter: Double): Double {
        require(currentIso > 0 && currentShutter > 0 && newShutter > 0)
        return currentIso * currentShutter / newShutter
    }

    /** Shutter time that keeps the same exposure when ISO changes. */
    fun shutterForIso(currentIso: Double, currentShutter: Double, newIso: Double): Double {
        require(currentIso > 0 && currentShutter > 0 && newIso > 0)
        return currentShutter * currentIso / newIso
    }

    /** Difference in stops between two exposures; positive means [to] is brighter. */
    fun stopsBetween(fromShutter: Double, fromIso: Double, toShutter: Double, toIso: Double): Double =
        log2((toShutter * toIso) / (fromShutter * fromIso))

    /** Shutter stops the device can actually use. */
    fun shutterStopsWithin(range: ValueRange?): List<ShutterStop> =
        if (range == null) shutterStops else shutterStops.filter { it.seconds in range }

    /** ISO stops the device can actually use. */
    fun isoStopsWithin(range: ValueRange?): List<Double> =
        if (range == null) isoStops else isoStops.filter { it in range }

    /** Closest standard shutter stop in log space (a third of a stop is a ratio, not a difference). */
    fun nearestShutterStop(seconds: Double, within: ValueRange? = null): ShutterStop? {
        require(seconds > 0)
        return shutterStopsWithin(within).minByOrNull { abs(ln(it.seconds / seconds)) }
    }

    fun nearestIsoStop(iso: Double, within: ValueRange? = null): Double? {
        require(iso > 0)
        return isoStopsWithin(within).minByOrNull { abs(ln(it / iso)) }
    }

    /**
     * Moves [steps] third-stops along [stops] (ordered list), starting from the stop nearest
     * [current]. Clamps at the ends. Used by the Quick Dial.
     */
    fun step(stops: List<Double>, current: Double, steps: Int): Double? {
        if (stops.isEmpty()) return null
        require(current > 0)
        val start = stops.indices.minBy { abs(ln(stops[it] / current)) }
        return stops[(start + steps).coerceIn(0, stops.lastIndex)]
    }

    /**
     * Label for any shutter time. A value within 1 % of a standard stop takes that stop's label;
     * otherwise long times show seconds and short times show 1/x.
     */
    fun formatShutter(seconds: Double): String {
        require(seconds > 0)
        shutterStops.firstOrNull { abs(it.seconds / seconds - 1.0) <= 0.01 }?.let { return it.label }
        if (seconds >= 0.3) return secondsLabel(seconds)
        return "1/${twoSignificantDigits(1.0 / seconds)}"
    }

    /** "+0.7", "−1.0", "0.0". Uses a true minus sign for typographic alignment. */
    fun formatEv(ev: Double): String {
        val tenths = (abs(ev) * 10).roundToLong()
        val body = "${tenths / 10}.${tenths % 10}"
        return when {
            tenths == 0L -> "0.0"
            ev > 0 -> "+$body"
            else -> "−$body"
        }
    }

    /** 71428.6 -> 71000, 3000 -> 3000, 245 -> 250: readable without pretending to more precision. */
    private fun twoSignificantDigits(value: Double): Long {
        var unit = 1L
        while (value / unit >= 100) unit *= 10
        return (value / unit).roundToLong() * unit
    }

    private fun secondsLabel(seconds: Double): String {
        val tenths = (seconds * 10).roundToLong()
        val text = if (tenths % 10 == 0L) "${tenths / 10}" else "${tenths / 10}.${tenths % 10}"
        return "$text\""
    }
}
