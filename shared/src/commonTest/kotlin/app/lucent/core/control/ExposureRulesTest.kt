package app.lucent.core.control

import app.lucent.core.capabilities.CaptureTier
import app.lucent.core.capabilities.DeviceCapabilities
import app.lucent.core.capabilities.FocusCalibration
import app.lucent.core.capabilities.LensInfo
import app.lucent.core.capabilities.LensKind
import app.lucent.core.capabilities.ManualControls
import app.lucent.core.capabilities.Platform
import app.lucent.core.capabilities.ValueRange
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNull
import kotlin.test.assertSame
import kotlin.test.assertTrue

class ExposureRulesTest {

    private val wide = LensInfo(
        cameraId = "wide", kind = LensKind.WIDE, isPhysical = true, focalLength35mm = 24.0, fNumber = 1.78,
        supportsManualFocus = true, focusCalibration = FocusCalibration.LENS_POSITION_ONLY, supportsRaw = true,
    )

    private val fullManual = DeviceCapabilities(
        platform = Platform.IOS, model = "test", osVersion = "26",
        lenses = listOf(wide),
        manual = ManualControls(
            iso = ValueRange(50.0, 6400.0),
            shutterSeconds = ValueRange(1.0 / 16000, 1.0),
            exposureBiasEv = ValueRange(-8.0, 8.0),
            whiteBalanceKelvin = ValueRange(2000.0, 10000.0),
        ),
    )

    // A LIMITED-level Android phone: compensation only.
    private val assistOnly = DeviceCapabilities(
        platform = Platform.ANDROID, model = "test", osVersion = "17",
        lenses = listOf(wide.copy(cameraId = "0", kind = LensKind.LOGICAL, isPhysical = false)),
        manual = ManualControls(exposureBiasEv = ValueRange(-2.0, 2.0)),
    )

    @Test
    fun initialStateReflectsHardware() {
        val full = ExposureRules.initial(fullManual)
        assertEquals(ControlMode.AUTO, full.iso.mode)
        assertEquals(ControlMode.AUTO, full.whiteBalanceKelvin.mode)

        val assist = ExposureRules.initial(assistOnly)
        assertEquals(ControlMode.UNAVAILABLE, assist.iso.mode)
        assertEquals(ControlMode.UNAVAILABLE, assist.shutterSeconds.mode)
        assertEquals(ControlMode.AUTO, assist.exposureBiasEv.mode)
        assertEquals(CaptureTier.ASSIST, assistOnly.tier)
        assertEquals(CaptureTier.FULL_MANUAL, fullManual.tier)
    }

    @Test
    fun unsupportedControlIsRejectedAndStateUnchanged() {
        val start = ExposureRules.initial(assistOnly)
        val outcome = ExposureRules.setIso(start, assistOnly, 800.0)
        assertEquals(Rejection.UNSUPPORTED_ON_DEVICE, outcome.rejection)
        assertSame(start, outcome.controls)
    }

    @Test
    fun settingIsoPinsShutterAtMeteredValue() {
        val metered = ExposureRules.reportApplied(ExposureRules.initial(fullManual), iso = 160.0, shutterSeconds = 1.0 / 120)
        val outcome = ExposureRules.setIso(metered, fullManual, 400.0)
        assertNull(outcome.rejection)
        assertEquals(ControlMode.MANUAL, outcome.controls.iso.mode)
        assertEquals(400.0, outcome.controls.iso.requested)
        assertEquals(ControlMode.MANUAL, outcome.controls.shutterSeconds.mode)
        assertEquals(1.0 / 120, outcome.controls.shutterSeconds.requested)
    }

    @Test
    fun manualShutterIsKeptWhenIsoChanges() {
        val start = ExposureRules.initial(fullManual)
        val withShutter = ExposureRules.setShutter(start, fullManual, 1.0 / 1000).controls
        val withIso = ExposureRules.setIso(withShutter, fullManual, 800.0).controls
        assertEquals(1.0 / 1000, withIso.shutterSeconds.requested)
        assertEquals(800.0, withIso.iso.requested)
    }

