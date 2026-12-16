package app.lucent.core.capabilities

/**
 * A platform-neutral description of what this phone's cameras can really do.
 *
 * Each platform fills it in from its own APIs (AVFoundation on iOS, Camera2 characteristics on
 * Android) in milestone M1. Everything else in the shared core decides what to offer from this
 * model, so a control is never shown as adjustable unless the hardware reported it.
 */
data class DeviceCapabilities(
    val platform: Platform,
    val model: String,
    val osVersion: String,
    /** Android only: INFO_SUPPORTED_HARDWARE_LEVEL. Null on iOS. */
    val androidHardwareLevel: AndroidHardwareLevel? = null,
    val lenses: List<LensInfo>,
    val manual: ManualControls,
) {
    /** Full manual needs both ISO and shutter control; anything less runs Lucent in Assist mode. */
    val tier: CaptureTier
        get() = if (manual.iso != null && manual.shutterSeconds != null) CaptureTier.FULL_MANUAL else CaptureTier.ASSIST

    /**
     * Back lenses the picker may offer. Physical lenses are preferred because they never switch
     * on their own. If the phone exposes no physical back lens (common on some Android phones),
     * the logical camera is offered instead and flagged with [LensInfo.mayAutoSwitch].
     * Front cameras are never part of this list.
     */
    val selectableLenses: List<LensInfo>
        get() {
            val back = lenses.filter { it.kind != LensKind.FRONT }
            return back.filter { it.isPhysical }.ifEmpty { back }
        }

    fun lens(cameraId: String): LensInfo? = lenses.firstOrNull { it.cameraId == cameraId }
}

enum class Platform { IOS, ANDROID }

enum class CaptureTier { FULL_MANUAL, ASSIST }

enum class AndroidHardwareLevel { LEGACY, LIMITED, FULL, LEVEL_3, EXTERNAL }

enum class LensKind { ULTRA_WIDE, WIDE, TELEPHOTO, FRONT, LOGICAL, OTHER }

/**
 * How trustworthy a focus distance is.
 * iOS reports a 0–1 lens position, not a distance, so iOS lenses use [LENS_POSITION_ONLY].
 * Android reports LENS_INFO_FOCUS_DISTANCE_CALIBRATION.
 */
enum class FocusCalibration { LENS_POSITION_ONLY, UNCALIBRATED, APPROXIMATE, CALIBRATED }

data class LensInfo(
    /** AVCaptureDevice.uniqueID on iOS; the (physical) camera ID on Android. */
    val cameraId: String,
    val kind: LensKind,
    val isPhysical: Boolean,
    /** 35 mm-equivalent focal length, if the platform reports enough to compute it. */
    val focalLength35mm: Double? = null,
    /** Fixed aperture of the lens; phones cannot change it. */
    val fNumber: Double? = null,
    /** Closest focus distance in millimetres, if reported. */
    val minFocusDistanceMm: Double? = null,
    val supportsManualFocus: Boolean,
    val focusCalibration: FocusCalibration,
    val supportsRaw: Boolean,
    /** This lens's own manual ranges; they differ per lens (e.g. ISO 54 vs 15 minimum). */
    val manual: ManualControls? = null,
) {
    /** A logical or virtual camera may change lenses by itself; the UI must say so. */
    val mayAutoSwitch: Boolean get() = !isPhysical

    /** Show focus in metres only when the platform calibrated it. */
    val showsMetricFocus: Boolean get() = focusCalibration == FocusCalibration.CALIBRATED
}

/** Each range is null when the control is not available on this device. */
data class ManualControls(
    val iso: ValueRange? = null,
    val shutterSeconds: ValueRange? = null,
    val exposureBiasEv: ValueRange? = null,
    val whiteBalanceKelvin: ValueRange? = null,
    /** iOS isFaceDrivenAutoExposureEnabled, or Android CONTROL_MAX_REGIONS_AE > 0. */
    val faceDrivenExposure: Boolean = false,
)

data class ValueRange(val min: Double, val max: Double) {
    init {
        require(min <= max) { "min ($min) must not exceed max ($max)" }
    }

    operator fun contains(value: Double): Boolean = value in min..max

    fun clamp(value: Double): Double = value.coerceIn(min, max)
}
