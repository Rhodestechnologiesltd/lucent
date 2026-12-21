package app.lucent.android.edit

import android.content.Context
import android.graphics.Bitmap
import android.media.ExifInterface
import android.net.Uri
import app.lucent.android.log.AppLog
import app.lucent.android.logic.AutoLevels
import app.lucent.android.logic.EditRecipe
import app.lucent.android.media.MediaSaver
import app.lucent.android.pro.WatermarkRenderer
import app.lucent.android.session.SessionShot
import app.lucent.core.looks.CubeLut
import java.io.File

/**
 * Saving and reverting edits. The original photo is never changed: the first edit saves an
 * edited copy next to it; later edits rewrite that copy from the original with the new settings,
 * so edits never stack. Revert removes the copy (after the system asks the user).
 */
object EditSaver {

    class Result(val shot: SessionShot, val preview: Bitmap)

    fun save(context: Context, shot: SessionShot, recipe: EditRecipe, look: CubeLut?, isPro: Boolean): Result? = runCatching {
        val base = Uri.parse(shot.originalUri ?: shot.uri)
        val full = EditRenderer.decode(context, base, 0) ?: return null
        val auto = if (recipe.auto) EditRenderer.autoLevels(full) else AutoLevels.NONE
        val edited = EditRenderer.render(full, recipe, look, auto, inPlace = true)
        if (edited !== full) full.recycle()   // in place: they can be the same bitmap
        // Free version: cropping or straightening could cut the mark off, so it is drawn again.
        if (!isPro && (recipe.crop != null || recipe.straighten != 0.0)) WatermarkRenderer.draw(edited)

        val file = File(File(context.cacheDir, "edit").apply { mkdirs() }, "edited.jpg")
        file.outputStream().use { edited.compress(Bitmap.CompressFormat.JPEG, 95, it) }
        context.contentResolver.openInputStream(base)?.use { input ->
            MediaSaver.copyExif(ExifInterface(input), file, edited.width, edited.height, "Lensora (edited)")
        }
        val target = if (shot.originalUri == null) {
            MediaSaver.savePhoto(context, file, "image/jpeg", MediaSaver.newName("LUCENT_EDIT") + ".jpg") ?: return null
        } else {
            val existing = Uri.parse(shot.uri)
            if (!MediaSaver.overwrite(context, existing, file)) return null
            existing
        }
        file.delete()
        AppLog.info("Photo edited", AppLog.Category.UI)
        Result(shot.copy(uri = target.toString(), originalUri = base.toString(), recipe = EditRenderer.toJson(recipe)), scaled(edited))
            .also { if (it.preview !== edited) edited.recycle() }
    }.onFailure { AppLog.error("Saving an edit failed: ${it.message}", AppLog.Category.UI) }.getOrNull()

    /** After the edited copy is deleted: the shot points at the original again. */
    fun reverted(context: Context, shot: SessionShot): Result? {
        val original = shot.originalUri ?: return null
        val preview = EditRenderer.decode(context, Uri.parse(original), 2048) ?: return null
        AppLog.info("Photo reverted to original", AppLog.Category.UI)
        return Result(shot.copy(uri = original, originalUri = null, recipe = null), preview)
    }

    private fun scaled(bitmap: Bitmap): Bitmap {
        val long = maxOf(bitmap.width, bitmap.height)
        if (long <= 2048) return bitmap
        val f = 2048f / long
        return Bitmap.createScaledBitmap(bitmap, (bitmap.width * f).toInt(), (bitmap.height * f).toInt(), true)
    }
}
