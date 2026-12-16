package app.lucent.android.logic

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class LogicTest {

    private fun gray(v: Int) = (0xFF shl 24) or (v shl 16) or (v shl 8) or v

    @Test fun identityRecipeLeavesPixelsAlone() {
        val px = intArrayOf(gray(10), gray(128), gray(250), 0xFF336699.toInt())
        val copy = px.copyOf()
        ToneProcessor(EditRecipe(), null, AutoLevels.NONE).process(px)
        assertTrue(px.contentEquals(copy))
    }

    @Test fun exposureBrightensAndKeepsAlpha() {
        val px = intArrayOf(gray(100))
        ToneProcessor(EditRecipe(exposure = 1.0), null, AutoLevels.NONE).process(px)
        val v = px[0] and 0xFF
        assertTrue("got $v", v in 125..140)              // one stop ≈ ×1.37 in display tone
        assertEquals(0xFF, (px[0] ushr 24))
    }

    @Test fun saturationMinusOneIsGrey() {
        val px = intArrayOf(0xFFFF0000.toInt())
        ToneProcessor(EditRecipe(saturation = -1.0), null, AutoLevels.NONE).process(px)
        val r = (px[0] shr 16) and 0xFF; val g = (px[0] shr 8) and 0xFF; val b = px[0] and 0xFF
        assertEquals(r, g); assertEquals(g, b)
    }

    @Test fun warmthPositiveIsWarmer() {
        val px = intArrayOf(gray(128))
        ToneProcessor(EditRecipe(warmth = 1.0), null, AutoLevels.NONE).process(px)
        assertTrue(((px[0] shr 16) and 0xFF) > (px[0] and 0xFF))
    }

    @Test fun identityLutChangesNothing() {
        val n = 2
        val data = FloatArray(n * n * n * 3)
        for (b in 0 until n) for (g in 0 until n) for (r in 0 until n) {
            val i = ((b * n + g) * n + r) * 3
            data[i] = r.toFloat(); data[i + 1] = g.toFloat(); data[i + 2] = b.toFloat()
        }
        val lut = app.lucent.core.looks.CubeLut(null, n, data)
        val px = intArrayOf(0xFF4080C0.toInt())
        ToneProcessor(EditRecipe(lookId = "id"), lut, AutoLevels.NONE).process(px)
        assertEquals(0xFF4080C0.toInt(), px[0])
    }

    @Test fun autoLevelsStretch() {
        val hist = IntArray(256); for (i in 60..180) hist[i] = 100
        val levels = AutoLevels.from(hist)
        assertTrue(levels.black > 0.05 && levels.white < 0.9)
        assertEquals(AutoLevels.NONE, AutoLevels.from(IntArray(256)))
    }

    @Test fun geometry() {
        assertEquals(1.216, EditGeometry.straightenScale(400.0, 300.0, 10.0), 0.005)
        val sq = EditGeometry.centredCrop(1.0, 3.0, 4.0)
        assertEquals(0.75, sq.height, 1e-9); assertEquals(0.125, sq.y, 1e-9)
        assertEquals(NormRect.FULL, EditGeometry.centredCrop(null, 3.0, 4.0))
        val r = EditGeometry.pixelRect(NormRect(0.0, 0.0, 0.5, 0.5), 400, 300)
        assertTrue(r.contentEquals(intArrayOf(0, 0, 200, 150)))
        assertEquals(300 to 400, EditGeometry.turnedSize(400, 300, 1))
        val c = EditGeometry.clamp(NormRect(0.95, -0.2, 0.01, 0.5))
        assertTrue(c.width >= 0.08 && c.right <= 1.0 && c.y >= 0.0)
    }

    @Test fun watermarkLayout() {
        val l = WatermarkLayout.forPicture(4000, 3000)   // 12 MP landscape, diagonal 5000
        assertEquals(400, l.markHeight)
        assertEquals(36.87, l.angleDegrees, 0.01)          // along the diagonal
        assertEquals(2000f to 1500f, l.center(4000, 3000))
        val portrait = WatermarkLayout.forPicture(3000, 4000)
        assertEquals(53.13, portrait.angleDegrees, 0.01)
    }

    @Test fun billingDisclosure() {
        val trial = BillingText.disclosure(Plan.YEARLY, "$19.99", 3, true)
        assertTrue(trial.contains("After your 3-day free trial, your subscription will automatically renew at $19.99 per year unless cancelled at least 24 hours before the end of the trial period."))
        assertTrue(BillingText.disclosure(Plan.LIFETIME, "$59.99", 3, true).contains("never renews"))
        assertEquals(3, BillingText.days("P3D")); assertEquals(7, BillingText.days("P1W")); assertNull(BillingText.days("P1M"))
    }

    @Test fun meter() {
        assertEquals(3200.0, MeterMath.kelvinFromGains(1.0, 2.2), 150.0)
        assertEquals(6500.0, MeterMath.kelvinFromGains(1.0, 1.0), 1.0)
        assertEquals(0.0, MeterMath.meterOffset(0.4595), 0.05)
        assertTrue(MeterMath.meterOffset(0.8) > 1.5)
    }
}

class FrameMathTest {
    @Test fun statsFindClipping() {
        val w = 64; val h = 64
        val y = ByteArray(w * h) { i -> if (i < w * h / 4) 255.toByte() else 120 }
        val s = FrameMath.stats(y, w, h, w, step = 1)
        assertEquals(0.25, s.highlightsClipped, 1e-6)
        assertEquals(0.0, s.shadowsClipped, 1e-6)
        assertEquals(1.0f.toDouble(), s.bins.maxOrNull()!!.toDouble(), 1e-6)
    }

    @Test fun overlayTurnsUpright() {
        // A 4×2 plane with one bright pixel top-left, turned 90°: output is 1×2 at step 2 → 1 wide, 2 tall.
        val y = ByteArray(8) { 0 }; y[0] = 255.toByte()
        val (px, w, h) = FrameMath.overlay(y, 4, 2, 4, 90, peaking = false, step = 2)
        assertEquals(1, w); assertEquals(2, h)
        assertEquals(FrameMath.falseColor(255), px[0])
    }

    @Test fun falseColourBands() {
        assertEquals(FrameMath.falseColor(0), FrameMath.falseColor(3))
        assertTrue(FrameMath.falseColor(255) != FrameMath.falseColor(128))
    }
}
