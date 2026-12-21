package app.lucent.android.camera

import android.annotation.SuppressLint
import android.content.Context
import android.graphics.Bitmap
import android.graphics.Color
import android.graphics.PorterDuff
import android.hardware.camera2.CameraCaptureSession
import android.hardware.camera2.CameraCharacteristics
import android.hardware.camera2.CameraMetadata
import android.hardware.camera2.CaptureRequest
import android.hardware.camera2.CaptureResult
import android.hardware.camera2.TotalCaptureResult
import android.net.Uri
import android.os.Handler
import android.os.HandlerThread
import android.os.SystemClock
import android.provider.MediaStore
import android.util.Range
import android.util.Size
import androidx.camera.camera2.interop.Camera2CameraControl
import androidx.camera.camera2.interop.Camera2CameraInfo
import androidx.camera.camera2.interop.Camera2Interop
import androidx.camera.camera2.interop.CaptureRequestOptions
import androidx.camera.camera2.interop.ExperimentalCamera2Interop
import androidx.camera.core.AspectRatio
import androidx.camera.core.Camera
import androidx.camera.core.CameraEffect
import androidx.camera.core.CameraSelector
import androidx.camera.core.DynamicRange
import androidx.camera.core.FocusMeteringAction
import androidx.camera.core.ImageAnalysis
import androidx.camera.core.ImageCapture
import androidx.camera.core.ImageCaptureException
import androidx.camera.core.MirrorMode
import androidx.camera.core.Preview
import androidx.camera.core.UseCaseGroup
import androidx.camera.core.resolutionselector.AspectRatioStrategy
import androidx.camera.core.resolutionselector.ResolutionSelector
import androidx.camera.core.resolutionselector.ResolutionStrategy
import androidx.camera.effects.OverlayEffect
import androidx.camera.lifecycle.ProcessCameraProvider
import androidx.camera.lifecycle.awaitInstance
import androidx.camera.video.FallbackStrategy
import androidx.camera.video.MediaStoreOutputOptions
import androidx.camera.video.Quality
import androidx.camera.video.QualitySelector
import androidx.camera.video.Recorder
import androidx.camera.video.Recording
import androidx.camera.video.VideoCapture
import androidx.camera.video.VideoRecordEvent
import androidx.camera.view.PreviewView
import androidx.core.content.ContextCompat
import androidx.lifecycle.LifecycleOwner
import app.lucent.android.log.AppLog
import app.lucent.android.logic.CaptureRules
import app.lucent.android.logic.FrameMath
import app.lucent.android.logic.FrameStats
import app.lucent.android.logic.MeterMath
import app.lucent.android.logic.WatermarkLayout
import app.lucent.android.media.MediaSaver
import app.lucent.android.pro.WatermarkRenderer
import java.io.File
import java.util.concurrent.Executors
import kotlin.math.abs
import kotlin.math.roundToInt
import kotlin.math.sqrt

enum class CaptureMode { PHOTO, VIDEO }
enum class OverlayKind { NONE, PEAKING, FALSE_COLOR }

/** A lens button: back lenses are zoom steps on the main (logical) camera; front is its own camera. */
data class LensOption(val key: String, val label: String, val kind: String, val zoomRatio: Float) {
    val isFront get() = kind == "front"
}

/** What the camera is doing right now (about ten times a second). */
data class Reading(val iso: Int, val exposureNs: Long, val kelvin: Double, val focusDiopters: Float) {
    val shutterSeconds get() = exposureNs / 1e9
}

/** What this camera lets Lucent control, read from the phone (nothing assumed). */
data class CameraCaps(
    val manualSensor: Boolean,
    val isoRange: Range<Int>?,
    val exposureRangeNs: Range<Long>?,
    val minFocusDiopters: Float,
    val fNumber: Double,
    val focal35mm: Int?,
    val facePriority: Boolean,
    val awbModes: Set<Int>,
    val evRange: Range<Int>,
    val evStep: Double,
    val zoomRange: ClosedFloatingPointRange<Float>,
    val rawSupported: Boolean,
    val qualities: List<Quality>,
    val hdrSupported: Boolean,
    val frameRates: List<Int>,
    val stabilizationSupported: Boolean,
) {
    val manualFocus get() = minFocusDiopters > 0f
}

