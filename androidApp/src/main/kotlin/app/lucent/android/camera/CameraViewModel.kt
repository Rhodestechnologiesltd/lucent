package app.lucent.android.camera

import android.Manifest
import android.app.Application
import android.content.Context
import android.content.pm.PackageManager
import android.graphics.Bitmap
import android.hardware.camera2.CameraMetadata
import android.net.Uri
import android.os.Environment
import android.os.PowerManager
import android.os.StatFs
import android.view.OrientationEventListener
import android.view.Surface
import androidx.camera.video.Quality
import androidx.camera.view.PreviewView
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.core.content.ContextCompat
import androidx.lifecycle.AndroidViewModel
import androidx.lifecycle.LifecycleOwner
import androidx.lifecycle.viewModelScope
import app.lucent.android.log.AppLog
import app.lucent.android.logic.FrameStats
import app.lucent.android.logic.MeterMath
import app.lucent.android.media.MediaSaver
import app.lucent.android.pro.BillingManager
import app.lucent.android.pro.WatermarkRenderer
import app.lucent.android.session.SessionLibrary
import app.lucent.core.capabilities.ValueRange
import app.lucent.core.exposure.ExposureMath
import app.lucent.core.exposure.ShutterStop
import app.lucent.core.scenes.PriorityLimit
import app.lucent.core.scenes.SceneEngine
import app.lucent.core.scenes.SceneProfile
import app.lucent.core.scenes.SceneProfiles
import app.lucent.core.suggest.SceneSnapshot
import app.lucent.core.suggest.Suggestion
import app.lucent.core.suggest.SuggestionAction
import app.lucent.core.suggest.SuggestionEngine
import app.lucent.core.suggest.SuggestionTracker
import app.lucent.core.video.VideoPreset
import app.lucent.core.video.VideoPresets
import app.lucent.core.video.VideoRules
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import java.io.File
import java.util.Calendar
import kotlin.math.abs
import kotlin.math.roundToInt

enum class CameraStatus { STARTING, RUNNING, NEEDS_PERMISSION, FAILED }
enum class RecordingPhase { IDLE, STARTING, RECORDING, SAVING }
enum class Control { FOCUS, ISO, SHUTTER, EV, WB }
enum class Source { AUTO, MANUAL, SCENE }
enum class PaywallReason { ONBOARDING, MANUAL_CONTROLS, RAW, HDR_VIDEO, WATERMARK, SETTINGS }

data class Chip(val title: String, val value: String, val badge: String, val available: Boolean)

/** The Android camera's state and rules (the counterpart of the iOS CameraModel). */
class CameraViewModel(app: Application) : AndroidViewModel(app) {
    private val context: Context get() = getApplication()
    private val prefs = app.getSharedPreferences("lucent", Context.MODE_PRIVATE)

    val engine = CameraEngine(app)
    val sessions = SessionLibrary(app)

    // MARK: State

    var status by mutableStateOf(CameraStatus.STARTING); private set
    var mode by mutableStateOf(runCatching { CaptureMode.valueOf(prefs.getString("mode", "PHOTO")!!) }.getOrDefault(CaptureMode.PHOTO)); private set
    var lenses by mutableStateOf(listOf<LensOption>()); private set
    var selectedLens by mutableStateOf<LensOption?>(null); private set
    var caps by mutableStateOf<CameraCaps?>(null); private set
    var reading by mutableStateOf<Reading?>(null); private set
    var stats by mutableStateOf<FrameStats?>(null); private set
    var overlay by mutableStateOf<Bitmap?>(null); private set
    var switching by mutableStateOf(false); private set
    var capturing by mutableStateOf(false); private set

    var raw by mutableStateOf(prefs.getBoolean("raw", false)); private set
    var video by mutableStateOf(loadVideo()); private set

    var manual by mutableStateOf(ManualRequest()); private set
    var exposureSource by mutableStateOf(Source.AUTO); private set
    var focusSource by mutableStateOf(Source.AUTO); private set
    var wbSource by mutableStateOf(Source.AUTO); private set
    var evSource by mutableStateOf(Source.AUTO); private set
    var evIndex by mutableStateOf(0); private set
    var wbPreset by mutableStateOf<Int?>(null); private set
    var selectedControl by mutableStateOf(Control.ISO)

    var activeProfileId by mutableStateOf(prefs.getString("profile", null)); private set
    var activePresetId by mutableStateOf(prefs.getString("preset", null)); private set
    var priorityLimit by mutableStateOf<PriorityLimit?>(null); private set

