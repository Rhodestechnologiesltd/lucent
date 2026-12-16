package app.lucent.android.session

import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.media.ExifInterface
import android.media.MediaMetadataRetriever
import android.net.Uri
import app.lucent.android.log.AppLog
import app.lucent.android.pro.WatermarkRenderer
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.util.UUID

/** One photo or video taken in a session. The file itself is in the gallery ([uri]). */
data class SessionShot(
    val id: String,
    val kind: Kind,
    val date: Long,
    val uri: String,
    /** Photos only: the unedited photo when [uri] is Lucent's edited copy. */
    val originalUri: String? = null,
    /** The edit's settings (JSON), so it can be reopened. */
    val recipe: String? = null,
) {
    enum class Kind { PHOTO, VIDEO }
}

/** One use of the camera: from opening it until leaving it. */
data class CameraSession(val id: String, val started: Long, val shots: List<SessionShot>) {
    val summary: String
        get() {
            val photos = shots.count { it.kind == SessionShot.Kind.PHOTO }
            val videos = shots.size - photos
            return listOfNotNull(
                photos.takeIf { it > 0 }?.let { if (it == 1) "1 photo" else "$it photos" },
                videos.takeIf { it > 0 }?.let { if (it == 1) "1 video" else "$it videos" },
            ).joinToString(" · ")
        }
}

/**
 * Previews of what was shot, by session, on this phone only (same rules as iOS): a session
 * starts when the camera opens and ends when it is left; the last 30 are kept.
 * Thread-safe; [onChange] is called after every change (from the calling thread).
 */
class SessionLibrary(private val context: Context) {
    private val root = File(context.filesDir, "sessions").apply { mkdirs() }

    @Volatile var current = CameraSession(UUID.randomUUID().toString(), System.currentTimeMillis(), emptyList())
        private set
    @Volatile var past: List<CameraSession> = emptyList()
        private set
    /** Bumped when previews change on disk. */
    @Volatile var revision = 0
        private set
    var onChange: () -> Unit = {}

    private var leftCamera = false

    fun folder(session: CameraSession) = File(root, session.id)
    fun thumbnail(session: CameraSession, shot: SessionShot) = File(folder(session), "${shot.id}-t.jpg")
    fun preview(session: CameraSession, shot: SessionShot) = File(folder(session), "${shot.id}-p.jpg")

    // MARK: Session boundaries

    fun noteLeftCamera() { leftCamera = true }

    @Synchronized
    fun noteCameraOpened() {
        if (!leftCamera) return
        leftCamera = false
        current = CameraSession(UUID.randomUUID().toString(), System.currentTimeMillis(), emptyList())
        loadPast()
        changed()
    }

    // MARK: Adding

    /** Adds a photo from the file just saved (upright previews are made from it). */
    fun addPhoto(uri: Uri, file: File): SessionShot? {
        val session = current
        val shot = SessionShot(UUID.randomUUID().toString(), SessionShot.Kind.PHOTO, System.currentTimeMillis(), uri.toString())
        folder(session).mkdirs()
        val made = runCatching {
            val bitmap = decodeUpright(file, 2048) ?: return@runCatching false
            writePreviews(bitmap, thumbnail(session, shot), preview(session, shot))
            true
        }.getOrDefault(false)
        if (!made) { AppLog.warning("Session preview could not be made for a photo", AppLog.Category.PHOTO); return null }
        append(shot)
        return shot
    }

    fun addVideo(uri: Uri): SessionShot? {
        val session = current
        val shot = SessionShot(UUID.randomUUID().toString(), SessionShot.Kind.VIDEO, System.currentTimeMillis(), uri.toString())
        folder(session).mkdirs()
        val frame = runCatching {
            MediaMetadataRetriever().use { r ->
                r.setDataSource(context, uri)
                r.getScaledFrameAtTime(0, MediaMetadataRetriever.OPTION_CLOSEST_SYNC, 480, 480)
            }
        }.getOrNull()
        if (frame == null) { AppLog.warning("Session preview could not be made for a video", AppLog.Category.VIDEO); return null }
        writePreviews(frame, thumbnail(session, shot), null)
        append(shot)
        return shot
    }

    @Synchronized
    private fun append(shot: SessionShot) {
        current = current.copy(shots = listOf(shot) + current.shots)
        save(current)
        prune()
        changed()
    }

    // MARK: Changes from the viewer and editor