data class VideoConfig(
    val quality: Quality = Quality.UHD,
    val fps: Int = 30,
    val hdr: Boolean = false,
    val stabilization: Boolean = true,
) {
    val height: Int get() = when (quality) { Quality.UHD -> 2160; Quality.FHD -> 1080; Quality.HD -> 720; else -> 480 }
    val summary: String get() = "${if (height == 2160) "4K" else "${height}p"}·$fps${if (hdr) "·HDR" else ""}"
}

/** The manual settings sent with every frame. Null = automatic. */
data class ManualRequest(
    val iso: Int? = null,
    val exposureNs: Long? = null,
    val focusDiopters: Float? = null,
    val awbMode: Int? = null,
    val facePriority: Boolean = false,
)

/**
 * CameraX for preview, photos, video and analysis; Camera2 settings for manual exposure,
 * focus and white balance. One instance, driven by [CameraViewModel] on the main thread.
 */
@OptIn(ExperimentalCamera2Interop::class)
class CameraEngine(private val context: Context) {

    var onReading: (Reading) -> Unit = {}
    var onStats: (FrameStats) -> Unit = {}
    var onOverlay: (Bitmap?) -> Unit = {}

    private var provider: ProcessCameraProvider? = null
    private var camera: Camera? = null
    private var imageCapture: ImageCapture? = null
    private var videoCapture: VideoCapture<Recorder>? = null
    private var recording: Recording? = null
    private var preview: Preview? = null

    private val main = ContextCompat.getMainExecutor(context)
    private val analysisExecutor = Executors.newSingleThreadExecutor()
    private val effectThread = HandlerThread("Lensora mark").apply { start() }

    @Volatile var overlayKind = OverlayKind.NONE
    @Volatile var front = false
    @Volatile private var lastReadingAt = 0L
    /** Frame rate the current binding runs at; manual exposure must not slow frames below it. */
    @Volatile private var boundFps = 30
    // Analysis reuses one luma buffer and two overlay bitmaps (one shown, one being drawn).
    private var lumaBuffer = ByteArray(0)
    private val overlayBitmaps = arrayOfNulls<Bitmap>(2)
    private var overlayIndex = 0
    @Volatile private var lastOverlayAt = 0L

    var caps: CameraCaps? = null
        private set

    // MARK: Binding