    var showLevel by mutableStateOf(prefs.getBoolean("level", false)); private set
    var peaking by mutableStateOf(false); private set
    var falseColor by mutableStateOf(false); private set
    var roll by mutableStateOf(0.0); private set

    var phase by mutableStateOf(RecordingPhase.IDLE); private set
    var recordedSeconds by mutableStateOf(0.0); private set
    var minutesLeft by mutableStateOf<Int?>(null); private set
    var micMuted by mutableStateOf(false); private set
    val hasMicrophone: Boolean
        get() = ContextCompat.checkSelfPermission(context, Manifest.permission.RECORD_AUDIO) == PackageManager.PERMISSION_GRANTED

    var message by mutableStateOf<String?>(null)
    var thermalWarning by mutableStateOf(false); private set

    var suggestionsOn by mutableStateOf(prefs.getBoolean("suggestions", true)); private set
    var suggestion by mutableStateOf<Suggestion?>(null); private set
    private val tracker = SuggestionTracker()

    var currentSession by mutableStateOf(sessions.current); private set
    var sessionRevision by mutableStateOf(0); private set
    private var savedCount = 0

    var isPro by mutableStateOf(BillingManager.state.value.isPro); private set

    /** Full screen by default; "Show whole photo" shows the exact frame instead. */
    var fullScreen by mutableStateOf(prefs.getBoolean("fullscreen", true)); private set
    /** The PRO panel (readouts and dial). Free users get the paywall instead. */
    /** Clean by default: the pro panel appears only on a tap and hides when the camera is left. */
    var proControls by mutableStateOf(false); private set
    /** Bumped by every touch on the panel; the screen closes the panel 5 s after the last one. */
    var panelActivity by mutableStateOf(0); private set

    fun notePanelActivity() { panelActivity++ }

    /** Closes the panel after a quiet spell. Peaking and false colour stay on until the user turns
     *  the panel off with the sliders button, or leaves the camera. */
    fun closeProPanelWhenIdle() { proControls = false }

    @JvmName("updateFullScreen")
    fun setFullScreen(on: Boolean) { fullScreen = on; prefs.edit().putBoolean("fullscreen", on).apply() }

    fun toggleProControls() {
        if (!proControls && !requirePro(PaywallReason.MANUAL_CONTROLS)) return
        proControls = !proControls
        if (!proControls) hideProOverlays()
    }

    /** Volume buttons, as in the system camera. */
    fun shutterPressed() { if (mode == CaptureMode.PHOTO) takePhoto() else toggleRecording() }
    var paywallRequest by mutableStateOf<PaywallReason?>(null)

    val isRecordingBusy get() = phase != RecordingPhase.IDLE
    val isFront get() = selectedLens?.isFront == true
    val scenes: List<SceneProfile> get() = SceneProfiles.builtIns
    val presets: List<VideoPreset> get() = VideoPresets.all

    // MARK: Lifecycle

    private var owner: LifecycleOwner? = null
    private var previewView: PreviewView? = null
    private var priorityJob: Job? = null
    /** One rebind at a time: quick mode, lens or format changes queue rather than overlap. */
    private val bindLock = Mutex()
    /** False while the camera screen is off screen: the loops below then idle. */
    private var foreground = true
    private var thermalListener: PowerManager.OnThermalStatusChangedListener? = null
    private var thermalPaused = false
    private var rotation = Surface.ROTATION_0
    private val orientation = object : OrientationEventListener(app) {
        override fun onOrientationChanged(degrees: Int) {
            if (degrees == ORIENTATION_UNKNOWN) return
            rotation = when (degrees) {
                in 45 until 135 -> Surface.ROTATION_270
                in 135 until 225 -> Surface.ROTATION_180
                in 225 until 315 -> Surface.ROTATION_90
                else -> Surface.ROTATION_0
            }
        }
    }
    private val level = LevelMonitor(app) { r -> roll = r }

    init {
        engine.onReading = { r -> viewModelScope.launch { reading = r } }
        engine.onStats = { s -> viewModelScope.launch { stats = s } }
        engine.onOverlay = { b -> viewModelScope.launch { overlay = b } }
        sessions.onChange = { viewModelScope.launch { currentSession = sessions.current; sessionRevision++ } }
        viewModelScope.launch {
            BillingManager.state.collect { billing ->
                if (billing.isPro != isPro) {
                    isPro = billing.isPro
                    if (!billing.isPro) { enforceFreeTier(); proControls = false; hideProOverlays() }
                    if (status == CameraStatus.RUNNING && !isRecordingBusy) rebind()
                }
            }
        }
        viewModelScope.launch {
            while (isActive) {
                delay(500)
                if (foreground && !thermalPaused) evaluateSuggestion()
            }
        }
        runCatching {
            val power = app.getSystemService(Context.POWER_SERVICE) as PowerManager
            val listener = PowerManager.OnThermalStatusChangedListener { s -> onThermal(s) }
            power.addThermalStatusListener(ContextCompat.getMainExecutor(app), listener)
            thermalListener = listener
        }
    }

