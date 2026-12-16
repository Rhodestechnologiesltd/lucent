package app.lucent.android.logic

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** QA fixes: frame rate under manual exposure, low-storage copies, overlay throttling, decode ceiling. */
class CaptureRulesTest {

    @Test fun manualExposureKeeps60fps() {
        // 1/250 s at 60 fps: the frame must last 1/60 s, not the old fixed 1/30 s.
        assertEquals(16_666_666L, CaptureRules.frameDurationNs(4_000_000L, 60))
        assertEquals(33_333_333L, CaptureRules.frameDurationNs(4_000_000L, 30))
        assertEquals(8_333_333L, CaptureRules.frameDurationNs(1_000_000L, 120))
    }

    @Test fun longExposureLengthensTheFrame() {
        assertEquals(500_000_000L, CaptureRules.frameDurationNs(500_000_000L, 60))
    }

    @Test fun silly_fpsValuesAreClamped() {
        assertEquals(1_000_000_000L, CaptureRules.frameDurationNs(1_000L, 0))
        assertEquals(1_000_000_000L / 240, CaptureRules.frameDurationNs(1_000L, 10_000))
    }

    @Test fun copyNeedsTheFileAndTheMargin() {
        val clip = 4_000_000_000L   // a few minutes of 4K
        assertFalse(CaptureRules.copyFits(400_000_000L, clip))               // the <500 MB case
        assertFalse(CaptureRules.copyFits(clip + 100_000_000L, clip))        // fits, but no margin
        assertTrue(CaptureRules.copyFits(clip + 600_000_000L, clip))
        assertTrue(CaptureRules.copyFits(null, clip))                        // unknown never blocks saving
    }

    @Test fun overlaysRefreshTenTimesASecond() {
        var last = 0L; var drawn = 0
        for (frame in 0 until 60) {                       // one second at 60 fps
            val now = 1_000L + frame * 1000L / 60
            if (CaptureRules.overlayDue(now, last)) { drawn++; last = now }
        }
        assertTrue("drawn $drawn", drawn in 9..11)
    }

    @Test fun hugePhotosAreDecodedSmaller() {
        assertEquals(1, CaptureRules.decodeSampleSize(4000, 3000))      // 12 MP as is
        assertEquals(1, CaptureRules.decodeSampleSize(8160, 6120))      // 50 MP as is
        assertEquals(2, CaptureRules.decodeSampleSize(16320, 12240))    // 200 MP halved: 50 MP
        assertTrue(CaptureRules.PHOTO_MAX_PIXELS <= 12_000_000)
    }
}
