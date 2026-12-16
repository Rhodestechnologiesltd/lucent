package app.lucent.android.logic

import app.lucent.core.looks.CubeLut
import kotlin.math.abs
import kotlin.math.cos
import kotlin.math.floor
import kotlin.math.max
import kotlin.math.min
import kotlin.math.pow
import kotlin.math.roundToInt
import kotlin.math.sin

/**
 * An edit, stored next to the photo so it can be reopened with every slider where it was.
 * Same meaning and ranges as the iOS EditRecipe.
 */
data class EditRecipe(
    val exposure: Double = 0.0,      // −2…+2 EV
    val highlights: Double = 0.0,    // −1…+1
    val shadows: Double = 0.0,
    val contrast: Double = 0.0,
    val warmth: Double = 0.0,
    val saturation: Double = 0.0,
    val auto: Boolean = false,
    val lookId: String? = null,
    val lookAmount: Double = 1.0,
    val quarterTurns: Int = 0,       // counter-clockwise
    val straighten: Double = 0.0,    // degrees, positive = clockwise
    val crop: NormRect? = null,      // 0…1, top-left origin, after turning and straightening
) {
    val isIdentity: Boolean get() = this == EditRecipe()
    val hasGeometry: Boolean get() = quarterTurns % 4 != 0 || straighten != 0.0 || crop != null
    val hasTone: Boolean get() = copy(quarterTurns = 0, straighten = 0.0, crop = null) != EditRecipe()
}

data class NormRect(val x: Double, val y: Double, val width: Double, val height: Double) {
    val right get() = x + width
    val bottom get() = y + height

    companion object {
        val FULL = NormRect(0.0, 0.0, 1.0, 1.0)
    }
}

/** Levels found by Auto: a gentle stretch so the darkest and brightest 0.5% reach black and white. */
data class AutoLevels(val black: Double, val white: Double, val gamma: Double) {
    companion object {
        val NONE = AutoLevels(0.0, 1.0, 1.0)

        /** From a 256-bin luminance histogram of the photo. */
        fun from(histogram: IntArray): AutoLevels {
            val total = histogram.sum().toDouble()
            if (total <= 0) return NONE
            var acc = 0.0
            var low = 0
            while (low < 255 && acc + histogram[low] < total * 0.005) { acc += histogram[low]; low++ }
            acc = 0.0
            var high = 255
            while (high > 0 && acc + histogram[high] < total * 0.005) { acc += histogram[high]; high-- }
            if (high - low < 32) return NONE
            var sum = 0.0
            for (i in histogram.indices) sum += i * histogram[i].toDouble()
            val mean = (sum / total - low) / (high - low)
            // Lift a dark mean a little towards the middle, never more than about half a stop.
            val gamma = if (mean in 0.05..0.95) (kotlin.math.ln(0.5) / kotlin.math.ln(mean)).coerceIn(0.75, 1.3) else 1.0
            return AutoLevels(min(low / 255.0, 0.08), max(high / 255.0, 0.85), gamma)
        }
    }
}

/**
 * The colour pipeline, applied per pixel to packed ARGB ints. Pure Kotlin so the same code runs in
 * the editor preview, the full-size save and the tests.
 */
class ToneProcessor(private val recipe: EditRecipe, private val look: CubeLut?, private val auto: AutoLevels) {
    // Per-channel curve for exposure, levels, highlights, shadows and contrast, as a 1024-entry table.
    private val curve = FloatArray(LUT_SIZE)
    private val satAmount: Float
    private val warmR: Float
    private val warmB: Float

    init {
        val exposureGain = 2.0.pow(recipe.exposure)
        for (i in 0 until LUT_SIZE) {
            var v = i / (LUT_SIZE - 1.0)
            if (recipe.auto) {
                v = ((v - auto.black) / (auto.white - auto.black)).coerceIn(0.0, 1.0).pow(auto.gamma)
            }
            // Exposure in (approximately) linear light.
            if (recipe.exposure != 0.0) v = (v.pow(2.2) * exposureGain).coerceIn(0.0, 1.0).pow(1 / 2.2)
            // Shadows lift or deepen the lower half, highlights the upper half.
            if (recipe.shadows != 0.0) v += recipe.shadows * 0.35 * v * (1 - v) * (1 - v) * 4
            if (recipe.highlights != 0.0) v += recipe.highlights * 0.35 * v * v * (1 - v) * 4
            // Contrast: an S-curve around the middle.
            if (recipe.contrast != 0.0) v = 0.5 + (v - 0.5) * (1 + 0.3 * recipe.contrast)
            curve[i] = v.coerceIn(0.0, 1.0).toFloat()
        }
        satAmount = (if (recipe.saturation < 0) 1 + recipe.saturation else 1 + 0.8 * recipe.saturation).toFloat()
        // Warmth: positive adds red and removes blue, as a white-balance shift would.
        warmR = (1 + 0.12 * recipe.warmth).toFloat()
        warmB = (1 - 0.12 * recipe.warmth).toFloat()
    }

    private val identity = !recipe.hasTone