    /**
     * (Re)binds the camera for [mode]. Returns the lenses this phone offers. Video marks the free
     * version's frames live with [markVideo], so nothing has to be re-encoded afterwards.
     */
    suspend fun bind(
        owner: LifecycleOwner, previewView: PreviewView, mode: CaptureMode, front: Boolean,
        raw: Boolean, video: VideoConfig, markVideo: Boolean,
    ): List<LensOption> {
        val provider = provider ?: ProcessCameraProvider.awaitInstance(context).also { provider = it }
        this.front = front
        boundFps = if (mode == CaptureMode.VIDEO) video.fps else 30
        recording?.stop(); recording = null
        provider.unbindAll()
        val selector = if (front) CameraSelector.DEFAULT_FRONT_CAMERA else CameraSelector.DEFAULT_BACK_CAMERA
        val info = provider.getCameraInfo(selector)

        val ratio = if (mode == CaptureMode.PHOTO) AspectRatio.RATIO_4_3 else AspectRatio.RATIO_16_9
        val aspect = AspectRatioStrategy(ratio, AspectRatioStrategy.FALLBACK_RULE_AUTO)

        val previewBuilder = Preview.Builder()
            .setResolutionSelector(ResolutionSelector.Builder().setAspectRatioStrategy(aspect).build())
        Camera2Interop.Extender(previewBuilder).setSessionCaptureCallback(captureCallback)
        val preview = previewBuilder.build().also { it.setSurfaceProvider(previewView.surfaceProvider) }
        this.preview = preview

        val analysis = ImageAnalysis.Builder()
            .setResolutionSelector(
                ResolutionSelector.Builder().setResolutionStrategy(
                    ResolutionStrategy(Size(640, 480), ResolutionStrategy.FALLBACK_RULE_CLOSEST_LOWER_THEN_HIGHER),
                ).build(),
            )
            .setBackpressureStrategy(ImageAnalysis.STRATEGY_KEEP_ONLY_LATEST)
            .build()
            .also { it.setAnalyzer(analysisExecutor, analyzer) }

        val videoCaps = Recorder.getVideoCapabilities(info)
        val hdrSupported = videoCaps.supportedDynamicRanges.any { it == DynamicRange.HLG_10_BIT }
        val qualities = videoCaps.getSupportedQualities(DynamicRange.SDR)

        imageCapture = null
        videoCapture = null
        val primary = if (mode == CaptureMode.PHOTO) {
            val builder = ImageCapture.Builder()
                .setResolutionSelector(
                    ResolutionSelector.Builder().setAspectRatioStrategy(aspect)
                        // About 12 MP: Galaxy main sensors offer 50-200 MP modes, and a full-size frame
                        // would be decoded whole for the free version's mark and in the editor.
                        .setResolutionStrategy(PHOTO_STRATEGY).build(),
                )
                .setCaptureMode(ImageCapture.CAPTURE_MODE_MAXIMIZE_QUALITY)
                .setJpegQuality(95)
            if (raw && rawSupported(info)) builder.setOutputFormat(ImageCapture.OUTPUT_FORMAT_RAW)
            builder.build().also { imageCapture = it }
        } else {
            val quality = video.quality.takeIf { it in qualities } ?: qualities.firstOrNull() ?: Quality.FHD
            val recorder = Recorder.Builder()
                .setQualitySelector(QualitySelector.from(quality, FallbackStrategy.lowerQualityOrHigherThan(quality)))
                .build()
            VideoCapture.Builder(recorder)
                .setDynamicRange(if (video.hdr && hdrSupported) DynamicRange.HLG_10_BIT else DynamicRange.SDR)
                .setVideoStabilizationEnabled(video.stabilization)
                .setTargetFrameRate(Range(video.fps, video.fps))
                .setMirrorMode(MirrorMode.MIRROR_MODE_ON_FRONT_ONLY)
                .build().also { videoCapture = it }
        }

        fun group(withAnalysis: Boolean) = UseCaseGroup.Builder().apply {
            addUseCase(preview)
            addUseCase(primary)
            if (withAnalysis) addUseCase(analysis)
            if (mode == CaptureMode.VIDEO && markVideo) addEffect(markEffect)
        }.build()

        camera = try {
            provider.bindToLifecycle(owner, selector, group(withAnalysis = true))
        } catch (e: IllegalArgumentException) {
            // Some phones cannot run analysis next to 4K video; the histogram is then hidden.
            AppLog.warning("Binding without analysis: ${e.message}", AppLog.Category.CAMERA)
            provider.unbindAll()
            provider.bindToLifecycle(owner, selector, group(withAnalysis = false))
        }
        caps = readCaps(info, qualities, hdrSupported)
        AppLog.info("Camera bound: ${if (front) "front" else "back"} ${mode.name.lowercase()}, ${describe(caps!!)}", AppLog.Category.CAMERA)
        return lenses(provider)
    }

    fun unbind() {
        recording?.stop(); recording = null
        provider?.unbindAll()
        camera = null
    }

    /** Final clean-up when the screen's model goes away. */
    fun release() {
        unbind()
        analysisExecutor.shutdown()
        effectThread.quitSafely()
    }

    private fun rawSupported(info: androidx.camera.core.CameraInfo): Boolean = runCatching {
        ImageCapture.getImageCaptureCapabilities(info).supportedOutputFormats.contains(ImageCapture.OUTPUT_FORMAT_RAW)
    }.getOrDefault(false)

