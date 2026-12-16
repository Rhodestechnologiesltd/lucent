package app.lucent.android.edit

import android.content.Context
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.ImageDecoder
import android.graphics.Matrix
import android.graphics.Paint
import android.net.Uri
import app.lucent.android.logic.CaptureRules
import app.lucent.android.logic.AutoLevels
import app.lucent.android.logic.EditGeometry
import app.lucent.android.logic.EditRecipe
import app.lucent.android.logic.NormRect
import app.lucent.android.logic.ToneProcessor
import app.lucent.core.looks.CubeLut
import app.lucent.core.looks.CubeParser
import org.json.JSONObject
import java.io.File
import kotlin.math.max

/** Applies an [EditRecipe] to bitmaps. The same code makes the live preview and the saved photo. */
object EditRenderer {

    /** Upright, mutable bitmap of a gallery item, no larger than [maxSide] (0 = full size). */
    fun decode(context: Context, uri: Uri, maxSide: Int): Bitmap? = runCatching {
        val source = ImageDecoder.createSource(context.contentResolver, uri)
        ImageDecoder.decodeBitmap(source) { decoder, info, _ ->
            decoder.allocator = ImageDecoder.ALLOCATOR_SOFTWARE
            decoder.isMutableRequired = true
            val long = max(info.size.width, info.size.height)
            if (maxSide in 1 until long) {
                val f = maxSide.toFloat() / long
                decoder.setTargetSize((info.size.width * f).toInt().coerceAtLeast(1), (info.size.height * f).toInt().coerceAtLeast(1))
            } else {
                // "Full size" still has a ceiling: a 200 MP photo from another app is about 800 MB decoded.
                val sample = CaptureRules.decodeSampleSize(info.size.width, info.size.height)
                if (sample > 1) decoder.setTargetSampleSize(sample)
            }
        }
    }.getOrNull()

    fun loadLook(file: File): CubeLut? = runCatching { CubeParser.parse(file.readText()) }.getOrNull()

    /** Levels for Auto, from a sample of the picture's luminance. */
    fun autoLevels(bitmap: Bitmap): AutoLevels {
        val hist = IntArray(256)
        val stepX = max(1, bitmap.width / 256); val stepY = max(1, bitmap.height / 256)
        var y = 0
        while (y < bitmap.height) {
            var x = 0
            while (x < bitmap.width) {
                val p = bitmap.getPixel(x, y)
                val l = (0.2126 * ((p shr 16) and 0xFF) + 0.7152 * ((p shr 8) and 0xFF) + 0.0722 * (p and 0xFF)).toInt()
                hist[l.coerceIn(0, 255)]++
                x += stepX
            }
            y += stepY
        }
        return AutoLevels.from(hist)
    }

    /**
     * The edited picture. [source] is not changed. Colour first (in bands of rows, so a 50 MP
     * photo never needs one huge array), then turning, straightening and cropping.
     */
    fun render(
        source: Bitmap, recipe: EditRecipe, look: CubeLut?, auto: AutoLevels,
        includeCrop: Boolean = true, inPlace: Boolean = false,
    ): Bitmap {
        // inPlace: the caller owns [source] and will not use it again (saving), so no second full-size copy.
        var bitmap = if (inPlace && source.isMutable && source.config == Bitmap.Config.ARGB_8888) source
            else source.copy(Bitmap.Config.ARGB_8888, true)
        if (recipe.hasTone) {
            val processor = ToneProcessor(recipe, look, auto)
            val band = 128
            val row = IntArray(bitmap.width * band)
            var top = 0
            while (top < bitmap.height) {
                val rows = minOf(band, bitmap.height - top)
                bitmap.getPixels(row, 0, bitmap.width, 0, top, bitmap.width, rows)
                processor.process(row, 0, bitmap.width * rows)
                bitmap.setPixels(row, 0, bitmap.width, 0, top, bitmap.width, rows)
                top += rows
            }
        }
        val turns = ((recipe.quarterTurns % 4) + 4) % 4
        if (turns != 0) {
            val turned = Bitmap.createBitmap(bitmap, 0, 0, bitmap.width, bitmap.height, Matrix().apply { postRotate(-90f * turns) }, true)
            if (turned !== bitmap) bitmap.recycle()
            bitmap = turned
        }
        if (recipe.straighten != 0.0) {
            val out = Bitmap.createBitmap(bitmap.width, bitmap.height, Bitmap.Config.ARGB_8888)
            val scale = EditGeometry.straightenScale(bitmap.width.toDouble(), bitmap.height.toDouble(), recipe.straighten).toFloat()
            Canvas(out).apply {
                translate(bitmap.width / 2f, bitmap.height / 2f)
                rotate(recipe.straighten.toFloat())
                scale(scale, scale)
                translate(-bitmap.width / 2f, -bitmap.height / 2f)
                drawBitmap(bitmap, 0f, 0f, Paint(Paint.FILTER_BITMAP_FLAG or Paint.ANTI_ALIAS_FLAG))
            }
            bitmap.recycle()
            bitmap = out
        }
        val crop = recipe.crop
        if (includeCrop && crop != null) {
            val r = EditGeometry.pixelRect(crop, bitmap.width, bitmap.height)
            val cropped = Bitmap.createBitmap(bitmap, r[0], r[1], r[2] - r[0], r[3] - r[1])
            if (cropped !== bitmap) bitmap.recycle()
            bitmap = cropped
        }
        return bitmap
    }

    // Recipes travel as JSON (stored with the session shot).

    fun toJson(r: EditRecipe): String = JSONObject().apply {
        put("exposure", r.exposure); put("highlights", r.highlights); put("shadows", r.shadows)
        put("contrast", r.contrast); put("warmth", r.warmth); put("saturation", r.saturation)
        put("auto", r.auto); r.lookId?.let { put("lookId", it) }; put("lookAmount", r.lookAmount)
        put("quarterTurns", r.quarterTurns); put("straighten", r.straighten)
        r.crop?.let { put("crop", JSONObject().apply { put("x", it.x); put("y", it.y); put("w", it.width); put("h", it.height) }) }
    }.toString()

    fun fromJson(text: String?): EditRecipe? = text?.let {
        runCatching {
            val o = JSONObject(it)
            EditRecipe(
                o.optDouble("exposure", 0.0), o.optDouble("highlights", 0.0), o.optDouble("shadows", 0.0),
                o.optDouble("contrast", 0.0), o.optDouble("warmth", 0.0), o.optDouble("saturation", 0.0),
                o.optBoolean("auto", false), o.optString("lookId").takeIf { s -> s.isNotEmpty() }, o.optDouble("lookAmount", 1.0),
                o.optInt("quarterTurns", 0), o.optDouble("straighten", 0.0),
                o.optJSONObject("crop")?.let { c -> NormRect(c.getDouble("x"), c.getDouble("y"), c.getDouble("w"), c.getDouble("h")) },
            )
        }.getOrNull()
    }
}
