package app.lucent.android.logic

import kotlin.math.abs
import kotlin.math.sqrt

/** What one analysed frame says about exposure (from the luminance plane only). */
class FrameStats(
    /** 64 bins, square-root scaled to the tallest (like the iOS histogram). */
    val bins: FloatArray,
    val highlightsClipped: Double,
    val shadowsClipped: Double,
    /** Mean display tone 0…1, used as the meter while Lucent holds a scene's shutter. */
    val meanTone: Double,
)

/**
 * Pure-Kotlin frame analysis on an 8-bit luminance plane, so it is tested off the phone.
 * The overlays come out upright (turned by [rotation]) at the plane's sampled size.
 */
object FrameMath {

    fun stats(y: ByteArray, width: Int, height: Int, rowStride: Int, step: Int = 4): FrameStats {
        val counts = IntArray(64)
        var bright = 0; var dark = 0; var total = 0; var sum = 0L
        var row = 0
        while (row < height) {
            var col = 0
            val base = row * rowStride
            while (col < width) {
                val v = y[base + col].toInt() and 0xFF
                counts[v shr 2]++
                if (v >= 250) bright++
                if (v <= 5) dark++
                sum += v; total++
                col += step
            }
            row += step
        }
        val peak = counts.maxOrNull()?.takeIf { it > 0 } ?: 1
        val bins = FloatArray(64) { sqrt(counts[it].toFloat() / peak) }
        val n = total.coerceAtLeast(1).toDouble()
        return FrameStats(bins, bright / n, dark / n, sum / n / 255.0)
    }

    /** False colour band for a tone 0…255 (ARGB), or 0 when the tone shows as grey. */
    fun falseColor(v: Int): Int {
        val percent = v * 100 / 255
        return when {
            percent < 2 -> argb(0.5, 0.15, 0.7)
            percent < 10 -> argb(0.15, 0.35, 0.95)
            percent in 38 until 46 -> argb(0.2, 0.8, 0.3)
            percent in 52 until 60 -> argb(0.95, 0.5, 0.7)
            percent in 92 until 98 -> argb(1.0, 0.85, 0.1)
            percent >= 98 -> argb(1.0, 0.15, 0.1)
            else -> (0xFF shl 24) or (v shl 16) or (v shl 8) or v
        }
    }

    /**
     * Overlay pixels at 1/[step] of the plane: false colour (opaque) or focus peaking (cyan where
     * edges are sharp, transparent elsewhere). Upright for a frame that must be turned by [rotation].
     */
    fun overlay(y: ByteArray, width: Int, height: Int, rowStride: Int, rotation: Int, peaking: Boolean, step: Int = 2): Triple<IntArray, Int, Int> {
        val w = width / step; val h = height / step
        val turned = rotation % 180 != 0
        val outW = if (turned) h else w; val outH = if (turned) w else h
        val out = IntArray(outW * outH)
        val cyan = (0xFF shl 24) or (0x4F shl 16) or (0xD3 shl 8) or 0xEA
        fun at(c: Int, r: Int) = y[(r * step).coerceIn(0, height - 1) * rowStride + (c * step).coerceIn(0, width - 1)].toInt() and 0xFF
        for (r in 0 until h) for (c in 0 until w) {
            val value = if (peaking) {
                if (r == 0 || c == 0 || r == h - 1 || c == w - 1) 0
                else {
                    val gx = at(c + 1, r) - at(c - 1, r)
                    val gy = at(c, r + 1) - at(c, r - 1)
                    if (abs(gx) + abs(gy) > PEAK_THRESHOLD) cyan else 0
                }
            } else falseColor(at(c, r))
            // Turn (c, r) into upright output coordinates.
            val (x, yy) = when (((rotation % 360) + 360) % 360) {
                90 -> (h - 1 - r) to c
                180 -> (w - 1 - c) to (h - 1 - r)
                270 -> r to (w - 1 - c)
                else -> c to r
            }
            out[yy * outW + x] = value
        }
        return Triple(out, outW, outH)
    }

    const val PEAK_THRESHOLD = 60

    private fun argb(r: Double, g: Double, b: Double) =
        (0xFF shl 24) or ((r * 255).toInt() shl 16) or ((g * 255).toInt() shl 8) or (b * 255).toInt()
}
