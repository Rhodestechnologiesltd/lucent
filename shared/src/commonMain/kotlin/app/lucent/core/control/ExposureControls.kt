package app.lucent.core.control

import app.lucent.core.capabilities.DeviceCapabilities
import app.lucent.core.capabilities.ValueRange

/** What the HUD shows next to every control. */
enum class ControlMode { AUTO, MANUAL, LOCKED, UNAVAILABLE }

/**
 * One control's state. [requested] is what the user asked for; [applied] is what the camera
 * reported back. They can differ (the hardware rounds or clamps), and the HUD shows [applied].
 */
data class Control(
    val mode: ControlMode,
    val requested: Double? = null,
    val applied: Double? = null,
) {
    val isAdjustable: Boolean get() = mode != ControlMode.UNAVAILABLE

    companion object {
        val Unavailable = Control(ControlMode.UNAVAILABLE)
        val Auto = Control(ControlMode.AUTO)
    }
}

data class ExposureControls(
    val iso: Control,
    val shutterSeconds: Control,
    val exposureBiasEv: Control,
    val whiteBalanceKelvin: Control,
) {
    /**
     * Exposure compensation only steers automatic exposure. Once ISO and shutter are manual it
     * has no effect on either platform, so the UI shows the light meter in its place.
     */
    val exposureBiasActive: Boolean
        get() = iso.mode != ControlMode.MANUAL && shutterSeconds.mode != ControlMode.MANUAL
}

enum class Rejection { UNSUPPORTED_ON_DEVICE }

data class ControlOutcome(val controls: ExposureControls, val rejection: Rejection? = null)

/**
 * The rules that decide how exposure controls change. Both apps run these same rules, so a
 * control behaves identically on iOS and Android.
 *
 * Key rule: neither platform lets an app set ISO without also fixing the shutter time
 * (AVCaptureDevice custom exposure takes both; Camera2 needs auto-exposure off for either).
 * So setting one of them pins the other at its currently metered value, and the HUD shows
 * both as Manual. Nothing changes silently.
 */
object ExposureRules {

    fun initial(caps: DeviceCapabilities): ExposureControls = ExposureControls(
        iso = autoOrUnavailable(caps.manual.iso),
        shutterSeconds = autoOrUnavailable(caps.manual.shutterSeconds),
        exposureBiasEv = autoOrUnavailable(caps.manual.exposureBiasEv),
        whiteBalanceKelvin = autoOrUnavailable(caps.manual.whiteBalanceKelvin),
    )

    fun setIso(state: ExposureControls, caps: DeviceCapabilities, iso: Double): ControlOutcome {
        val isoRange = caps.manual.iso
        val shutterRange = caps.manual.shutterSeconds
        if (isoRange == null || shutterRange == null) return ControlOutcome(state, Rejection.UNSUPPORTED_ON_DEVICE)
        return ControlOutcome(
            state.copy(
                iso = state.iso.copy(mode = ControlMode.MANUAL, requested = isoRange.clamp(iso)),
                shutterSeconds = pinned(state.shutterSeconds, shutterRange),
            ),
        )
    }

    fun setShutter(state: ExposureControls, caps: DeviceCapabilities, seconds: Double): ControlOutcome {
        val isoRange = caps.manual.iso
        val shutterRange = caps.manual.shutterSeconds
        if (isoRange == null || shutterRange == null) return ControlOutcome(state, Rejection.UNSUPPORTED_ON_DEVICE)
        return ControlOutcome(
            state.copy(
                shutterSeconds = state.shutterSeconds.copy(mode = ControlMode.MANUAL, requested = shutterRange.clamp(seconds)),
                iso = pinned(state.iso, isoRange),
            ),
        )
    }

    fun setExposureBias(state: ExposureControls, caps: DeviceCapabilities, ev: Double): ControlOutcome {
        val range = caps.manual.exposureBiasEv ?: return ControlOutcome(state, Rejection.UNSUPPORTED_ON_DEVICE)
        return ControlOutcome(
            state.copy(exposureBiasEv = state.exposureBiasEv.copy(mode = ControlMode.MANUAL, requested = range.clamp(ev))),
        )
    }

    fun setWhiteBalance(state: ExposureControls, caps: DeviceCapabilities, kelvin: Double): ControlOutcome {
        val range = caps.manual.whiteBalanceKelvin ?: return ControlOutcome(state, Rejection.UNSUPPORTED_ON_DEVICE)
        return ControlOutcome(
            state.copy(whiteBalanceKelvin = state.whiteBalanceKelvin.copy(mode = ControlMode.MANUAL, requested = range.clamp(kelvin))),
        )
    }

    /** ISO and shutter return to auto together, for the same reason they leave it together. */
    fun exposureToAuto(state: ExposureControls): ExposureControls = state.copy(
        iso = toAuto(state.iso),
        shutterSeconds = toAuto(state.shutterSeconds),
    )

    /** Exposure compensation back to 0 EV (automatic). */
    fun resetExposureBias(state: ExposureControls): ExposureControls =
        state.copy(exposureBiasEv = toAuto(state.exposureBiasEv))

    fun whiteBalanceToAuto(state: ExposureControls): ExposureControls =
        state.copy(whiteBalanceKelvin = toAuto(state.whiteBalanceKelvin))

    /** Records what the camera actually applied, as reported in each frame's metadata. */
    fun reportApplied(
        state: ExposureControls,
        iso: Double? = null,
        shutterSeconds: Double? = null,
        exposureBiasEv: Double? = null,
        whiteBalanceKelvin: Double? = null,
    ): ExposureControls = state.copy(
        iso = withApplied(state.iso, iso),
        shutterSeconds = withApplied(state.shutterSeconds, shutterSeconds),
        exposureBiasEv = withApplied(state.exposureBiasEv, exposureBiasEv),
        whiteBalanceKelvin = withApplied(state.whiteBalanceKelvin, whiteBalanceKelvin),
    )

    private fun autoOrUnavailable(range: ValueRange?): Control =
        if (range == null) Control.Unavailable else Control.Auto

    /** Fixes a control at its last metered value if it was automatic; manual values are kept. */
    private fun pinned(control: Control, range: ValueRange): Control =
        if (control.mode == ControlMode.MANUAL) control
        else control.copy(mode = ControlMode.MANUAL, requested = control.applied?.let(range::clamp))

    private fun toAuto(control: Control): Control =
        if (control.mode == ControlMode.UNAVAILABLE) control else control.copy(mode = ControlMode.AUTO, requested = null)

    private fun withApplied(control: Control, value: Double?): Control =
        if (value == null || control.mode == ControlMode.UNAVAILABLE) control else control.copy(applied = value)
}