    /** The camera screen is on screen with its preview. */
    fun attach(owner: LifecycleOwner, view: PreviewView) {
        this.owner = owner
        previewView = view
        orientation.enable()
        if (showLevel) level.start()
        viewModelScope.launch { rebind() }
    }

    /** Severe: overlays and suggestions pause. Emergency: a recording is ended cleanly so the file is kept. */
    private fun onThermal(status: Int) {
        thermalWarning = status >= PowerManager.THERMAL_STATUS_SEVERE
        val pause = status >= PowerManager.THERMAL_STATUS_SEVERE
        if (pause != thermalPaused) {
            thermalPaused = pause
            engine.overlayKind = if (pause) OverlayKind.NONE else currentOverlay()
        }
        if (status >= PowerManager.THERMAL_STATUS_EMERGENCY && isRecordingBusy) {
            AppLog.warning("Recording stopped: phone too hot (thermal status $status)", AppLog.Category.VIDEO)
            stopRecording()
            message = "Recording stopped because the phone is too hot. The video was saved."
        }
        if (thermalWarning) AppLog.warning("Phone is hot (thermal status $status)", AppLog.Category.CAMERA)
    }

    fun onCameraOpened() {
        foreground = true
        sessions.noteCameraOpened()
        currentSession = sessions.current
        // Back from Settings with the camera now allowed.
        if (status == CameraStatus.NEEDS_PERMISSION && cameraPermitted) viewModelScope.launch { rebind() }
    }

    /** The camera permission was just granted. */
    fun onPermissionGranted() { viewModelScope.launch { rebind() } }

    fun onCameraLeft() {
        foreground = false
        if (proControls) { proControls = false; hideProOverlays() }
        if (isRecordingBusy) stopRecording()
        sessions.noteLeftCamera()
    }

    fun onPermissionMissing() { status = CameraStatus.NEEDS_PERMISSION }

    override fun onCleared() {
        orientation.disable()
        level.stop()
        thermalListener?.let { l ->
            runCatching { (context.getSystemService(Context.POWER_SERVICE) as PowerManager).removeThermalStatusListener(l) }
        }
        engine.release()
    }

    private val cameraPermitted: Boolean
        get() = ContextCompat.checkSelfPermission(context, Manifest.permission.CAMERA) == PackageManager.PERMISSION_GRANTED

    private suspend fun rebind() = bindLock.withLock { rebindLocked() }

    private suspend fun rebindLocked() {
        val owner = owner ?: return
        val view = previewView ?: return
        if (!cameraPermitted) { status = CameraStatus.NEEDS_PERMISSION; return }
        switching = true
        try {
            val front = selectedLens?.isFront == true
            val found = engine.bind(owner, view, mode, front, raw && isPro, effectiveVideo(), markVideo = !isPro)
            lenses = found
            caps = engine.caps
            val chosen = selectedLens?.let { s -> found.firstOrNull { it.key == s.key } }
                ?: found.firstOrNull { it.kind == "wide" } ?: found.firstOrNull()
            selectedLens = chosen
            if (chosen != null && !chosen.isFront) engine.setZoom(chosen.zoomRatio)
            status = CameraStatus.RUNNING
            restoreSettings()
            updateStorage()
        } catch (e: Exception) {
            AppLog.error("Camera failed to start: ${e.message}", AppLog.Category.CAMERA)
            status = CameraStatus.FAILED
            message = "The camera could not start. Close other camera apps and try again."
        } finally {
            switching = false
        }
    }

    /** After a rebind: the scene or preset, EV, white balance and manual values come back. */
    private fun restoreSettings() {
        engine.overlayKind = currentOverlay()
        if (mode == CaptureMode.PHOTO) applyProfile(activeProfileId, quiet = true)
        else applyVideoPreset(activePresetId, quiet = true, rebind = false)
    }

    // MARK: Lenses and modes

    fun select(lens: LensOption) {
        if (switching) return
        // While recording, back lenses change by zoom (the file continues); the front camera
        // would need a new camera, so it waits until the recording ends.
        if (isRecordingBusy && (lens.isFront || isFront)) return
        val wasFront = isFront
        selectedLens = lens
        if (lens.isFront != wasFront) viewModelScope.launch { rebind() } else engine.setZoom(lens.zoomRatio)
        AppLog.info("Lens: ${lens.label}", AppLog.Category.CAMERA)
    }

