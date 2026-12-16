package app.lucent.core.exposure

import app.lucent.core.capabilities.ValueRange
import kotlin.math.log2
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertTrue

class ExposureMathTest {

    private val eps = 1e-9

    @Test
    fun ev100MatchesTheDefinition() {
        assertEquals(0.0, ExposureMath.ev100(aperture = 1.0, shutterSeconds = 1.0, iso = 100.0), eps)
        // Sunny 16: f/16, 1/125 s, ISO 100.
        assertEquals(log2(16.0 * 16.0 * 125.0), ExposureMath.ev100(16.0, 1.0 / 125, 100.0), eps)
    }

    @Test
    fun doublingIsoLowersEv100ByOneStop() {
        val base = ExposureMath.ev100(1.78, 1.0 / 60, 200.0)
        val doubled = ExposureMath.ev100(1.78, 1.0 / 60, 400.0)
        assertEquals(1.0, base - doubled, eps)
    }

    @Test
    fun reciprocityKeepsExposureConstant() {
        assertEquals(400.0, ExposureMath.isoForShutter(currentIso = 100.0, currentShutter = 1.0 / 100, newShutter = 1.0 / 400), eps)
        assertEquals(1.0 / 25, ExposureMath.shutterForIso(currentIso = 400.0, currentShutter = 1.0 / 100, newIso = 100.0), eps)
        assertEquals(0.0, ExposureMath.stopsBetween(1.0 / 100, 100.0, 1.0 / 400, 400.0), eps)
        assertEquals(1.0, ExposureMath.stopsBetween(1.0 / 100, 100.0, 1.0 / 50, 100.0), eps)
    }

    @Test
    fun shutterScaleIsOrderedLongestFirst() {
        val seconds = ExposureMath.shutterStops.map { it.seconds }
        assertEquals(seconds.sortedDescending(), seconds)
        assertEquals("30\"", ExposureMath.shutterStops.first().label)
        assertEquals("1/16000", ExposureMath.shutterStops.last().label)
    }

    @Test
    fun nearestStopRespectsDeviceRange() {
        assertEquals("1/250", ExposureMath.nearestShutterStop(1.0 / 245)?.label)
        // A phone limited to 1 s still offers 1", never 2".
        val phone = ValueRange(min = 1.0 / 16000, max = 1.0)
        assertEquals("1\"", ExposureMath.nearestShutterStop(2.0, within = phone)?.label)
        assertEquals(3200.0, ExposureMath.nearestIsoStop(3000.0))
        assertEquals(50.0, ExposureMath.nearestIsoStop(25.0, within = ValueRange(50.0, 6400.0)))
    }

    @Test
    fun stepMovesByThirdStopsAndClamps() {
        val isos = ExposureMath.isoStops
        assertEquals(200.0, ExposureMath.step(isos, current = 100.0, steps = 3))
        assertEquals(25.0, ExposureMath.step(isos, current = 32.0, steps = -10))
        assertEquals(25600.0, ExposureMath.step(isos, current = 12800.0, steps = 99))
    }

    @Test
    fun shutterLabels() {
        assertEquals("1/250", ExposureMath.formatShutter(1.0 / 250))
        assertEquals("1/250", ExposureMath.formatShutter(1.0 / 251))
        assertEquals("2\"", ExposureMath.formatShutter(2.0))
        assertEquals("0.7\"", ExposureMath.formatShutter(0.7))
        assertEquals("1/3000", ExposureMath.formatShutter(1.0 / 3000))
        // iPhone 17 Pro's fastest shutter, 1.4e-5 s, reads as 1/71000 rather than 1/71429.
        assertEquals("1/71000", ExposureMath.formatShutter(1.4e-5))
        assertEquals("1/290", ExposureMath.formatShutter(1.0 / 290))
    }

    @Test
    fun evLabels() {
        assertEquals("+0.7", ExposureMath.formatEv(2.0 / 3))
        assertEquals("−1.0", ExposureMath.formatEv(-1.0))
        assertEquals("0.0", ExposureMath.formatEv(0.0))
        assertEquals("0.0", ExposureMath.formatEv(-0.04))
        assertTrue(ExposureMath.formatEv(1.25).startsWith("+1."))
    }
}
