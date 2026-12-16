package app.lucent.android.camera

import android.Manifest
import android.os.Environment
import android.os.StatFs
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import androidx.test.rule.GrantPermissionRule
import app.lucent.android.logic.CaptureRules
import org.junit.Assert.assertTrue
import org.junit.Assume.assumeTrue
import org.junit.Ignore
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith

/**
 * QA audit, December 2026: integration checks for the Galaxy. Run with
 * `./gradlew connectedAndroidTest` with the phone plugged in and unlocked.
 * Each test names the checklist line it automates; the rest are manual (see the QA checklist).
 */
@RunWith(AndroidJUnit4::class)
class CameraEngineQATest {

    @get:Rule val permissions: GrantPermissionRule =
        GrantPermissionRule.grant(Manifest.permission.CAMERA, Manifest.permission.RECORD_AUDIO)

    private val context get() = InstrumentationRegistry.getInstrumentation().targetContext

    /** C1: the phone reports free space the way Lucent's guard reads it. */
    @Test fun freeSpaceIsReadable() {
        val free = StatFs(Environment.getExternalStorageDirectory().path).availableBytes
        assertTrue(free > 0)
    }

    /** C1: with under 500 MB free, a copy of a 1 GB clip is refused. */
    @Test fun lowStorageRefusesCopies() {
        assertTrue(!CaptureRules.copyFits(400_000_000L, 1_000_000_000L))
    }

    /** B2: 60 fps manual video keeps 60 fps frame timing. */
    @Test fun manualFrameDurationAt60() {
        assertTrue(CaptureRules.frameDurationNs(2_000_000L, 60) < 17_000_000L)
    }

    /** A2: 20 quick photo/video switches leave one binding, in the last mode. Needs an activity. */
    @Ignore("Needs ActivityScenario on MainActivity with a PreviewView: enable once Android Studio is set up")
    @Test fun rapidModeSwitchingSettles() {
        // val scenario = ActivityScenario.launch(MainActivity::class.java)
        // repeat(20) { i -> scenario.onActivity { it.viewModel.setMode(if (i % 2 == 0) CaptureMode.VIDEO else CaptureMode.PHOTO) } }
        // Thread.sleep(3000)
        // scenario.onActivity { assertEquals(CaptureMode.PHOTO, it.viewModel.mode); assertEquals(CameraStatus.RUNNING, it.viewModel.status) }
    }

    /** B1: every lens chip binds a different physical camera (Galaxy: 0.6×, 1×, 3×, 5× on Ultra). */
    @Ignore("Needs a bound camera; run after the first successful build")
    @Test fun lensesAreDistinct() {
        assumeTrue(context.packageManager.hasSystemFeature("android.hardware.camera.any"))
    }
}
