package app.lucent.core.video

import kotlin.math.abs
import kotlin.math.floor
import kotlin.math.roundToInt

/**
 * One recordable size and frame rate the active lens reports, with the dynamic ranges it can
 * record at that size and rate: "sdr" (8-bit Rec. 709), "hlg" (10-bit HDR) and "log" (Apple Log).
 */
data class VideoMode(val height: Int, val fps: Int, val ranges: List<String> = listOf("sdr"))

/** What the active lens and recording pipeline can do, queried at runtime on each platform. */
data class VideoCapabilities(
    val modes: List<VideoMode>,
    /** "off", "standard", "cinematic" — only those the active format supports. */
    val stabilization: List<String>,
    /** "hevc", "h264", "prores" — only those the recorder offers for the current format. */
    val codecs: List<String>,
)

/** What the person asked for. Height is 1080 or 2160; range is "sdr", "hlg" or "log". */
data class VideoChoice(
    val height: Int,
    val fps: Int,
    val stabilization: String,
    val codec: String,
    val range: String = "sdr",
)

/** One setting Lucent could not honour, with what it used instead and why. Shown to the person. */
data class VideoAdjustment(val setting: String, val requested: String, val applied: String, val reason: String)

data class VideoResolve(val applied: VideoChoice, val adjustments: List<VideoAdjustment>)

object VideoRules {

    val standardFrameRates = listOf(24, 25, 30, 50, 60, 120)

    fun heightLabel(height: Int): String = when (height) {
        2160 -> "4K"
        1080 -> "1080p"
        else -> "${height}p"
    }

    /**
     * Checks a request against the lens. Nothing is changed silently: every setting that had to
     * change is listed with the reason, and the closest supported value is chosen.
     */
    fun resolve(requested: VideoChoice, caps: VideoCapabilities): VideoResolve {
        val adjustments = mutableListOf<VideoAdjustment>()
        val heights = caps.modes.map { it.height }.distinct().sortedDescending()
        if (heights.isEmpty()) {
            // Never throw: an exception here would crash the app on iOS. Report it instead.
            return VideoResolve(requested, listOf(VideoAdjustment("Video", heightLabel(requested.height), "none",
                "This lens reports no recordable video formats.")))
        }

        var height = requested.height
        if (height !in heights) {
            // Closest smaller size, else the largest available.
            val fallback = heights.firstOrNull { it < height } ?: heights.first()
            adjustments += VideoAdjustment("Resolution", heightLabel(height), heightLabel(fallback),
                "This lens does not record ${heightLabel(height)}.")
            height = fallback
        }

        val rates = caps.modes.filter { it.height == height }.map { it.fps }.sorted()
        var fps = requested.fps
        if (fps !in rates) {
            val fallback = rates.minByOrNull { abs(it - fps) * 2 + (if (it > fps) 1 else 0) } ?: rates.first()
            adjustments += VideoAdjustment("Frame rate", "$fps fps", "$fallback fps",
                "This lens does not record $fps fps at ${heightLabel(height)}.")
            fps = fallback
        }

        val mode = caps.modes.first { it.height == height && it.fps == fps }
        var range = requested.range
        if (range !in mode.ranges) {
            adjustments += VideoAdjustment("Dynamic range", rangeLabel(range), rangeLabel("sdr"),
                "This lens does not record ${rangeLabel(range)} at ${heightLabel(height)} $fps fps.")
            range = "sdr"
        }

        var stabilization = requested.stabilization
        if (stabilization !in caps.stabilization) {
            val fallback = listOf("standard", "off").first { it in caps.stabilization || it == "off" }
            adjustments += VideoAdjustment("Stabilisation", stabilization, fallback,
                "This lens does not offer $stabilization stabilisation at ${heightLabel(height)} $fps fps.")
            stabilization = fallback
        }

        var codec = requested.codec
        if (codec !in caps.codecs && caps.codecs.isNotEmpty()) {
            // Never fall back to ProRes by accident: it is about 35 times larger than HEVC.
            val fallback = listOf("hevc", "h264").firstOrNull { it in caps.codecs } ?: caps.codecs.first()
            adjustments += VideoAdjustment("Codec", codecLabel(codec), codecLabel(fallback),
                "${codecLabel(codec)} is not available for this recording.")
            codec = fallback
        }
        // Combinations the recorder cannot make.
        if (range == "log" && codec != "prores") {
            if ("prores" in caps.codecs) {
                adjustments += VideoAdjustment("Codec", codecLabel(codec), codecLabel("prores"),
                    "Apple Log is recorded with ProRes, as in Apple's Camera app.")
                codec = "prores"
            } else {
                adjustments += VideoAdjustment("Dynamic range", rangeLabel("log"), rangeLabel("sdr"),
                    "Apple Log needs ProRes, which is not available at this setting.")
                range = "sdr"
            }
        }
        if (range == "hlg" && codec == "h264") {
            val fallback = if ("hevc" in caps.codecs || caps.codecs.isEmpty()) "hevc" else "prores"
            adjustments += VideoAdjustment("Codec", codecLabel(codec), codecLabel(fallback),
                "HDR video cannot be recorded in H.264.")
            codec = fallback
        }
        return VideoResolve(VideoChoice(height, fps, stabilization, codec, range), adjustments)
    }

