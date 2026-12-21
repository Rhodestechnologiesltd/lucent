package app.lucent.android.pro

import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Matrix
import android.graphics.Paint
import android.graphics.Path
import android.graphics.RectF
import android.graphics.Typeface
import android.media.ExifInterface
import app.lucent.android.logic.CaptureRules
import app.lucent.android.logic.WatermarkLayout
import app.lucent.android.media.MediaSaver
import java.io.File

/**
 * The free version's "SHOT ON LENSORA" mark: the Lucent symbol and words, white at 92% with a
 * faint shadow, centred along the picture's diagonal, at 60% strength. Lucent Pro saves without it.
 */
object WatermarkRenderer {

    /** The lockup on a transparent bitmap, [height] tall (symbol height). */
    fun markBitmap(height: Int): Bitmap {
        val h = height.coerceAtLeast(12).toFloat()
        val textPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            color = Color.argb(235, 255, 255, 255)
            textSize = h * 0.5f
            typeface = Typeface.create(Typeface.DEFAULT, Typeface.BOLD)
            letterSpacing = 0.16f
            setShadowLayer(h * 0.08f, 0f, h * 0.02f, Color.argb(90, 0, 0, 0))
        }
        val text = "SHOT ON LENSORA"
        val textWidth = textPaint.measureText(text)
        val pad = (h * 0.15f)
        val gap = h * 0.3f
        val bitmap = Bitmap.createBitmap((pad * 2 + h + gap + textWidth).toInt() + 1, (pad * 2 + h).toInt() + 1, Bitmap.Config.ARGB_8888)
        val canvas = Canvas(bitmap)
        val shapePaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            color = Color.argb(235, 255, 255, 255)
            setShadowLayer(h * 0.08f, 0f, h * 0.02f, Color.argb(90, 0, 0, 0))
        }
        val s = h / 100f
        val path = Path().apply {
            moveTo(pad + 22 * s, pad + 26 * s)
            lineTo(pad + 40 * s, pad + 15 * s)
            lineTo(pad + 40 * s, pad + 70 * s)
            lineTo(pad + 78 * s, pad + 70 * s)
            lineTo(pad + 78 * s, pad + 85 * s)
            lineTo(pad + 22 * s, pad + 85 * s)
            close()
            addOval(RectF(pad + (67 - 7.5f) * s, pad + (37 - 7.5f) * s, pad + (67 + 7.5f) * s, pad + (37 + 7.5f) * s), Path.Direction.CW)
        }
        canvas.drawPath(path, shapePaint)
        val metrics = textPaint.fontMetrics
        val baseline = pad + h / 2 - (metrics.ascent + metrics.descent) / 2
        canvas.drawText(text, pad + h + gap, baseline, textPaint)
        return bitmap
    }

    /** Draws the mark on a picture (in place). */
    fun draw(on: Bitmap) {
        val layout = WatermarkLayout.forPicture(on.width, on.height)
        val mark = markBitmap(layout.markHeight)
        drawCentred(Canvas(on), mark, layout, on.width, on.height)
        mark.recycle()
    }

    private val fadePaint = Paint(Paint.FILTER_BITMAP_FLAG or Paint.ANTI_ALIAS_FLAG).apply { alpha = WatermarkLayout.ALPHA }

    /** The mark centred on a [width] × [height] upright picture, turned along its diagonal. */
    fun drawCentred(canvas: Canvas, mark: Bitmap, layout: WatermarkLayout, width: Int, height: Int) {
        val (cx, cy) = layout.center(width, height)
        canvas.save()
        canvas.translate(cx, cy)
        canvas.rotate(-layout.angleDegrees.toFloat())      // rises to the right
        canvas.drawBitmap(mark, -mark.width / 2f, -mark.height / 2f, fadePaint)
        canvas.restore()
    }

    /**
     * A marked copy of a JPEG: turned upright, marked, saved at quality 95 with the original's
     * camera details. Returns null if the photo could not be read (the caller keeps the original).
     */
    fun stampJpeg(source: File, output: File): File? = runCatching {
        val exif = ExifInterface(source.absolutePath)
        val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeFile(source.absolutePath, bounds)
        val decoded = BitmapFactory.decodeFile(source.absolutePath, BitmapFactory.Options().apply {
            inMutable = true
            inSampleSize = CaptureRules.decodeSampleSize(bounds.outWidth, bounds.outHeight)
        }) ?: return null
        val upright = upright(decoded, exif.getAttributeInt(ExifInterface.TAG_ORIENTATION, ExifInterface.ORIENTATION_NORMAL))
        draw(upright)
        output.outputStream().use { upright.compress(Bitmap.CompressFormat.JPEG, 95, it) }
        MediaSaver.copyExif(exif, output, upright.width, upright.height)
        upright.recycle()
        output
    }.getOrNull()

    /** A mutable, upright copy of a bitmap stored with an EXIF orientation. */
    fun upright(bitmap: Bitmap, orientation: Int): Bitmap {
        val matrix = Matrix()
        when (orientation) {
            ExifInterface.ORIENTATION_ROTATE_90 -> matrix.postRotate(90f)
            ExifInterface.ORIENTATION_ROTATE_180 -> matrix.postRotate(180f)
            ExifInterface.ORIENTATION_ROTATE_270 -> matrix.postRotate(270f)
            ExifInterface.ORIENTATION_FLIP_HORIZONTAL -> matrix.postScale(-1f, 1f)
            ExifInterface.ORIENTATION_FLIP_VERTICAL -> matrix.postScale(1f, -1f)
            ExifInterface.ORIENTATION_TRANSPOSE -> { matrix.postRotate(90f); matrix.postScale(-1f, 1f) }
            ExifInterface.ORIENTATION_TRANSVERSE -> { matrix.postRotate(270f); matrix.postScale(-1f, 1f) }
            else -> return if (bitmap.isMutable) bitmap else bitmap.copy(Bitmap.Config.ARGB_8888, true)
        }
        val turned = Bitmap.createBitmap(bitmap, 0, 0, bitmap.width, bitmap.height, matrix, true)
        if (turned !== bitmap) bitmap.recycle()
        return if (turned.isMutable) turned else turned.copy(Bitmap.Config.ARGB_8888, true).also { turned.recycle() }
    }

    /**
     * For live video marking: the matrix from the upright picture to the encoder's buffer, for a
     * buffer that is turned by [rotationDegrees] (what the video player turns it back by).
     */
    fun uprightToBuffer(bufferWidth: Int, bufferHeight: Int, rotationDegrees: Int): Matrix {
        val toUpright = Matrix().apply { postRotate(rotationDegrees.toFloat()) }
        val bounds = RectF(0f, 0f, bufferWidth.toFloat(), bufferHeight.toFloat())
        toUpright.mapRect(bounds)
        toUpright.postTranslate(-bounds.left, -bounds.top)
        return Matrix().also { toUpright.invert(it) }
    }

    /** The upright picture size for a buffer turned by [rotationDegrees]. */
    fun uprightSize(bufferWidth: Int, bufferHeight: Int, rotationDegrees: Int): Pair<Int, Int> =
        if (rotationDegrees % 180 != 0) bufferHeight to bufferWidth else bufferWidth to bufferHeight
}
