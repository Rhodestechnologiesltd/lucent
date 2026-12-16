package app.lucent.core.video

import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertTrue

class VideoRulesTest {

    /** Roughly the iPhone 17 Pro main lens. */
    private val mainLens = VideoCapabilities(
        modes = listOf(
            VideoMode(2160, 24), VideoMode(2160, 25), VideoMode(2160, 30), VideoMode(2160, 60),
            VideoMode(1080, 24), VideoMode(1080, 25), VideoMode(1080, 30), VideoMode(1080, 60), VideoMode(1080, 120),
        ),
        stabilization = listOf("off", "standard", "cinematic"),
        codecs = listOf("hevc", "h264"),
    )

    private val limitedLens = VideoCapabilities(
        modes = listOf(VideoMode(1080, 30), VideoMode(1080, 60)),
        stabilization = listOf("off", "standard"),
        codecs = listOf("h264"),
    )

    @Test
    fun supportedRequestIsKeptUnchanged() {
        val result = VideoRules.resolve(VideoChoice(2160, 30, "cinematic", "hevc"), mainLens)
        assertEquals(VideoChoice(2160, 30, "cinematic", "hevc"), result.applied)
        assertTrue(result.adjustments.isEmpty())
    }

    @Test
    fun everyChangeIsReportedWithAReason() {
        val result = VideoRules.resolve(VideoChoice(2160, 24, "cinematic", "hevc"), limitedLens)
        assertEquals(VideoChoice(1080, 30, "standard", "h264"), result.applied)
        assertEquals(listOf("Resolution", "Frame rate", "Stabilisation", "Codec"), result.adjustments.map { it.setting })
        assertTrue(result.adjustments.all { it.reason.isNotBlank() })
    }

    @Test
    fun frameRateFallsBackToTheNearestPreferringLower() {
        // 120 fps is not offered in 4K: closest is 60.
        val result = VideoRules.resolve(VideoChoice(2160, 120, "standard", "hevc"), mainLens)
        assertEquals(60, result.applied.fps)
        assertEquals("120 fps", result.adjustments.single().requested)
    }

    @Test
    fun shutterAngleRoundTrips() {
        assertEquals(180.0, VideoRules.shutterAngle(1.0 / 48, 24), 1e-9)
        assertEquals(1.0 / 60, VideoRules.shutterForAngle(180.0, 30), 1e-12)
        assertEquals("180°", VideoRules.formatAngle(180.0))
        assertEquals("172.8°", VideoRules.formatAngle(VideoRules.shutterAngle(1.0 / 50, 24)))
    }

    @Test
    fun shutterCannotBeLongerThanOneFrame() {
        assertEquals(1.0 / 30, VideoRules.longestShutter(30, 1.0), 1e-12)
        assertEquals(1.0 / 200, VideoRules.longestShutter(30, 1.0 / 200), 1e-12)
    }

    @Test
    fun storageEstimateKeepsAReserve() {
        val perMinute = VideoRules.estimatedMegabytesPerMinute(2160, 30, "hevc")
        assertEquals(170.0, perMinute)
        assertEquals(0, VideoRules.minutesLeft(400_000_000, perMinute))
        assertEquals(11, VideoRules.minutesLeft(2_500_000_000, perMinute))
    }

    @Test
    fun presetsOnlyUseWhatTheLensOffers() {
        val current = VideoChoice(2160, 30, "standard", "hevc")
        val handheld = VideoPresets.choiceFor(VideoPresets.handheld, current, limitedLens)
        assertEquals("standard", handheld.applied.stabilization)
        val night = VideoPresets.choiceFor(VideoPresets.lowLight, VideoChoice(1080, 60, "off", "h264"), limitedLens)
        // 24 and 25 are not offered: 30 is the preset's next choice.
        assertEquals(30, night.applied.fps)
    }

    @Test
    fun exposureOnlyScenesKeepTheRecordingSettings() {
        val current = VideoChoice(2160, 24, "cinematic", "hevc")
        for (preset in listOf(VideoPresets.snowBeach, VideoPresets.sun, VideoPresets.backlit)) {
            assertEquals(current, VideoPresets.choiceFor(preset, current, mainLens).applied, preset.name)
        }
    }

    @Test
    fun sportsUses60fpsWithA180DegreeShutter() {
        val sports = VideoPresets.choiceFor(VideoPresets.sports, VideoChoice(2160, 24, "cinematic", "hevc"), mainLens)
        assertEquals(60, sports.applied.fps)
        assertEquals(1.0 / 120, VideoRules.shutterForAngle(VideoPresets.sports.shutterAngle!!, 60), 1e-12)
    }