    fun flip() {
        val target = if (isFront) lenses.firstOrNull { it.kind == "wide" } else lenses.firstOrNull { it.isFront }
        target?.let { select(it) }
    }

    @JvmName("updateMode")
    fun setMode(newMode: CaptureMode) {
        if (newMode == mode || isRecordingBusy || switching || capturing) return
        mode = newMode
        prefs.edit().putString("mode", newMode.name).apply()
        cancelPriority()
        viewModelScope.launch { rebind() }
    }

    // MARK: Pro

    private fun requirePro(reason: PaywallReason): Boolean {
        if (isPro) return true
        paywallRequest = reason
        return false
    }

    /** Free version settings: no RAW, no manual exposure, focus or white balance, SDR video. */
    fun enforceFreeTier() {
        if (exposureSource == Source.MANUAL) manual = manual.copy(iso = null, exposureNs = null).also { exposureSource = Source.AUTO }
        if (focusSource == Source.MANUAL) manual = manual.copy(focusDiopters = null).also { focusSource = Source.AUTO }
        if (wbSource == Source.MANUAL) { manual = manual.copy(awbMode = null); wbPreset = null; wbSource = Source.AUTO }
        engine.apply(manual)
    }

    private fun effectiveVideo(): VideoConfig = if (isPro) video else video.copy(hdr = false)

    fun toggleRaw() {
        if (!raw && !requirePro(PaywallReason.RAW)) return
        if (caps?.rawSupported != true) { message = "This camera does not offer RAW to other apps."; return }
        raw = !raw
        prefs.edit().putBoolean("raw", raw).apply()
        viewModelScope.launch { rebind() }
    }

    // MARK: Manual controls

    val isoStops: List<Double>
        get() = caps?.isoRange?.let { ExposureMath.isoStopsWithin(ValueRange(it.lower.toDouble(), it.upper.toDouble())) }.orEmpty()

    val shutterStops: List<ShutterStop>
        get() {
            val r = caps?.exposureRangeNs ?: return emptyList()
            // Video frames cannot be longer than one frame.
            val longest = if (mode == CaptureMode.VIDEO) minOf(r.upper / 1e9, 1.0 / video.fps) else minOf(r.upper / 1e9, 1.0)
            return ExposureMath.shutterStopsWithin(ValueRange(r.lower / 1e9, maxOf(longest, r.lower / 1e9)))
        }

    val manualAvailable get() = caps?.manualSensor == true && caps?.isoRange != null && caps?.exposureRangeNs != null

    fun setIso(iso: Double) {
        if (!requirePro(PaywallReason.MANUAL_CONTROLS) || !manualAvailable) return
        cancelPriority()
        val exposure = manual.exposureNs ?: reading?.exposureNs ?: 16_666_666L
        manual = manual.copy(iso = iso.roundToInt(), exposureNs = exposure)
        exposureSource = Source.MANUAL
        engine.apply(manual)
    }

    fun setShutter(seconds: Double) {
        if (!requirePro(PaywallReason.MANUAL_CONTROLS) || !manualAvailable) return
        cancelPriority()
        val iso = manual.iso ?: reading?.iso ?: 100
        manual = manual.copy(iso = iso, exposureNs = (seconds * 1e9).toLong())
        exposureSource = Source.MANUAL
        engine.apply(manual)
    }

    fun setFocus(diopters: Float) {
        if (!requirePro(PaywallReason.MANUAL_CONTROLS) || caps?.manualFocus != true) return
        manual = manual.copy(focusDiopters = diopters.coerceIn(0f, caps!!.minFocusDiopters))
        focusSource = Source.MANUAL
        engine.apply(manual)
    }

    fun setWhiteBalance(presetIndex: Int) {
        if (!requirePro(PaywallReason.MANUAL_CONTROLS)) return
        val mode = awbModeFor(presetIndex) ?: run { message = "This camera does not offer that white balance."; return }
        wbPreset = presetIndex
        manual = manual.copy(awbMode = mode)
        wbSource = Source.MANUAL
        engine.apply(manual)
    }

    /** Exposure compensation is free (scenes and suggestions use it). */
    fun setEv(ev: Double, source: Source = Source.MANUAL) {
        val c = caps ?: return
        if (c.evStep <= 0) return
        val index = (ev / c.evStep).roundToInt().coerceIn(c.evRange.lower, c.evRange.upper)
        evIndex = index
        evSource = if (index == 0) Source.AUTO else source
        engine.setExposureIndex(index)
    }