    fun codecLabel(codec: String): String = when (codec) {
        "hevc" -> "HEVC"
        "prores" -> "ProRes 422 HQ"
        else -> "H.264"
    }

    fun rangeLabel(range: String): String = when (range) {
        "hlg" -> "HDR (HLG)"
        "log" -> "Apple Log"
        else -> "SDR"
    }

    // Shutter angle: a film-camera way of describing shutter time relative to the frame rate.
    // 180° = the shutter is open for half of each frame (1/48 s at 24 fps).

    fun shutterAngle(shutterSeconds: Double, fps: Int): Double = 360.0 * shutterSeconds * fps

    fun shutterForAngle(angle: Double, fps: Int): Double = angle / (360.0 * fps)

    /** "180°", "90°", or "172.8°" for odd values. */
    fun formatAngle(angle: Double): String {
        val rounded = (angle * 10).roundToInt() / 10.0
        return if (rounded == floor(rounded)) "${rounded.toInt()}°" else "$rounded°"
    }

    /** In video the shutter cannot stay open longer than one frame. */
    fun longestShutter(fps: Int, sensorLongest: Double): Double = minOf(sensorLongest, 1.0 / fps)

    /**
     * Approximate file size per minute, from Apple's published figures for the Camera app
     * (4K30 HEVC ≈ 170 MB/min, 1080p30 HEVC ≈ 60 MB/min; H.264 about twice HEVC).
     */
    fun estimatedMegabytesPerMinute(height: Int, fps: Int, codec: String): Double {
        // ProRes 422 HQ: Apple quotes about 6 GB per minute for 4K30 and 1.7 GB for 1080p30.
        if (codec == "prores") return (if (height >= 2160) 6000.0 else 1700.0) * fps / 30.0
        val base = if (height >= 2160) 170.0 else 60.0
        val codecFactor = if (codec == "hevc") 1.0 else 2.0
        return base * codecFactor * fps / 30.0
    }

    /** Whole minutes that fit in the free space, keeping a 500 MB reserve for the system. */
    fun minutesLeft(freeBytes: Long, megabytesPerMinute: Double): Int {
        val usable = freeBytes - 500L * 1_000_000
        if (usable <= 0 || megabytesPerMinute <= 0) return 0
        return floor(usable / (megabytesPerMinute * 1_000_000)).toInt()
    }
}

/**
 * A video scene: a starting point for a kind of filming. Applied only as far as the lens
 * supports it, and only with settings that make sense for moving pictures.
 */
data class VideoPreset(
    val presetId: String,
    val name: String,
    /** Frame rates in order of preference; empty keeps the person's frame rate. */
    val frameRates: List<Int>,
    /** Stabilisation in order of preference; empty keeps the person's choice. */
    val stabilization: List<String>,
    /** Shutter angle Lucent holds while ISO follows the light; null leaves exposure automatic. */
    val shutterAngle: Double?,
    val maxIso: Double?,
    /** Exposure compensation for automatic exposure. */
    val exposureBiasEv: Double?,
    /** Weight automatic exposure towards faces. */
    val faceDrivenExposure: Boolean,
    val guidance: String,
)