    private fun readCaps(info: androidx.camera.core.CameraInfo, qualities: List<Quality>, hdr: Boolean): CameraCaps {
        val c2 = Camera2CameraInfo.from(info)
        val capabilities = c2.getCameraCharacteristic(CameraCharacteristics.REQUEST_AVAILABLE_CAPABILITIES) ?: intArrayOf()
        val focal = c2.getCameraCharacteristic(CameraCharacteristics.LENS_INFO_AVAILABLE_FOCAL_LENGTHS)?.firstOrNull()
        val sensor = c2.getCameraCharacteristic(CameraCharacteristics.SENSOR_INFO_PHYSICAL_SIZE)
        val focal35 = if (focal != null && sensor != null) {
            val diagonal = sqrt(sensor.width * sensor.width + sensor.height * sensor.height)
            (focal * 43.27f / diagonal).roundToInt()
        } else null
        val exposure = info.exposureState
        val zoom = info.zoomState.value
        return CameraCaps(
            manualSensor = capabilities.contains(CameraMetadata.REQUEST_AVAILABLE_CAPABILITIES_MANUAL_SENSOR),
            isoRange = c2.getCameraCharacteristic(CameraCharacteristics.SENSOR_INFO_SENSITIVITY_RANGE),
            exposureRangeNs = c2.getCameraCharacteristic(CameraCharacteristics.SENSOR_INFO_EXPOSURE_TIME_RANGE),
            minFocusDiopters = c2.getCameraCharacteristic(CameraCharacteristics.LENS_INFO_MINIMUM_FOCUS_DISTANCE) ?: 0f,
            fNumber = (c2.getCameraCharacteristic(CameraCharacteristics.LENS_INFO_AVAILABLE_APERTURES)?.firstOrNull() ?: 1.8f).toDouble(),
            focal35mm = focal35,
            facePriority = (c2.getCameraCharacteristic(CameraCharacteristics.CONTROL_AVAILABLE_SCENE_MODES) ?: intArrayOf())
                .contains(CameraMetadata.CONTROL_SCENE_MODE_FACE_PRIORITY),
            awbModes = (c2.getCameraCharacteristic(CameraCharacteristics.CONTROL_AWB_AVAILABLE_MODES) ?: intArrayOf()).toSet(),
            evRange = exposure.exposureCompensationRange,
            evStep = exposure.exposureCompensationStep.toDouble(),
            zoomRange = (zoom?.minZoomRatio ?: 1f)..(zoom?.maxZoomRatio ?: 1f),
            rawSupported = rawSupported(info),
            qualities = qualities,
            hdrSupported = hdr,
            frameRates = info.supportedFrameRateRanges.filter { it.lower == it.upper }.map { it.upper }.distinct().sorted()
                .ifEmpty { listOf(30) },
            stabilizationSupported = runCatching { Recorder.getVideoCapabilities(info).isStabilizationSupported }.getOrDefault(false),
        )
    }

    private fun describe(c: CameraCaps) =
        "manual sensor ${c.manualSensor}, ISO ${c.isoRange}, RAW ${c.rawSupported}, HDR video ${c.hdrSupported}, fps ${c.frameRates}, zoom ${c.zoomRange}"