    fun setAuto(control: Control) {
        when (control) {
            Control.ISO, Control.SHUTTER -> { cancelPriority(); manual = manual.copy(iso = null, exposureNs = null); exposureSource = Source.AUTO }
            Control.FOCUS -> { manual = manual.copy(focusDiopters = null); focusSource = Source.AUTO }
            Control.WB -> { manual = manual.copy(awbMode = null); wbPreset = null; wbSource = Source.AUTO }
            Control.EV -> setEv(0.0, Source.AUTO)
        }
        engine.apply(manual)
    }

    private fun awbModeFor(index: Int): Int? {
        val wanted = when (index) {
            0 -> CameraMetadata.CONTROL_AWB_MODE_INCANDESCENT
            1 -> CameraMetadata.CONTROL_AWB_MODE_FLUORESCENT
            2 -> CameraMetadata.CONTROL_AWB_MODE_DAYLIGHT
            3 -> CameraMetadata.CONTROL_AWB_MODE_CLOUDY_DAYLIGHT
            else -> CameraMetadata.CONTROL_AWB_MODE_SHADE
        }
        return wanted.takeIf { caps?.awbModes?.contains(it) == true }
    }

    fun chip(control: Control): Chip {
        val r = reading
        fun badge(s: Source) = when (s) { Source.AUTO -> "A"; Source.MANUAL -> "M"; Source.SCENE -> "P" }
        return when (control) {
            Control.ISO -> Chip("ISO", (manual.iso ?: r?.iso)?.toString() ?: "—", badge(exposureSource), manualAvailable)
            Control.SHUTTER -> Chip("SHUTTER", (manual.exposureNs ?: r?.exposureNs)?.let { ExposureMath.formatShutter(it / 1e9) } ?: "—", badge(exposureSource), manualAvailable)
            Control.EV -> Chip("EV", ExposureMath.formatEv(evIndex * (caps?.evStep ?: 0.0)), badge(evSource), manual.iso == null)
            Control.WB -> Chip("WB", wbPreset?.let { MeterMath.whiteBalancePresets[it].first } ?: r?.let { "≈${(it.kelvin / 50).roundToInt() * 50}K" } ?: "—", badge(wbSource), true)
            Control.FOCUS -> Chip("FOCUS", manual.focusDiopters?.let { if (it < 0.05f) "∞" else "${(100 / it).roundToInt()} cm" } ?: "AF", badge(focusSource), caps?.manualFocus == true)
        }
    }

    // MARK: Scenes (photo)

    fun applyProfile(id: String?, quiet: Boolean = false) {
        cancelPriority()
        manual = ManualRequest(focusDiopters = manual.focusDiopters)
        exposureSource = Source.AUTO; wbSource = Source.AUTO; wbPreset = null
        setEv(0.0, Source.AUTO)
        activeProfileId = id
        prefs.edit().putString("profile", id).apply()
        val profile = id?.let { SceneProfiles.builtIn(it) }
        if (profile == null) { engine.apply(manual); return }
        profile.exposureBiasEv?.let { setEv(it, Source.SCENE) }
        profile.whiteBalanceKelvin?.let { k ->
            val index = MeterMath.whiteBalancePresets.indices.minByOrNull { abs(MeterMath.whiteBalancePresets[it].second - k) }
            index?.let { i -> awbModeFor(i)?.let { m -> wbPreset = i; manual = manual.copy(awbMode = m); wbSource = Source.SCENE } }
        }
        if (profile.faceDrivenExposure && caps?.facePriority == true) manual = manual.copy(facePriority = true)
        engine.apply(manual)
        // Handheld limit for this lens (Night at 3× and above holds a faster shutter); Action may
        // slow towards 1/250 s in dim light instead of going dark.
        val focal = caps?.focal35mm?.let { it * (selectedLens?.zoomRatio ?: 1f).toDouble() }
        SceneEngine.heldShutter(profile, false, focal)?.let {
            startPriority(it, profile.maxIso, quiet, SceneEngine.dimLightShutter(profile))
        }
        if (!quiet) AppLog.info("Scene: ${profile.name}", AppLog.Category.CAMERA)
    }

    // MARK: Video presets and settings

