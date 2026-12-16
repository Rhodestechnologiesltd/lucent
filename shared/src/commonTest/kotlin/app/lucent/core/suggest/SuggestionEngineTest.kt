package app.lucent.core.suggest

import kotlin.math.abs
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNull
import kotlin.test.assertTrue

class SuggestionEngineTest {
    private fun scene(
        iso: Double = 50.0, shutter: Double = 1.0 / 1000, kelvin: Double = 5600.0, bias: Double = 0.0,
        high: Double? = 0.0, low: Double? = 0.0, dark: Double? = 0.2, hour: Int = 13,
        video: Boolean = false, front: Boolean = false, manual: Boolean = false, active: String? = null,
    ) = SceneSnapshot(iso, shutter, 1.78, kelvin, bias, high, low, dark, hour, video, front, manual, active)

    private fun near(a: Double, b: Double, tol: Double) = assertTrue(abs(a - b) < tol, "$a vs $b")

    @Test fun sceneEv() { near(scene().sceneEv, 12.63, 0.05); near(scene(bias = 1.0).sceneEv, 13.63, 0.05) }
    @Test fun daylightNeedsNothing() = assertNull(SuggestionEngine.suggest(scene()))
    @Test fun dimLightSuggestsNight() {
        val s = SuggestionEngine.suggest(scene(iso = 3200.0, shutter = 1.0 / 15, kelvin = 3000.0))
        assertEquals(SuggestionAction.SceneProfile("builtin.night"), s?.action)
        assertTrue(s!!.reason.contains("indoors"))
    }
    @Test fun dimVideo() = assertEquals(SuggestionAction.VideoPreset("video.lowlight"),
        SuggestionEngine.suggest(scene(iso = 3200.0, shutter = 1.0 / 30, video = true))?.action)
    @Test fun nightTimeThreshold() {
        assertEquals("night", SuggestionEngine.suggest(scene(iso = 250.0, shutter = 1.0 / 30, hour = 22))?.id)
        assertNull(SuggestionEngine.suggest(scene(iso = 250.0, shutter = 1.0 / 30, hour = 14)))
    }
    @Test fun backlit() = assertEquals(SuggestionAction.SceneProfile("builtin.backlit-portrait"),
        SuggestionEngine.suggest(scene(high = 0.05, dark = 0.45))?.action)
    @Test fun snow() {
        assertEquals(SuggestionAction.SceneProfile("builtin.snow-beach"),
            SuggestionEngine.suggest(scene(shutter = 1.0 / 8000, kelvin = 6200.0))?.action)
        assertNull(SuggestionEngine.suggest(scene(shutter = 1.0 / 8000, kelvin = 6200.0, front = true)))
    }
    @Test fun highlightsStepDown() {
        assertEquals(SuggestionAction.ExposureBias(-0.7), SuggestionEngine.suggest(scene(high = 0.06, dark = 0.1))?.action)
        val capped = SuggestionEngine.suggest(scene(bias = -1.8, high = 0.06, dark = 0.1))?.action as SuggestionAction.ExposureBias
        near(capped.step, -0.2, 0.001)
        assertNull(SuggestionEngine.suggest(scene(bias = -2.0, high = 0.06, dark = 0.1)))
    }
    @Test fun shadowsStepUp() = assertEquals(SuggestionAction.ExposureBias(0.7),
        SuggestionEngine.suggest(scene(high = 0.0, low = 0.15))?.action)
    @Test fun manualGetsNothing() = assertNull(SuggestionEngine.suggest(scene(iso = 3200.0, shutter = 1.0 / 15, manual = true)))
    @Test fun chosenSceneKept() {
        assertNull(SuggestionEngine.suggest(scene(iso = 3200.0, shutter = 1.0 / 15, active = "builtin.action")))
        assertEquals("highlights", SuggestionEngine.suggest(scene(high = 0.06, dark = 0.1, active = "builtin.action"))?.id)
    }
    @Test fun darkShare() { near(SceneSnapshot.darkShare(FloatArray(64) { 1f })!!, 0.25, 1e-6); assertNull(SceneSnapshot.darkShare(FloatArray(64))) }
    @Test fun format() { assertEquals("+0.7", SuggestionEngine.format(0.7)); assertEquals("−0.7", SuggestionEngine.format(-0.7)) }

    private val night = Suggestion("night", "Night", "", SuggestionAction.SceneProfile("builtin.night"))
    @Test fun trackerSettles() {
        val t = SuggestionTracker()
        assertNull(t.update(night, 0)); assertNull(t.update(night, 600)); assertEquals("night", t.update(night, 1300)?.id)
    }
    @Test fun trackerLingers() {
        val t = SuggestionTracker(); t.update(night, 0); t.update(night, 1300)
        assertEquals("night", t.update(null, 1500)?.id); assertEquals("night", t.update(null, 2500)?.id); assertNull(t.update(null, 3100))
    }
    @Test fun trackerQuiet() {
        val t = SuggestionTracker(); t.update(night, 0); t.update(night, 1300); t.dismiss("night", 2000)
        assertNull(t.update(night, 10_000)); assertNull(t.update(night, 100_000))
        t.update(night, 125_000); assertEquals("night", t.update(night, 127_000)?.id)
    }
}