    /** Back lenses as zoom steps (0.6×, 1×, tele) from the physical cameras' focal lengths, plus front. */
    private fun lenses(provider: ProcessCameraProvider): List<LensOption> {
        val list = mutableListOf<LensOption>()
        runCatching {
            val back = provider.getCameraInfo(CameraSelector.DEFAULT_BACK_CAMERA)
            val zoom = back.zoomState.value
            val minZoom = zoom?.minZoomRatio ?: 1f
            val maxZoom = zoom?.maxZoomRatio ?: 1f
            val mainFocal = Camera2CameraInfo.from(back)
                .getCameraCharacteristic(CameraCharacteristics.LENS_INFO_AVAILABLE_FOCAL_LENGTHS)?.firstOrNull()
            val teleRatios = back.physicalCameraInfos.mapNotNull { physical ->
                val f = Camera2CameraInfo.from(physical)
                    .getCameraCharacteristic(CameraCharacteristics.LENS_INFO_AVAILABLE_FOCAL_LENGTHS)?.firstOrNull()
                if (f != null && mainFocal != null && mainFocal > 0) f / mainFocal else null
            }.filter { it > 1.5f && it <= maxZoom }.map { (it * 2).roundToInt() / 2f }.distinct().sorted()
            if (minZoom < 0.95f) list += LensOption("ultra", label(minZoom), "ultraWide", minZoom)
            list += LensOption("wide", "1×", "wide", 1f)
            val teles = teleRatios.ifEmpty { if (maxZoom >= 2f) listOf(2f) else emptyList() }
            teles.forEach { list += LensOption("tele$it", label(it), "telephoto", it) }
        }
        if (runCatching { provider.hasCamera(CameraSelector.DEFAULT_FRONT_CAMERA) }.getOrDefault(false)) {
            list += LensOption("front", "Front", "front", 1f)
        }
        return list
    }

    private fun label(ratio: Float): String {
        val tenths = (ratio * 10).roundToInt()
        return if (tenths % 10 == 0) "${tenths / 10}×" else "${tenths / 10}.${tenths % 10}×"
    }

    // MARK: Controls

    fun setZoom(ratio: Float) { camera?.cameraControl?.setZoomRatio(ratio) }

    fun setExposureIndex(index: Int) { camera?.cameraControl?.setExposureCompensationIndex(index) }

    /** Sends the manual settings (or automatic where null) with every frame from now on. */
    fun apply(request: ManualRequest) {
        val control = camera?.cameraControl ?: return
        val builder = CaptureRequestOptions.Builder()
        if (request.iso != null && request.exposureNs != null) {
            builder.setCaptureRequestOption(CaptureRequest.CONTROL_AE_MODE, CameraMetadata.CONTROL_AE_MODE_OFF)
            builder.setCaptureRequestOption(CaptureRequest.SENSOR_SENSITIVITY, request.iso)
            builder.setCaptureRequestOption(CaptureRequest.SENSOR_EXPOSURE_TIME, request.exposureNs)
            builder.setCaptureRequestOption(CaptureRequest.SENSOR_FRAME_DURATION, CaptureRules.frameDurationNs(request.exposureNs, boundFps))
        }
        if (request.focusDiopters != null) {
            builder.setCaptureRequestOption(CaptureRequest.CONTROL_AF_MODE, CameraMetadata.CONTROL_AF_MODE_OFF)
            builder.setCaptureRequestOption(CaptureRequest.LENS_FOCUS_DISTANCE, request.focusDiopters)
        }
        if (request.awbMode != null) {
            builder.setCaptureRequestOption(CaptureRequest.CONTROL_AWB_MODE, request.awbMode)
        }
        if (request.facePriority) {
            builder.setCaptureRequestOption(CaptureRequest.CONTROL_MODE, CameraMetadata.CONTROL_MODE_USE_SCENE_MODE)
            builder.setCaptureRequestOption(CaptureRequest.CONTROL_SCENE_MODE, CameraMetadata.CONTROL_SCENE_MODE_FACE_PRIORITY)
        }
        Camera2CameraControl.from(control).setCaptureRequestOptions(builder.build())
    }

    /** Tap to focus and meter, as in the system camera. */
    fun focus(previewView: PreviewView, x: Float, y: Float, autoFocus: Boolean) {
        val control = camera?.cameraControl ?: return
        val point = previewView.meteringPointFactory.createPoint(x, y)
        val flags = if (autoFocus) FocusMeteringAction.FLAG_AF or FocusMeteringAction.FLAG_AE else FocusMeteringAction.FLAG_AE
        control.startFocusAndMetering(
            FocusMeteringAction.Builder(point, flags).setAutoCancelDuration(5, java.util.concurrent.TimeUnit.SECONDS).build(),
        )
    }

    // MARK: Photos