object VideoPresets {
    val snowBeach = VideoPreset(
        presetId = "video.snowbeach", name = "Snow / Beach",
        frameRates = emptyList(), stabilization = emptyList(),
        shutterAngle = null, maxIso = null, exposureBiasEv = 2.0 / 3.0, faceDrivenExposure = false,
        guidance = "+0.7 EV so snow and sand stay white instead of grey. Watch false colour: " +
            "yellow is fine, red means detail is lost.",
    )
    val sun = VideoPreset(
        presetId = "video.sun", name = "Bright Sun",
        frameRates = emptyList(), stabilization = emptyList(),
        shutterAngle = null, maxIso = null, exposureBiasEv = -1.0 / 3.0, faceDrivenExposure = false,
        guidance = "−0.3 EV to keep bright skies and highlights from clipping. In strong sun the " +
            "shutter has to be very fast, which makes motion look choppy; an ND filter fixes that.",
    )
    val sports = VideoPreset(
        presetId = "video.sports", name = "Sports",
        frameRates = listOf(60, 50, 30), stabilization = listOf("standard", "off"),
        shutterAngle = 180.0, maxIso = 3200.0, exposureBiasEv = null, faceDrivenExposure = false,
        guidance = "60 fps for smooth fast action and the option to slow it down later, with a 180° " +
            "shutter (1/120 s). A very fast shutter would look stuttery in video, so Lensora does not use one.",
    )
    val handheld = VideoPreset(
        presetId = "video.handheld", name = "Handheld",
        frameRates = listOf(30, 25, 24), stabilization = listOf("cinematic", "standard", "off"),
        shutterAngle = 180.0, maxIso = null, exposureBiasEv = null, faceDrivenExposure = false,
        guidance = "Strongest stabilisation this lens offers, with a 180° shutter for natural motion blur. " +
            "Cinematic stabilisation crops the frame slightly and adds a little delay to the preview.",
    )
    val lowLight = VideoPreset(
        presetId = "video.lowlight", name = "Night / Dark",
        frameRates = listOf(24, 25, 30), stabilization = listOf("standard", "off"),
        shutterAngle = 180.0, maxIso = 3200.0, exposureBiasEv = null, faceDrivenExposure = false,
        guidance = "Lower frame rate so each frame can be exposed longer (1/48 s at 24 fps), ISO up to 3200. " +
            "If it is still too dark the badge says so; Lensora never drops below the frame rate you see.",
    )
    val backlit = VideoPreset(
        presetId = "video.backlit", name = "Backlit",
        frameRates = emptyList(), stabilization = emptyList(),
        shutterAngle = null, maxIso = null, exposureBiasEv = 1.0 / 3.0, faceDrivenExposure = true,
        guidance = "Exposure follows faces so people are not dark against a bright window or sky, " +
            "plus +0.3 EV. The background may clip.",
    )
    val all = listOf(snowBeach, sun, sports, handheld, lowLight, backlit)

    /** The preset's choices filtered through what the lens can actually do. */
    fun choiceFor(preset: VideoPreset, current: VideoChoice, caps: VideoCapabilities): VideoResolve {
        val height = current.height
        val rates = caps.modes.filter { it.height == height }.map { it.fps }
        val fps = if (preset.frameRates.isEmpty()) current.fps
            else preset.frameRates.firstOrNull { it in rates } ?: preset.frameRates.first()
        val stabilization = if (preset.stabilization.isEmpty()) current.stabilization
            else preset.stabilization.firstOrNull { it in caps.stabilization } ?: "off"
        return VideoRules.resolve(VideoChoice(height, fps, stabilization, current.codec, current.range), caps)
    }
}

/** Recording lifecycle. Each platform's recorder reports events; the UI only reads the state. */
enum class RecordingPhase { IDLE, STARTING, RECORDING, STOPPING, SAVING }

enum class RecordingEvent { START_REQUESTED, STARTED, STOP_REQUESTED, FINISHED_WITH_FILE, FINISHED_EMPTY, SAVED, FAILED }

object RecordingMachine {
    /** Next phase, or the same phase when the event does not apply (ignored, never crashes). */
    fun next(phase: RecordingPhase, event: RecordingEvent): RecordingPhase = when (event) {
        RecordingEvent.START_REQUESTED -> if (phase == RecordingPhase.IDLE) RecordingPhase.STARTING else phase
        RecordingEvent.STARTED -> if (phase == RecordingPhase.STARTING) RecordingPhase.RECORDING else phase
        RecordingEvent.STOP_REQUESTED ->
            if (phase == RecordingPhase.RECORDING || phase == RecordingPhase.STARTING) RecordingPhase.STOPPING else phase
        // The recorder can finish by itself (a call, storage full, overheating), from any active phase.
        RecordingEvent.FINISHED_WITH_FILE ->
            if (phase == RecordingPhase.IDLE || phase == RecordingPhase.SAVING) phase else RecordingPhase.SAVING
        RecordingEvent.FINISHED_EMPTY, RecordingEvent.FAILED, RecordingEvent.SAVED -> RecordingPhase.IDLE
    }

    /** Settings that reconfigure the camera are locked from start request until saved. */
    fun canChangeSettings(phase: RecordingPhase): Boolean = phase == RecordingPhase.IDLE

    fun isBusy(phase: RecordingPhase): Boolean = phase != RecordingPhase.IDLE
}