    fun applyVideoPreset(id: String?, quiet: Boolean = false, rebind: Boolean = true) {
        cancelPriority()
        manual = ManualRequest(focusDiopters = manual.focusDiopters)
        exposureSource = Source.AUTO
        setEv(0.0, Source.AUTO)
        activePresetId = id
        prefs.edit().putString("preset", id).apply()
        val preset = presets.firstOrNull { it.presetId == id }
        if (preset == null) { engine.apply(manual); return }
        val c = caps
        var next = video
        preset.frameRates.firstOrNull { c?.frameRates?.contains(it) == true }?.let { next = next.copy(fps = it) }
        preset.stabilization.firstOrNull()?.let { next = next.copy(stabilization = it != "off" && c?.stabilizationSupported == true) }
        preset.exposureBiasEv?.let { setEv(it, Source.SCENE) }
        if (preset.faceDrivenExposure && c?.facePriority == true) manual = manual.copy(facePriority = true)
        engine.apply(manual)
        if (next != video && rebind) {
            video = next
            saveVideo()
            viewModelScope.launch { rebind() }   // the preset is applied again after the rebind
            return
        }
        preset.shutterAngle?.let { angle -> startPriority(VideoRules.shutterForAngle(angle, video.fps), preset.maxIso, quiet) }
        if (!quiet) AppLog.info("Video preset: ${preset.name}", AppLog.Category.VIDEO)
    }

    fun applyVideoConfig(config: VideoConfig) {
        if (config.hdr && !video.hdr && !requirePro(PaywallReason.HDR_VIDEO)) return
        if (isRecordingBusy) return
        video = config
        saveVideo()
        viewModelScope.launch { rebind() }
    }

    private fun loadVideo(): VideoConfig {
        val q = when (prefs.getString("video.quality", "UHD")) { "FHD" -> Quality.FHD; "HD" -> Quality.HD; else -> Quality.UHD }
        return VideoConfig(q, prefs.getInt("video.fps", 30), prefs.getBoolean("video.hdr", false), prefs.getBoolean("video.stab", true))
    }

    private fun saveVideo() {
        prefs.edit()
            .putString("video.quality", when (video.quality) { Quality.FHD -> "FHD"; Quality.HD -> "HD"; else -> "UHD" })
            .putInt("video.fps", video.fps).putBoolean("video.hdr", video.hdr).putBoolean("video.stab", video.stabilization)
            .apply()
    }

    // MARK: Shutter priority (scenes that hold a shutter speed while ISO follows the light)

    /** Shutter slower than the scene's own because of dim light (shown on screen), or null. */
    var dimLightShutter by mutableStateOf<Double?>(null); private set

    private fun startPriority(preferredShutter: Double, maxIso: Double?, quiet: Boolean, dimLimit: Double? = null) {
        var heldShutter = preferredShutter
        dimLightShutter = null
        val c = caps
        if (c == null || !manualAvailable) {
            if (!quiet) message = "This lens does not allow manual exposure, so the scene uses automatic exposure."
            return
        }
        val isoRange = ValueRange(c.isoRange!!.lower.toDouble(), c.isoRange.upper.toDouble())
        val shutterRange = ValueRange(c.exposureRangeNs!!.lower / 1e9, c.exposureRangeNs.upper / 1e9)
        priorityJob = viewModelScope.launch {
            var r = reading
            while (r == null && isActive) { delay(100); r = reading }
            val start = r ?: return@launch
            var step = SceneEngine.startingExposure(start.iso.toDouble(), start.shutterSeconds, heldShutter, isoRange, shutterRange, maxIso)
            exposureSource = Source.SCENE
            while (isActive) {
                if (!foreground) { delay(400); continue }
                manual = manual.copy(iso = step.iso.roundToInt(), exposureNs = (step.shutterSeconds * 1e9).toLong())
                engine.apply(manual)
                priorityLimit = step.limit
                delay(400)
                val tone = stats?.meanTone ?: continue
                step = SceneEngine.nextExposure(step.iso, step.shutterSeconds, heldShutter, MeterMath.meterOffset(tone), isoRange, shutterRange, maxIso)
                val adapted = SceneEngine.adaptHeld(heldShutter, preferredShutter, dimLimit, step, isoRange, maxIso)
                if (abs(adapted - heldShutter) > heldShutter * 0.01) {
                    heldShutter = adapted
                    dimLightShutter = adapted.takeIf { it > preferredShutter * 1.1 }
                    AppLog.info("Scene shutter now 1/${(1 / adapted).roundToInt()} s for the light", AppLog.Category.CAMERA)
                }
            }
        }
    }

    private fun cancelPriority() {
        priorityJob?.cancel()
        priorityJob = null
        dimLightShutter = null
        priorityLimit = null
        if (exposureSource == Source.SCENE) { manual = manual.copy(iso = null, exposureNs = null); exposureSource = Source.AUTO }
    }

    // MARK: Monitoring

    fun setLevel(on: Boolean) {
        showLevel = on
        prefs.edit().putBoolean("level", on).apply()
        if (on) level.start() else level.stop()
    }