    /** Takes a photo into a private file; the caller marks (free) and saves it. */
    fun takePhoto(rotation: Int, onDone: (File?, String, String?) -> Unit) {
        val capture = imageCapture ?: return onDone(null, "", "The camera is not ready.")
        capture.targetRotation = rotation
        val isRaw = capture.outputFormat == ImageCapture.OUTPUT_FORMAT_RAW
        val folder = File(context.cacheDir, "capture").apply { mkdirs() }
        val file = File(folder, MediaSaver.newName() + if (isRaw) ".dng" else ".jpg")
        val options = ImageCapture.OutputFileOptions.Builder(file).build()
        capture.takePicture(options, main, object : ImageCapture.OnImageSavedCallback {
            override fun onImageSaved(output: ImageCapture.OutputFileResults) =
                onDone(file, if (isRaw) "image/x-adobe-dng" else "image/jpeg", null)

            override fun onError(exception: ImageCaptureException) {
                AppLog.error("Photo failed: ${exception.message}", AppLog.Category.PHOTO)
                onDone(null, "", exception.message ?: "The photo could not be taken.")
            }
        })
    }

    // MARK: Video

    sealed interface RecordingEvent {
        data object Started : RecordingEvent
        data class Progress(val seconds: Double) : RecordingEvent
        data class Finished(val uri: Uri?, val problem: String?, val storageFull: Boolean = false) : RecordingEvent
    }

    @SuppressLint("MissingPermission")
    fun startRecording(rotation: Int, audio: Boolean, muted: Boolean, onEvent: (RecordingEvent) -> Unit): Boolean {
        val capture = videoCapture ?: return false
        capture.targetRotation = rotation
        val output = MediaStoreOutputOptions.Builder(context.contentResolver, MediaStore.Video.Media.EXTERNAL_CONTENT_URI)
            .setContentValues(MediaSaver.videoValues(MediaSaver.newName() + ".mp4"))
            .build()
        var pending = capture.output.prepareRecording(context, output)
        if (audio) pending = pending.withAudioEnabled()
        recording = pending.start(main) { event ->
            when (event) {
                is VideoRecordEvent.Start -> onEvent(RecordingEvent.Started)
                is VideoRecordEvent.Status -> onEvent(RecordingEvent.Progress(event.recordingStats.recordedDurationNanos / 1e9))
                is VideoRecordEvent.Finalize -> {
                    val uri = event.outputResults.outputUri.takeIf { it != Uri.EMPTY }
                    // These end a recording early but still leave a playable file.
                    val kept = event.error in setOf(
                        VideoRecordEvent.Finalize.ERROR_NONE, VideoRecordEvent.Finalize.ERROR_SOURCE_INACTIVE,
                        VideoRecordEvent.Finalize.ERROR_DURATION_LIMIT_REACHED, VideoRecordEvent.Finalize.ERROR_FILE_SIZE_LIMIT_REACHED,
                        VideoRecordEvent.Finalize.ERROR_INSUFFICIENT_STORAGE,
                    )
                    if (!kept) AppLog.error("Recording ended with error ${event.error}: ${event.cause?.message}", AppLog.Category.VIDEO)
                    onEvent(RecordingEvent.Finished(
                        if (kept) uri else null,
                        if (kept) null else (event.cause?.message ?: "error ${event.error}"),
                        storageFull = event.error == VideoRecordEvent.Finalize.ERROR_INSUFFICIENT_STORAGE,
                    ))
                    recording = null
                }
                else -> Unit
            }
        }
        if (muted) recording?.mute(true)
        return true
    }

    fun setMuted(muted: Boolean) { recording?.mute(muted) }

    fun stopRecording() { recording?.stop() }

    // MARK: Readings and analysis

    /** True while autofocus is still searching (read from every frame). */
    @Volatile var focusSearching = false
        private set

