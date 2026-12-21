package app.lucent.android.log

import android.content.Context
import android.os.Build
import android.util.Log
import java.io.File
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import java.util.concurrent.Executors

/**
 * Lucent's own log file on the phone, so problems can be read and fixed later (same idea as
 * the iOS log). Kept in the app's private storage, last 5 sessions, shared only when the user
 * taps Share in Camera info. Never contains photos, locations or account details.
 */
object AppLog {
    enum class Category { APP, CAMERA, PHOTO, VIDEO, UI, BILLING, CRASH }

    private val writer = Executors.newSingleThreadExecutor()
    private var file: File? = null
    private val stamp = SimpleDateFormat("yyyy-MM-dd HH:mm:ss.SSS", Locale.US)

    fun start(context: Context) {
        val folder = File(context.filesDir, "logs").apply { mkdirs() }
        folder.listFiles()?.sortedByDescending { it.lastModified() }?.drop(4)?.forEach { it.delete() }
        val name = "lucent-" + SimpleDateFormat("yyyyMMdd-HHmmss", Locale.US).format(Date()) + ".log"
        file = File(folder, name)
        val version = runCatching {
            context.packageManager.getPackageInfo(context.packageName, 0).versionName
        }.getOrNull() ?: "?"
        info("Session started · Lensora $version · ${Build.MANUFACTURER} ${Build.MODEL} · Android ${Build.VERSION.RELEASE} (API ${Build.VERSION.SDK_INT})", Category.APP)
        installCrashHandler()
    }

    fun folder(context: Context) = File(context.filesDir, "logs")

    fun debug(message: String, category: Category = Category.APP) = write("DEBUG", message, category)
    fun info(message: String, category: Category = Category.APP) = write("INFO", message, category)
    fun warning(message: String, category: Category = Category.APP) = write("WARN", message, category)
    fun error(message: String, category: Category = Category.APP) = write("ERROR", message, category)

    private fun write(level: String, message: String, category: Category) {
        Log.println(if (level == "ERROR") Log.ERROR else if (level == "WARN") Log.WARN else Log.INFO, "Lensora", "[$category] $message")
        val target = file ?: return
        val line = "${stamp.format(Date())} $level [${category.name.lowercase()}] $message\n"
        writer.execute { runCatching { target.appendText(line) } }
    }

    /** Writes the crash to the log before Android closes the app. */
    private fun installCrashHandler() {
        val previous = Thread.getDefaultUncaughtExceptionHandler()
        Thread.setDefaultUncaughtExceptionHandler { thread, error ->
            runCatching {
                file?.appendText("${stamp.format(Date())} FATAL [crash] on ${thread.name}: ${Log.getStackTraceString(error)}\n")
            }
            previous?.uncaughtException(thread, error)
        }
    }
}
