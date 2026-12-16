package app.lucent.android.logic

/**
 * Small capture decisions kept free of Android types so they run in plain unit tests.
 * The same rules exist on iOS (CameraModel.copyFits and the recording save path).
 */
object CaptureRules {
    /** Safety margin kept free when a second copy of a clip is made. */
    const val COPY_MARGIN_BYTES = 500_000_000L

    /** About 12 MP: the largest photo Lucent asks for, whatever the sensor offers. */
    const val PHOTO_MAX_PIXELS = 4000 * 3000

    /** Overlays refresh about 10 times a second. */
    const val OVERLAY_INTERVAL_MS = 100L

    /** Frame length for manual exposure: the bound frame rate, longer only when the exposure is. */
    fun frameDurationNs(exposureNs: Long, fps: Int): Long {
        require(exposureNs > 0) { "exposure must be positive" }
        val perFrame = 1_000_000_000L / fps.coerceIn(1, 240)
        return maxOf(exposureNs, perFrame)
    }

    /** Whether a copy of [fileBytes] fits and still leaves the margin. Unknown free space never blocks saving. */
    fun copyFits(freeBytes: Long?, fileBytes: Long, margin: Long = COPY_MARGIN_BYTES): Boolean =
        freeBytes == null || freeBytes > fileBytes + margin

    /** Whether the overlay should be redrawn for a frame at [nowMs]. */
    fun overlayDue(nowMs: Long, lastMs: Long, intervalMs: Long = OVERLAY_INTERVAL_MS): Boolean =
        lastMs == 0L || nowMs - lastMs >= intervalMs

    /** Pixels to decode a picture of [width]×[height] for editing or marking: never more than [maxPixels]. */
    fun decodeSampleSize(width: Int, height: Int, maxPixels: Int = 50_000_000): Int {
        var sample = 1
        while (width.toLong() / sample * (height.toLong() / sample) > maxPixels) sample *= 2
        return sample
    }
}