    @Test
    fun everyPresetExplainsItself() {
        assertTrue(VideoPresets.all.all { it.guidance.length > 40 })
        assertEquals(VideoPresets.all.size, VideoPresets.all.map { it.presetId }.toSet().size)
    }

    @Test
    fun recordingLifecycle() {
        var phase = RecordingPhase.IDLE
        phase = RecordingMachine.next(phase, RecordingEvent.START_REQUESTED)
        assertEquals(RecordingPhase.STARTING, phase)
        assertFalse(RecordingMachine.canChangeSettings(phase))
        phase = RecordingMachine.next(phase, RecordingEvent.STARTED)
        assertEquals(RecordingPhase.RECORDING, phase)
        phase = RecordingMachine.next(phase, RecordingEvent.STOP_REQUESTED)
        assertEquals(RecordingPhase.STOPPING, phase)
        phase = RecordingMachine.next(phase, RecordingEvent.FINISHED_WITH_FILE)
        assertEquals(RecordingPhase.SAVING, phase)
        phase = RecordingMachine.next(phase, RecordingEvent.SAVED)
        assertEquals(RecordingPhase.IDLE, phase)
    }

    @Test
    fun recorderCanFinishByItselfAndStrayEventsAreIgnored() {
        // A phone call ends the recording without a stop request.
        assertEquals(RecordingPhase.SAVING, RecordingMachine.next(RecordingPhase.RECORDING, RecordingEvent.FINISHED_WITH_FILE))
        assertEquals(RecordingPhase.IDLE, RecordingMachine.next(RecordingPhase.RECORDING, RecordingEvent.FAILED))
        // Double taps do nothing harmful.
        assertEquals(RecordingPhase.RECORDING, RecordingMachine.next(RecordingPhase.RECORDING, RecordingEvent.START_REQUESTED))
        assertEquals(RecordingPhase.IDLE, RecordingMachine.next(RecordingPhase.IDLE, RecordingEvent.STOP_REQUESTED))
    }

    // --- Errors and edge cases (added in review) ---

    @Test
    fun noVideoModesIsReportedNotThrown() {
        val none = VideoCapabilities(modes = emptyList(), stabilization = listOf("off"), codecs = emptyList())
        val requested = VideoChoice(2160, 30, "standard", "hevc")
        val result = VideoRules.resolve(requested, none)
        assertEquals(requested, result.applied)
        assertEquals("Video", result.adjustments.single().setting)
        // Presets go through the same path and must not throw either.
        VideoPresets.all.forEach { VideoPresets.choiceFor(it, requested, none) }
    }

    @Test
    fun missingCodecListKeepsTheRequestedCodec() {
        val noCodecs = mainLens.copy(codecs = emptyList())
        val result = VideoRules.resolve(VideoChoice(1080, 30, "standard", "hevc"), noCodecs)
        assertEquals("hevc", result.applied.codec)
        assertTrue(result.adjustments.isEmpty())
    }

    @Test
    fun resolutionFallsBackToTheNextSmallerSize() {
        val only720And1080 = VideoCapabilities(
            modes = listOf(VideoMode(720, 30), VideoMode(1080, 30)),
            stabilization = listOf("off"), codecs = listOf("h264"))
        assertEquals(1080, VideoRules.resolve(VideoChoice(2160, 30, "off", "h264"), only720And1080).applied.height)
    }

    @Test
    fun shutterAngleAtHighFrameRates() {
        assertEquals(1.0 / 240, VideoRules.shutterForAngle(180.0, 120), 1e-12)
        assertEquals(360.0, VideoRules.shutterAngle(1.0 / 30, 30), 1e-9)
        assertEquals("90°", VideoRules.formatAngle(VideoRules.shutterAngle(1.0 / 120, 30)))
    }

    @Test
    fun storageEstimateHandlesNoSpaceAndBadInput() {
        assertEquals(0, VideoRules.minutesLeft(0, 170.0))
        assertEquals(0, VideoRules.minutesLeft(-1, 170.0))
        assertEquals(0, VideoRules.minutesLeft(10_000_000_000, 0.0))
        // H.264 is estimated at twice HEVC, 60 fps at twice 30 fps.
        assertEquals(680.0, VideoRules.estimatedMegabytesPerMinute(2160, 60, "h264"))
    }

    @Test
    fun stopDuringStartingIsHonouredAndLateStartIsIgnored() {
        var phase = RecordingMachine.next(RecordingPhase.IDLE, RecordingEvent.START_REQUESTED)
        phase = RecordingMachine.next(phase, RecordingEvent.STOP_REQUESTED)
        assertEquals(RecordingPhase.STOPPING, phase)
        // The recorder confirms the start after the stop was asked for: stay stopping.
        assertEquals(RecordingPhase.STOPPING, RecordingMachine.next(phase, RecordingEvent.STARTED))
        assertEquals(RecordingPhase.SAVING, RecordingMachine.next(phase, RecordingEvent.FINISHED_WITH_FILE))
    }