    @Test
    fun requestsAreClampedToDeviceRange() {
        val start = ExposureRules.initial(fullManual)
        assertEquals(6400.0, ExposureRules.setIso(start, fullManual, 102400.0).controls.iso.requested)
        assertEquals(1.0, ExposureRules.setShutter(start, fullManual, 30.0).controls.shutterSeconds.requested)
        assertEquals(10000.0, ExposureRules.setWhiteBalance(start, fullManual, 15000.0).controls.whiteBalanceKelvin.requested)
        assertEquals(-2.0, ExposureRules.setExposureBias(ExposureRules.initial(assistOnly), assistOnly, -5.0).controls.exposureBiasEv.requested)
    }

    @Test
    fun isoAndShutterReturnToAutoTogether() {
        val manual = ExposureRules.setIso(ExposureRules.initial(fullManual), fullManual, 400.0).controls
        val auto = ExposureRules.exposureToAuto(manual)
        assertEquals(ControlMode.AUTO, auto.iso.mode)
        assertEquals(ControlMode.AUTO, auto.shutterSeconds.mode)
        assertNull(auto.iso.requested)
    }

    @Test
    fun appliedValuesNeverRevealUnavailableControls() {
        val reported = ExposureRules.reportApplied(ExposureRules.initial(assistOnly), iso = 320.0)
        assertEquals(ControlMode.UNAVAILABLE, reported.iso.mode)
        assertNull(reported.iso.applied)
        assertFalse(reported.iso.isAdjustable)
    }

    @Test
    fun logicalCameraIsOfferedOnlyWhenNoPhysicalLensExists() {
        assertEquals(listOf("wide"), fullManual.selectableLenses.map { it.cameraId })
        val onlyLogical = assistOnly.selectableLenses.single()
        assertTrue(onlyLogical.mayAutoSwitch)
        val mixed = fullManual.copy(lenses = fullManual.lenses + wide.copy(cameraId = "virtual", kind = LensKind.LOGICAL, isPhysical = false))
        assertEquals(listOf("wide"), mixed.selectableLenses.map { it.cameraId })
    }

    @Test
    fun compensationIsInactiveOnceExposureIsManual() {
        val auto = ExposureRules.initial(fullManual)
        assertTrue(auto.exposureBiasActive)
        val manual = ExposureRules.setShutter(auto, fullManual, 1.0 / 500).controls
        assertFalse(manual.exposureBiasActive)
        assertTrue(ExposureRules.exposureToAuto(manual).exposureBiasActive)
    }

    @Test
    fun biasAndWhiteBalanceReturnToAuto() {
        val start = ExposureRules.initial(fullManual)
        val adjusted = ExposureRules.setWhiteBalance(
            ExposureRules.setExposureBias(start, fullManual, 1.0).controls, fullManual, 3200.0,
        ).controls
        assertEquals(ControlMode.MANUAL, adjusted.exposureBiasEv.mode)
        assertEquals(ControlMode.MANUAL, adjusted.whiteBalanceKelvin.mode)
        val reset = ExposureRules.whiteBalanceToAuto(ExposureRules.resetExposureBias(adjusted))
        assertEquals(ControlMode.AUTO, reset.exposureBiasEv.mode)
        assertNull(reset.exposureBiasEv.requested)
        assertEquals(ControlMode.AUTO, reset.whiteBalanceKelvin.mode)
        // Unavailable controls stay unavailable.
        val assist = ExposureRules.initial(assistOnly)
        assertEquals(ControlMode.UNAVAILABLE, ExposureRules.whiteBalanceToAuto(assist).whiteBalanceKelvin.mode)
    }

    @Test
    fun frontCamerasAreNeverSelectableBackLenses() {
        val withFront = fullManual.copy(
            lenses = fullManual.lenses + wide.copy(cameraId = "front", kind = LensKind.FRONT),
        )
        assertEquals(listOf("wide"), withFront.selectableLenses.map { it.cameraId })
    }
}
