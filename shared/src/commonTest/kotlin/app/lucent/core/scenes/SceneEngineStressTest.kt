package app.lucent.core.scenes

import app.lucent.core.capabilities.ValueRange
import kotlin.math.abs
import kotlin.math.log2
import kotlin.random.Random
import kotlin.test.Test
import kotlin.test.assertTrue

/**
 * QA Phase C: the shutter-priority loop must settle and must not "hunt" (keep stepping up and down)
 * when the meter is noisy or the camera answers a few frames late.
 *
 * The loop is simulated the way CameraViewModel runs it: every step sends an exposure, then meters.
 * The meter reads (exposure EV - scene EV) + noise, from the exposure sent [latency] steps earlier.
 */
class SceneEngineStressTest {

    private val iso = ValueRange(50.0, 12800.0)
    private val shutter = ValueRange(1.0 / 8000, 1.0 / 2)
    private val held = 1.0 / 50

    private class Run(val settledAt: Int?, val reversalsAfterSettle: Int, val finalErrorEv: Double)

    private fun simulate(sceneEv: Double, noiseEv: Double, latency: Int, steps: Int = 80, seed: Int = 7): Run {
        val random = Random(seed)
        // Start one and a half stops off, as after a lens switch.
        var step = SceneEngine.startingExposure(100.0, held * 2.8, held, iso, shutter, null)
        val history = ArrayDeque<Double>()
        var settledAt: Int? = null
        var lastDirection = 0
        var reversals = 0
        var previousEv = log2(step.iso * step.shutterSeconds)
        for (i in 0 until steps) {
            val ev = log2(step.iso * step.shutterSeconds)
            history.addLast(ev)
            val seen = if (history.size > latency) history.removeFirst() else history.first()
            val offset = (seen - sceneEv) + (random.nextDouble() * 2 - 1) * noiseEv
            step = SceneEngine.nextExposure(step.iso, step.shutterSeconds, held, offset, iso, shutter, null)
            val newEv = log2(step.iso * step.shutterSeconds)
            val change = newEv - previousEv
            previousEv = newEv
            if (settledAt == null && abs(newEv - sceneEv) < 0.34) settledAt = i
            if (settledAt != null && abs(change) > 1e-9) {
                val direction = if (change > 0) 1 else -1
                if (lastDirection != 0 && direction != lastDirection) reversals++
                lastDirection = direction
            }
        }
        return Run(settledAt, reversals, abs(previousEv - sceneEv))
    }

    @Test
    fun settlesQuicklyWithACleanMeter() {
        val run = simulate(sceneEv = log2(400 * held), noiseEv = 0.0, latency = 0)
        assertTrue(run.settledAt != null && run.settledAt!! <= 6, "settled at ${run.settledAt}")
        assertTrue(run.finalErrorEv < SceneEngine.DEAD_BAND_EV)
        assertTrue(run.reversalsAfterSettle == 0, "reversals ${run.reversalsAfterSettle}")
    }

    @Test
    fun meterNoiseInsideTheDeadBandCausesNoHunting() {
        val run = simulate(sceneEv = log2(800 * held), noiseEv = 0.08, latency = 0)
        assertTrue(run.settledAt != null)
        assertTrue(run.reversalsAfterSettle <= 1, "reversals ${run.reversalsAfterSettle}")
    }

    @Test
    fun oneFrameOfLatencyStaysStable() {
        // Camera2 typically applies new settings 2-4 frames later; at a 400 ms loop that is under one step.
        val run = simulate(sceneEv = log2(1600 * held), noiseEv = 0.05, latency = 1)
        assertTrue(run.settledAt != null, "never settled")
        assertTrue(run.finalErrorEv < 0.34, "final error ${run.finalErrorEv}")
        assertTrue(run.reversalsAfterSettle <= 3, "reversals ${run.reversalsAfterSettle}")
    }

    @Test
    fun flickeringLightIsReportedHonestly() {
        // Hostile case: ±0.3 EV flicker (mains lighting under a fast shutter) is larger than the dead band.
        // The loop must stay bounded (no runaway), even though it will move a little.
        val sceneEv = log2(800 * held)
        val run = simulate(sceneEv = sceneEv, noiseEv = 0.3, latency = 1, steps = 200)
        assertTrue(run.finalErrorEv < 0.6, "drifted ${run.finalErrorEv} EV")
    }

    @Test
    fun limitsAreReportedInsteadOfOscillating() {
        // Far too dark for ISO 12800 at 1/50: the loop must pin at the ceiling and say so.
        var step = SceneEngine.startingExposure(12800.0, 1.0 / 4, held, iso, shutter, null)
        repeat(20) { step = SceneEngine.nextExposure(step.iso, step.shutterSeconds, held, -3.0, iso, shutter, null) }
        assertTrue(step.iso == iso.max && step.limit == PriorityLimit.TOO_DARK)
    }
}

/** Review fixes, December 2026: handheld limits per lens and Action's dim-light fallback. */
class SceneEngineHandheldTest {
    private val iso = ValueRange(50.0, 12800.0)
    private val night = SceneProfiles.builtIn(SceneProfiles.NIGHT)!!
    private val action = SceneProfiles.builtIn(SceneProfiles.ACTION)!!

    @Test
    fun nightIsFasterOnLongLenses() {
        assertTrue(SceneEngine.heldShutter(night, false, 24.0) == 1.0 / 15)               // 1×: profile value
        assertTrue(abs(SceneEngine.heldShutter(night, false, 100.0)!! - 0.03) < 1e-9)     // 4×: 1/33 s
        assertTrue(abs(SceneEngine.heldShutter(night, false, 200.0)!! - 0.015) < 1e-9)    // 8×: 1/67 s
        assertTrue(SceneEngine.heldShutter(night, true, 200.0) == 0.5)                     // on a tripod: 1/2 s
        assertTrue(SceneEngine.heldShutter(action, false, 200.0) == 1.0 / 1000)            // already fast
    }

    @Test
    fun actionSlowsInDimLightAndComesBack() {
        val dim = SceneEngine.dimLightShutter(action)!!
        val dark = PriorityStep(3200.0, 1.0 / 1000, PriorityLimit.TOO_DARK)
        var held = 1.0 / 1000
        repeat(5) { held = SceneEngine.adaptHeld(held, 1.0 / 1000, dim, dark, iso, 3200.0) }
        assertTrue(held == dim, "slowed to $held")                                            // 1/500, 1/250, then stays
        val bright = PriorityStep(400.0, dim, PriorityLimit.WITHIN_RANGE)
        repeat(5) { held = SceneEngine.adaptHeld(held, 1.0 / 1000, dim, bright, iso, 3200.0) }
        assertTrue(held == 1.0 / 1000, "restored to $held")
    }

    @Test
    fun otherScenesNeverSlow() {
        assertTrue(SceneEngine.dimLightShutter(night) == null)
        val dark = PriorityStep(3200.0, 1.0 / 15, PriorityLimit.TOO_DARK)
        assertTrue(SceneEngine.adaptHeld(1.0 / 15, 1.0 / 15, null, dark, iso, 3200.0) == 1.0 / 15)
    }
}