    @Test
    fun failuresAlwaysReturnToIdleAndUnlockSettings() {
        for (phase in RecordingPhase.entries) {
            val after = RecordingMachine.next(phase, RecordingEvent.FAILED)
            assertEquals(RecordingPhase.IDLE, after)
            assertTrue(RecordingMachine.canChangeSettings(after))
        }
        assertEquals(RecordingPhase.IDLE, RecordingMachine.next(RecordingPhase.STARTING, RecordingEvent.FINISHED_EMPTY))
    }

    @Test
    fun savingIsNotInterruptedByAStrayFinish() {
        assertEquals(RecordingPhase.SAVING, RecordingMachine.next(RecordingPhase.SAVING, RecordingEvent.FINISHED_WITH_FILE))
        assertEquals(RecordingPhase.SAVING, RecordingMachine.next(RecordingPhase.SAVING, RecordingEvent.START_REQUESTED))
        assertFalse(RecordingMachine.canChangeSettings(RecordingPhase.SAVING))
    }

    // --- HDR, Apple Log and ProRes ---

    /** Like the 17 Pro main lens: HDR and Log at 4K 24–60, ProRes available for this format. */
    private val proLens = VideoCapabilities(
        modes = listOf(
            VideoMode(2160, 30, listOf("sdr", "hlg", "log")),
            VideoMode(2160, 60, listOf("sdr", "hlg", "log")),
            VideoMode(1080, 120, listOf("sdr")),
        ),
        stabilization = listOf("off", "standard", "cinematic"),
        codecs = listOf("prores", "hevc", "h264"),
    )

    @Test
    fun hdrIsKeptWhereTheModeSupportsIt() {
        val result = VideoRules.resolve(VideoChoice(2160, 30, "standard", "hevc", "hlg"), proLens)
        assertEquals("hlg", result.applied.range)
        assertTrue(result.adjustments.isEmpty())
    }

    @Test
    fun hdrFallsBackToSdrWhereTheModeLacksIt() {
        val result = VideoRules.resolve(VideoChoice(1080, 120, "standard", "hevc", "hlg"), proLens)
        assertEquals("sdr", result.applied.range)
        assertEquals("Dynamic range", result.adjustments.single().setting)
    }

    @Test
    fun hdrIsNeverRecordedInH264() {
        val result = VideoRules.resolve(VideoChoice(2160, 30, "standard", "h264", "hlg"), proLens)
        assertEquals("hevc", result.applied.codec)
        assertEquals("hlg", result.applied.range)
        assertTrue(result.adjustments.single().reason.contains("H.264"))
    }

    @Test
    fun appleLogUsesProResOrFallsBackToSdr() {
        val withProRes = VideoRules.resolve(VideoChoice(2160, 30, "standard", "hevc", "log"), proLens)
        assertEquals("prores", withProRes.applied.codec)
        assertEquals("log", withProRes.applied.range)

        val noProRes = proLens.copy(codecs = listOf("hevc", "h264"))
        val without = VideoRules.resolve(VideoChoice(2160, 30, "standard", "hevc", "log"), noProRes)
        assertEquals("sdr", without.applied.range)
        assertEquals("hevc", without.applied.codec)
        assertTrue(without.adjustments.single().reason.contains("ProRes"))
    }

    @Test
    fun unavailableCodecNeverFallsBackToProRes() {
        val proResFirst = proLens.copy(codecs = listOf("prores", "h264"))
        val result = VideoRules.resolve(VideoChoice(2160, 30, "standard", "hevc"), proResFirst)
        assertEquals("h264", result.applied.codec)
    }

    @Test
    fun proResSizeEstimates() {
        assertEquals(6000.0, VideoRules.estimatedMegabytesPerMinute(2160, 30, "prores"))
        assertEquals(3400.0, VideoRules.estimatedMegabytesPerMinute(1080, 60, "prores"))
        assertEquals("ProRes 422 HQ", VideoRules.codecLabel("prores"))
        assertEquals("Apple Log", VideoRules.rangeLabel("log"))
    }

    @Test
    fun presetsKeepTheChosenDynamicRange() {
        val current = VideoChoice(2160, 30, "standard", "hevc", "hlg")
        assertEquals("hlg", VideoPresets.choiceFor(VideoPresets.handheld, current, proLens).applied.range)
    }
}