    @JvmName("updatePeaking")
    fun setPeaking(on: Boolean) {
        if (on && !requirePro(PaywallReason.MANUAL_CONTROLS)) return
        peaking = on; if (on) falseColor = false
        engine.overlayKind = currentOverlay()
    }

    @JvmName("updateFalseColor")
    fun setFalseColor(on: Boolean) {
        if (on && !requirePro(PaywallReason.MANUAL_CONTROLS)) return
        falseColor = on; if (on) peaking = false
        engine.overlayKind = currentOverlay()
    }

    fun hideProOverlays() { peaking = false; falseColor = false; engine.overlayKind = OverlayKind.NONE }

    private fun currentOverlay() = when {
        peaking -> OverlayKind.PEAKING
        falseColor -> OverlayKind.FALSE_COLOR
        else -> OverlayKind.NONE
    }

    fun focusAt(view: PreviewView, x: Float, y: Float) = engine.focus(view, x, y, autoFocus = manual.focusDiopters == null)

    // MARK: Photos

    fun takePhoto() {
        if (mode != CaptureMode.PHOTO || status != CameraStatus.RUNNING || capturing) return
        capturing = true
        // Focus still searching (just after a tap or a lens change): wait for it, at most 0.5 s.
        viewModelScope.launch {
            var waited = 0
            while (engine.focusSearching && waited < 5) { delay(100); waited++ }
            shoot()
        }
    }

    private fun shoot() {
        engine.takePhoto(rotation) { file, mime, problem ->
            capturing = false
            if (file == null) { message = problem; return@takePhoto }
            viewModelScope.launch {
                val saved = withContext(Dispatchers.IO) { finishPhoto(file, mime) }
                if (saved) {
                    savedCount++
                    message = "Saved · ${if (mime == "image/jpeg") "" else "RAW · "}$savedCount this session"
                } else {
                    message = "The photo could not be saved. Check free space."
                }
            }
        }
    }

    /** Free version: the mark is drawn in before the photo reaches the gallery. */
    private fun finishPhoto(file: File, mime: String): Boolean {
        var toSave = file
        if (!isPro && mime == "image/jpeg") {
            val marked = WatermarkRenderer.stampJpeg(file, File(file.parentFile, "marked-" + file.name))
            if (marked != null) toSave = marked else AppLog.warning("Watermark could not be added to a photo", AppLog.Category.PHOTO)
        }
        val name = file.nameWithoutExtension
        val uri = MediaSaver.savePhoto(context, toSave, mime, name + if (mime == "image/jpeg") ".jpg" else ".dng")
        if (uri != null) {
            sessions.addPhoto(uri, toSave)
            AppLog.info("Photo saved (${if (mime == "image/jpeg") "JPEG" else "RAW"}${if (toSave !== file) ", marked" else ""})", AppLog.Category.PHOTO)
        }
        file.delete(); if (toSave !== file) toSave.delete()
        return uri != null
    }

    // MARK: Video

    fun toggleRecording() {
        when (phase) {
            RecordingPhase.IDLE -> startRecording()
            RecordingPhase.STARTING, RecordingPhase.RECORDING -> stopRecording()
            RecordingPhase.SAVING -> Unit
        }
    }

    private fun startRecording() {
        if (mode != CaptureMode.VIDEO || status != CameraStatus.RUNNING || switching) return
        updateStorage()
        if ((minutesLeft ?: 99) < 1) {
            message = "Not enough free space to record. Free some space in Settings › Storage."
            return
        }
        phase = RecordingPhase.STARTING
        recordedSeconds = 0.0
        // Never record silence by surprise: say so before the recording starts.
        message = when {
            !hasMicrophone -> "Recording without sound: allow the microphone in Settings › Apps › Lucent."
            micMuted -> "Microphone is off for this recording. Tap the mic to record sound."
            else -> null
        }
        val started = engine.startRecording(rotation, hasMicrophone, micMuted) { event ->
            when (event) {
                CameraEngine.RecordingEvent.Started -> { phase = RecordingPhase.RECORDING; AppLog.info("Recording started ${effectiveVideo().summary}", AppLog.Category.VIDEO) }
                is CameraEngine.RecordingEvent.Progress -> recordedSeconds = event.seconds
                is CameraEngine.RecordingEvent.Finished -> {
                    phase = RecordingPhase.SAVING
                    viewModelScope.launch {
                        val uri = event.uri
                        if (uri != null) {
                            withContext(Dispatchers.IO) { sessions.addVideo(uri) }
                            message = if (event.storageFull) "Storage full: recording stopped. Video saved · ${duration(recordedSeconds)}"
                                else "Video saved · ${duration(recordedSeconds)}"
                        } else {
                            message = "Recording failed: ${event.problem}"
                        }
                        phase = RecordingPhase.IDLE
                        // Mute lasts for one recording only.
                        if (micMuted) setMicMuted(false)
                    }
                }
            }
        }
        if (!started) { phase = RecordingPhase.IDLE; message = "The camera is not ready to record." }
    }