    @Synchronized
    fun replace(session: CameraSession, updated: SessionShot, newPreview: Bitmap?) {
        newPreview?.let { writePreviews(it, thumbnail(session, updated), preview(session, updated)) }
        val fix = { s: CameraSession -> s.copy(shots = s.shots.map { if (it.id == updated.id) updated else it }) }
        if (session.id == current.id) { current = fix(current); save(current) }
        else past.firstOrNull { it.id == session.id }?.let { save(fix(it)); loadPast() }
        revision++
        changed()
    }

    @Synchronized
    fun remove(session: CameraSession, shot: SessionShot) {
        thumbnail(session, shot).delete(); preview(session, shot).delete()
        val drop = { s: CameraSession -> s.copy(shots = s.shots.filterNot { it.id == shot.id }) }
        if (session.id == current.id) { current = drop(current); save(current) }
        else past.firstOrNull { it.id == session.id }?.let { save(drop(it)); loadPast() }
        revision++
        changed()
    }

    // MARK: Loading and clearing

    @Synchronized
    fun loadPast() {
        past = (root.listFiles() ?: emptyArray()).mapNotNull { dir ->
            runCatching { decode(JSONObject(File(dir, "session.json").readText())) }.getOrNull()
        }.filter { it.id != current.id && it.shots.isNotEmpty() }.sortedByDescending { it.started }
    }

    @Synchronized
    fun clearAll() {
        root.deleteRecursively(); root.mkdirs()
        past = emptyList()
        current = current.copy(shots = emptyList())
        revision++
        changed()
    }

    private fun prune() {
        loadPast()
        if (past.size >= KEEP) past.drop(KEEP - 1).forEach { folder(it).deleteRecursively() }
        loadPast()
    }

    private fun changed() = onChange()

    private fun save(session: CameraSession) {
        runCatching { File(folder(session).apply { mkdirs() }, "session.json").writeText(encode(session).toString()) }
    }

    // MARK: Files

    private fun writePreviews(bitmap: Bitmap, thumb: File, preview: File?) {
        val small = scaled(bitmap, 240)
        thumb.outputStream().use { small.compress(Bitmap.CompressFormat.JPEG, 80, it) }
        if (small !== bitmap) small.recycle()
        if (preview != null) {
            val large = scaled(bitmap, 2048)
            preview.outputStream().use { large.compress(Bitmap.CompressFormat.JPEG, 85, it) }
            if (large !== bitmap) large.recycle()
        }
    }

    private fun scaled(bitmap: Bitmap, maxSide: Int): Bitmap {
        val long = maxOf(bitmap.width, bitmap.height)
        if (long <= maxSide) return bitmap
        val f = maxSide.toFloat() / long
        return Bitmap.createScaledBitmap(bitmap, (bitmap.width * f).toInt().coerceAtLeast(1), (bitmap.height * f).toInt().coerceAtLeast(1), true)
    }

    companion object {
        const val KEEP = 30

        /** A downsampled, upright bitmap of a JPEG or DNG file. */
        fun decodeUpright(file: File, maxSide: Int): Bitmap? {
            val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
            BitmapFactory.decodeFile(file.absolutePath, bounds)
            var sample = 1
            while (maxOf(bounds.outWidth, bounds.outHeight) / (sample * 2) >= maxSide) sample *= 2
            val bitmap = BitmapFactory.decodeFile(file.absolutePath, BitmapFactory.Options().apply { inSampleSize = sample })
                ?: return null
            val orientation = runCatching {
                ExifInterface(file.absolutePath).getAttributeInt(ExifInterface.TAG_ORIENTATION, ExifInterface.ORIENTATION_NORMAL)
            }.getOrDefault(ExifInterface.ORIENTATION_NORMAL)
            return WatermarkRenderer.upright(bitmap, orientation)
        }

        fun encode(s: CameraSession): JSONObject = JSONObject().apply {
            put("id", s.id); put("started", s.started)
            put("shots", JSONArray().apply {
                s.shots.forEach { shot ->
                    put(JSONObject().apply {
                        put("id", shot.id); put("kind", shot.kind.name); put("date", shot.date); put("uri", shot.uri)
                        shot.originalUri?.let { put("originalUri", it) }
                        shot.recipe?.let { put("recipe", it) }
                    })
                }
            })
        }

        fun decode(o: JSONObject): CameraSession {
            val list = o.getJSONArray("shots")
            val shots = (0 until list.length()).map { i ->
                val s = list.getJSONObject(i)
                SessionShot(
                    s.getString("id"), SessionShot.Kind.valueOf(s.getString("kind")), s.getLong("date"), s.getString("uri"),
                    s.optString("originalUri").takeIf { it.isNotEmpty() }, s.optString("recipe").takeIf { it.isNotEmpty() },
                )
            }
            return CameraSession(o.getString("id"), o.getLong("started"), shots)
        }
    }
}