    private val captureCallback = object : CameraCaptureSession.CaptureCallback() {
        override fun onCaptureCompleted(session: CameraCaptureSession, request: CaptureRequest, result: TotalCaptureResult) {
            focusSearching = when (result.get(CaptureResult.CONTROL_AF_STATE)) {
                CaptureResult.CONTROL_AF_STATE_ACTIVE_SCAN, CaptureResult.CONTROL_AF_STATE_PASSIVE_SCAN -> true
                else -> false
            }
            val now = SystemClock.elapsedRealtime()
            if (now - lastReadingAt < 100) return
            lastReadingAt = now
            val iso = result.get(CaptureResult.SENSOR_SENSITIVITY) ?: return
            val exposure = result.get(CaptureResult.SENSOR_EXPOSURE_TIME) ?: return
            val gains = result.get(CaptureResult.COLOR_CORRECTION_GAINS)
            val kelvin = gains?.let { MeterMath.kelvinFromGains(it.red.toDouble(), it.blue.toDouble()) } ?: 5500.0
            val focus = result.get(CaptureResult.LENS_FOCUS_DISTANCE) ?: 0f
            onReading(Reading(iso, exposure, kelvin, focus))
        }
    }

    private val analyzer = ImageAnalysis.Analyzer { image ->
        try {
            val plane = image.planes[0]
            val buffer = plane.buffer
            val size = buffer.remaining()
            if (lumaBuffer.size < size) lumaBuffer = ByteArray(size)
            val bytes = lumaBuffer
            buffer.get(bytes, 0, size)
            onStats(FrameMath.stats(bytes, image.width, image.height, plane.rowStride))
            val kind = overlayKind
            val now = SystemClock.elapsedRealtime()
            if (kind == OverlayKind.NONE) {
                if (lastOverlayAt != 0L) { lastOverlayAt = 0L; onOverlay(null) }
            } else if (CaptureRules.overlayDue(now, lastOverlayAt)) {
                lastOverlayAt = now
                val (pixels, w, h) = FrameMath.overlay(
                    bytes, image.width, image.height, plane.rowStride, image.imageInfo.rotationDegrees,
                    peaking = kind == OverlayKind.PEAKING,
                )
                overlayIndex = 1 - overlayIndex
                val target = overlayBitmaps[overlayIndex]?.takeIf { it.width == w && it.height == h }
                    ?: Bitmap.createBitmap(w, h, Bitmap.Config.ARGB_8888).also { overlayBitmaps[overlayIndex] = it }
                target.setPixels(pixels, 0, w, 0, 0, w, h)
                onOverlay(target)
            }
        } catch (e: Exception) {
            AppLog.warning("Analysis frame skipped: ${e.message}", AppLog.Category.CAMERA)
        } finally {
            image.close()
        }
    }

    // MARK: Free version: live mark on video frames

    private var markCache: Pair<Int, Bitmap>? = null

    private val markEffect: OverlayEffect by lazy {
        OverlayEffect(CameraEffect.VIDEO_CAPTURE, 0, Handler(effectThread.looper)) { error ->
            AppLog.error("Video mark failed: ${error.message}", AppLog.Category.VIDEO)
        }.apply {
            setOnDrawListener { frame ->
                val canvas = frame.overlayCanvas
                canvas.drawColor(Color.TRANSPARENT, PorterDuff.Mode.CLEAR)
                val size = frame.size
                val rotation = frame.rotationDegrees
                val (w, h) = WatermarkRenderer.uprightSize(size.width, size.height, rotation)
                val layout = WatermarkLayout.forPicture(w, h)
                val mark = markCache?.takeIf { it.first == layout.markHeight }?.second
                    ?: WatermarkRenderer.markBitmap(layout.markHeight).also { markCache = layout.markHeight to it }
                canvas.save()
                canvas.concat(WatermarkRenderer.uprightToBuffer(size.width, size.height, rotation))
                WatermarkRenderer.drawCentred(canvas, mark, layout, w, h)
                canvas.restore()
                true
            }
        }
    }

    companion object {
        /** Nearest of [values] to [target]. */
        fun nearest(values: List<Int>, target: Int): Int? = values.minByOrNull { abs(it - target) }

        val PHOTO_STRATEGY = ResolutionStrategy(Size(4000, 3000), ResolutionStrategy.FALLBACK_RULE_CLOSEST_LOWER_THEN_HIGHER)
    }
}
