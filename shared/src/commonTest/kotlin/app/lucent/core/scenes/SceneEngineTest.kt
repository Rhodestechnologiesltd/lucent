package app.lucent.core.scenes

import app.lucent.core.capabilities.ValueRange
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNull
import kotlin.test.assertTrue

class SceneEngineTest {

    private val mainLensIso = ValueRange(54.0, 12096.0)   // iPhone 17 Pro main lens

    @Test
    fun builtInsAreDistinctAndExplained() {
        val ids = SceneProfiles.builtIns.map { it.profileId }
        assertEquals(4, ids.size)
        assertEquals(ids.size, ids.toSet().size)
        assertTrue(SceneProfiles.builtIns.all { it.builtIn && it.guidance.isNotBlank() })
    }

    @Test
    fun changesListEverythingAProfileSets() {
        val action = SceneProfiles.builtIn(SceneProfiles.ACTION)!!
        val labels = SceneEngine.changes(action).map { it.control }
        assertEquals(listOf("Shutter", "ISO"), labels)
        assertTrue(SceneEngine.changes(action).first().value.startsWith("1/1000"))

        val portrait = SceneProfiles.builtIn(SceneProfiles.BACKLIT_PORTRAIT)!!
        assertEquals(listOf("EV", "Metering"), SceneEngine.changes(portrait).map { it.control })

        val empty = SceneProfile(profileId = "x", name = "x", kind = SceneKind.CUSTOM, builtIn = false)
        assertTrue(SceneEngine.changes(empty).isEmpty())
    }

    @Test
    fun nightUsesSlowerShutterOnlyWhenSteady() {
        val night = SceneProfiles.builtIn(SceneProfiles.NIGHT)!!
        assertEquals(1.0 / 15, SceneEngine.shutterFor(night, steady = false))
        assertEquals(1.0 / 2, SceneEngine.shutterFor(night, steady = true))
        val snow = SceneProfiles.builtIn(SceneProfiles.SNOW_BEACH)!!
        assertNull(SceneEngine.shutterFor(snow, steady = true))
    }

    @Test
    fun isoLoopCorrectsTowardsTheMeterAndIgnoresSmallErrors() {
        // Within the dead band: no change.
        assertEquals(400.0, SceneEngine.nextIso(400.0, 0.1, mainLensIso, null))
        // One stop too dark: ISO rises, but only part of the way (damped).
        val up = SceneEngine.nextIso(400.0, -1.0, mainLensIso, null)
        assertTrue(up > 400.0 && up < 800.0, "was $up")
        // One stop too bright: ISO falls.
        val down = SceneEngine.nextIso(400.0, 1.0, mainLensIso, null)
        assertTrue(down < 400.0 && down > 200.0, "was $down")
    }

    @Test
    fun isoLoopRespectsLensRangeAndProfileCap() {
        assertEquals(3200.0, SceneEngine.nextIso(3000.0, -3.0, mainLensIso, maxIso = 3200.0))
        assertEquals(54.0, SceneEngine.nextIso(60.0, 4.0, mainLensIso, null))
        assertEquals(12096.0, SceneEngine.nextIso(10000.0, -5.0, mainLensIso, null))
    }

    @Test
    fun startingIsoKeepsTheMeteredExposure() {
        // Metered 1/100 at ISO 100; holding 1/400 needs ISO 400.
        assertEquals(400.0, SceneEngine.startingIso(100.0, 1.0 / 100, 1.0 / 400, mainLensIso, null), 1e-9)
        // ...but never above the profile's cap.
        assertEquals(3200.0, SceneEngine.startingIso(800.0, 1.0 / 60, 1.0 / 1000, mainLensIso, 3200.0))
    }

    @Test
    fun duplicateIsUserOwned() {
        val copy = SceneEngine.duplicate(SceneProfiles.builtIn(SceneProfiles.NIGHT)!!, "user.1", "My Night")
        assertFalse(copy.builtIn)
        assertEquals(SceneKind.CUSTOM, copy.kind)
        assertEquals("My Night", copy.name)
        assertEquals(1.0 / 15, copy.shutterPrioritySeconds)
    }

    private val shutterRange = ValueRange(1.0 / 40000, 1.0)

    @Test
    fun nightInDaylightShortensTheShutterOnceIsoIsAtItsFloor() {
        // The reported case: Night at 1/15, ISO already 54, still +1.7 EV too bright.
        val step = SceneEngine.nextExposure(54.0, 1.0 / 15, 1.0 / 15, 1.7, mainLensIso, shutterRange, 3200.0)
        assertEquals(54.0, step.iso)
        assertTrue(step.shutterSeconds < 1.0 / 15 / 1.9, "shutter should get about one stop faster")
        assertEquals(PriorityLimit.WITHIN_RANGE, step.limit)
    }

    @Test
    fun shutterReturnsToTheProfileSpeedBeforeIsoRises() {
        val step = SceneEngine.nextExposure(54.0, 1.0 / 120, 1.0 / 15, -1.0, mainLensIso, shutterRange, 3200.0)
        assertEquals(54.0, step.iso)
        assertTrue(step.shutterSeconds > 1.0 / 120 && step.shutterSeconds <= 1.0 / 15)
    }

    @Test
    fun actionNeverSlowsBelowItsShutterAndReportsTooDark() {
        val step = SceneEngine.nextExposure(3200.0, 1.0 / 1000, 1.0 / 1000, -2.0, mainLensIso, shutterRange, 3200.0)
        assertEquals(1.0 / 1000, step.shutterSeconds)
        assertEquals(3200.0, step.iso)
        assertEquals(PriorityLimit.TOO_DARK, step.limit)
    }

    @Test
    fun startingExposureShortensTheShutterInBrightLight() {
        // Metered ISO 54 at 1/500 s; Night wants 1/15 s, which would need ISO ~1.6.
        val step = SceneEngine.startingExposure(54.0, 1.0 / 500, 1.0 / 15, mainLensIso, shutterRange, 3200.0)
        assertEquals(54.0, step.iso)
        assertEquals(1.0 / 500, step.shutterSeconds, 1e-6)
    }
}