    fun stopRecording() {
        if (phase == RecordingPhase.RECORDING || phase == RecordingPhase.STARTING) engine.stopRecording()
    }

    @JvmName("updateMicMuted")
    fun setMicMuted(muted: Boolean) {
        if (!hasMicrophone) return
        micMuted = muted
        engine.setMuted(muted)
        AppLog.info("Microphone ${if (muted) "muted" else "on"}${if (phase == RecordingPhase.RECORDING) " during recording" else ""}", AppLog.Category.VIDEO)
    }

    private fun updateStorage() {
        val free = runCatching { StatFs(Environment.getExternalStorageDirectory().path).availableBytes }.getOrNull() ?: return
        val v = effectiveVideo()
        minutesLeft = VideoRules.minutesLeft(free, VideoRules.estimatedMegabytesPerMinute(v.height, v.fps, if (v.hdr) "hevc" else "h264"))
    }

    // MARK: Suggestions

    fun setSuggestions(on: Boolean) {
        suggestionsOn = on
        prefs.edit().putBoolean("suggestions", on).apply()
        if (!on) suggestion = null
    }

    private fun evaluateSuggestion() {
        if (!suggestionsOn || status != CameraStatus.RUNNING || isRecordingBusy || switching) {
            suggestion = tracker.update(null, System.currentTimeMillis()); return
        }
        val r = reading ?: return
        val s = stats
        val snapshot = SceneSnapshot(
            iso = r.iso.toDouble(), shutterSeconds = r.shutterSeconds, fNumber = caps?.fNumber ?: 1.8, kelvin = r.kelvin,
            exposureBias = evIndex * (caps?.evStep ?: 0.0),
            highlightsClipped = s?.highlightsClipped, shadowsClipped = s?.shadowsClipped,
            darkShare = s?.bins?.let { SceneSnapshot.darkShare(it) },
            hour = Calendar.getInstance().get(Calendar.HOUR_OF_DAY),
            isVideo = mode == CaptureMode.VIDEO, isFrontCamera = isFront,
            isManualExposure = exposureSource == Source.MANUAL,
            activeSceneId = if (mode == CaptureMode.VIDEO) activePresetId else activeProfileId,
        )
        suggestion = tracker.update(SuggestionEngine.suggest(snapshot), System.currentTimeMillis())
    }

    fun applySuggestion(s: Suggestion) {
        tracker.dismiss(s.id, System.currentTimeMillis())
        suggestion = null
        AppLog.info("Suggestion applied: ${s.id}", AppLog.Category.CAMERA)
        when (val a = s.action) {
            is SuggestionAction.SceneProfile -> applyProfile(a.id)
            is SuggestionAction.VideoPreset -> applyVideoPreset(a.id)
            is SuggestionAction.ExposureBias -> setEv(evIndex * (caps?.evStep ?: 0.0) + a.step)
        }
    }

    fun dismissSuggestion(s: Suggestion) {
        tracker.dismiss(s.id, System.currentTimeMillis())
        suggestion = null
    }

    // MARK: Looks (used by the editor)

    val looksFolder: File get() = File(context.filesDir, "looks").apply { mkdirs() }
    var looks by mutableStateOf(listLooks()); private set

    private fun listLooks() = (File(context.filesDir, "looks").listFiles() ?: emptyArray())
        .filter { it.extension.equals("cube", true) }.sortedBy { it.name.lowercase() }

    fun importLook(uri: Uri, name: String) {
        viewModelScope.launch(Dispatchers.IO) {
            val target = File(looksFolder, name.substringAfterLast('/').let { if (it.endsWith(".cube", true)) it else "$it.cube" })
            val ok = runCatching {
                context.contentResolver.openInputStream(uri)?.use { input -> target.outputStream().use { input.copyTo(it) } }
                app.lucent.core.looks.CubeParser.parse(target.readText())
            }.isSuccess
            if (!ok) target.delete()
            withContext(Dispatchers.Main) {
                looks = listLooks()
                message = if (ok) "Look added: ${target.nameWithoutExtension}" else "That file is not a valid .cube look."
            }
        }
    }

    fun deleteLook(file: File) { file.delete(); looks = listLooks() }

    companion object {
        fun duration(seconds: Double): String {
            val s = seconds.roundToInt()
            return "%d:%02d".format(s / 60, s % 60)
        }
    }
}