    /** Processes [pixels] in place (ARGB_8888 ints). */
    fun process(pixels: IntArray, from: Int = 0, to: Int = pixels.size) {
        if (identity) return
        for (i in from until to) {
            val p = pixels[i]
            var r = curve[((p shr 16) and 0xFF) * (LUT_SIZE - 1) / 255]
            var g = curve[((p shr 8) and 0xFF) * (LUT_SIZE - 1) / 255]
            var b = curve[(p and 0xFF) * (LUT_SIZE - 1) / 255]
            if (satAmount != 1f) {
                val luma = 0.2126f * r + 0.7152f * g + 0.0722f * b
                r = luma + (r - luma) * satAmount
                g = luma + (g - luma) * satAmount
                b = luma + (b - luma) * satAmount
            }
            if (recipe.warmth != 0.0) { r *= warmR; b *= warmB }
            if (look != null && recipe.lookAmount > 0) {
                val out = sampleLut(look, r.coerceIn(0f, 1f), g.coerceIn(0f, 1f), b.coerceIn(0f, 1f))
                val t = recipe.lookAmount.toFloat()
                r += (out[0] - r) * t; g += (out[1] - g) * t; b += (out[2] - b) * t
            }
            pixels[i] = (p and 0xFF000000.toInt()) or
                (to8(r) shl 16) or (to8(g) shl 8) or to8(b)
        }
    }

    private val lutOut = FloatArray(3)

    /** Trilinear sample of a .cube table (red changes fastest, as the format defines). */
    private fun sampleLut(lut: CubeLut, r: Float, g: Float, b: Float): FloatArray {
        val n = lut.size
        val max = n - 1
        val fr = r * max; val fg = g * max; val fb = b * max
        val r0 = floor(fr).toInt().coerceIn(0, max); val g0 = floor(fg).toInt().coerceIn(0, max); val b0 = floor(fb).toInt().coerceIn(0, max)
        val r1 = min(r0 + 1, max); val g1 = min(g0 + 1, max); val b1 = min(b0 + 1, max)
        val dr = fr - r0; val dg = fg - g0; val db = fb - b0
        for (c in 0..2) {
            fun at(ri: Int, gi: Int, bi: Int) = lut.data[((bi * n + gi) * n + ri) * 3 + c]
            val c00 = at(r0, g0, b0) + (at(r1, g0, b0) - at(r0, g0, b0)) * dr
            val c10 = at(r0, g1, b0) + (at(r1, g1, b0) - at(r0, g1, b0)) * dr
            val c01 = at(r0, g0, b1) + (at(r1, g0, b1) - at(r0, g0, b1)) * dr
            val c11 = at(r0, g1, b1) + (at(r1, g1, b1) - at(r0, g1, b1)) * dr
            val c0 = c00 + (c10 - c00) * dg
            val c1 = c01 + (c11 - c01) * dg
            lutOut[c] = c0 + (c1 - c0) * db
        }
        return lutOut
    }

    private fun to8(v: Float): Int = (v.coerceIn(0f, 1f) * 255f + 0.5f).toInt()

    companion object {
        const val LUT_SIZE = 1024
    }
}

/** Turning, straightening and cropping maths (no Android types), shared by preview and save. */
object EditGeometry {
    /** Enlargement needed after rotating so that no empty corner shows. */
    fun straightenScale(width: Double, height: Double, degrees: Double): Double {
        if (width <= 0 || height <= 0 || degrees == 0.0) return 1.0
        val a = abs(degrees) * Math.PI / 180
        return cos(a) + sin(a) * max(width, height) / min(width, height)
    }

    /** Largest centred crop with the given width/height ratio, in 0…1 units. */
    fun centredCrop(ratio: Double?, width: Double, height: Double): NormRect {
        if (ratio == null || ratio <= 0 || width <= 0 || height <= 0) return NormRect.FULL
        val imageRatio = width / height
        return if (imageRatio > ratio) {
            val w = ratio / imageRatio
            NormRect((1 - w) / 2, 0.0, w, 1.0)
        } else {
            val h = imageRatio / ratio
            NormRect(0.0, (1 - h) / 2, 1.0, h)
        }
    }

    /** Keeps a crop inside the picture and at least 8% on each side. */
    fun clamp(r: NormRect): NormRect {
        val w = r.width.coerceIn(0.08, 1.0)
        val h = r.height.coerceIn(0.08, 1.0)
        return NormRect(r.x.coerceIn(0.0, 1 - w), r.y.coerceIn(0.0, 1 - h), w, h)
    }

    /** Pixel rectangle (left, top, right, bottom) for a 0…1 crop of a width × height picture. */
    fun pixelRect(crop: NormRect, width: Int, height: Int): IntArray {
        val left = (crop.x * width).roundToInt().coerceIn(0, width - 1)
        val top = (crop.y * height).roundToInt().coerceIn(0, height - 1)
        val right = (crop.right * width).roundToInt().coerceIn(left + 1, width)
        val bottom = (crop.bottom * height).roundToInt().coerceIn(top + 1, height)
        return intArrayOf(left, top, right, bottom)
    }

    /** Width and height after quarter turns. */
    fun turnedSize(width: Int, height: Int, quarterTurns: Int): Pair<Int, Int> =
        if (((quarterTurns % 4) + 4) % 2 == 1) height to width else width to height
}

enum class CropAspect(val label: String) {
    FREE("Free"), ORIGINAL("Original"), SQUARE("Square"), FOUR_THREE("4:3"), THREE_FOUR("3:4"),
    SIXTEEN_NINE("16:9"), NINE_SIXTEEN("9:16");

    fun ratio(width: Double, height: Double): Double? = when (this) {
        FREE -> null
        ORIGINAL -> if (height > 0) width / height else null
        SQUARE -> 1.0
        FOUR_THREE -> 4.0 / 3.0
        THREE_FOUR -> 3.0 / 4.0
        SIXTEEN_NINE -> 16.0 / 9.0
        NINE_SIXTEEN -> 9.0 / 16.0
    }
}
