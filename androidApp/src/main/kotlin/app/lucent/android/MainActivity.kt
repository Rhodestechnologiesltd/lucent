package app.lucent.android

import android.Manifest
import android.content.pm.PackageManager
import android.os.Bundle
import android.view.KeyEvent
import android.view.WindowManager
import androidx.activity.ComponentActivity
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.activity.result.contract.ActivityResultContracts
import androidx.activity.viewModels
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.darkColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.core.content.ContextCompat
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import androidx.lifecycle.compose.LocalLifecycleOwner
import app.lucent.android.camera.CameraViewModel
import app.lucent.android.camera.PaywallReason
import app.lucent.android.edit.EditorScreen
import app.lucent.android.pro.BillingManager
import app.lucent.android.pro.PaywallScreen
import app.lucent.android.session.SessionsScreen
import app.lucent.android.session.ViewerItem
import app.lucent.android.session.ViewerScreen
import app.lucent.android.ui.CameraScreen
import app.lucent.android.ui.Palette

class MainActivity : ComponentActivity() {
    private val vm: CameraViewModel by viewModels()

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge()
        window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        setContent {
            MaterialTheme(colorScheme = darkColorScheme(primary = Palette.ink, surface = Palette.surround, background = Palette.surround)) {
                LucentRoot(vm)
            }
        }
    }

    /** Volume buttons take a photo or start/stop recording, as in the system camera. */
    override fun onKeyDown(keyCode: Int, event: KeyEvent?): Boolean {
        if ((keyCode == KeyEvent.KEYCODE_VOLUME_UP || keyCode == KeyEvent.KEYCODE_VOLUME_DOWN) && event?.repeatCount == 0) {
            vm.shutterPressed()
            return true
        }
        return super.onKeyDown(keyCode, event)
    }
}

/** What is on screen. The camera stays underneath so it does not restart. */
private sealed interface Screen {
    data object Camera : Screen
    data class Viewer(val items: List<ViewerItem>, val start: Int) : Screen
    data object Sessions : Screen
    data class Editor(val item: ViewerItem, val from: Viewer) : Screen
}

@Composable
private fun LucentRoot(vm: CameraViewModel) {
    val context = LocalContext.current
    val prefs = remember { context.getSharedPreferences("lucent", 0) }
    var onboarded by remember { mutableStateOf(prefs.getBoolean("onboarded", false)) }
    var paywall by remember { mutableStateOf(if (onboarded) null else PaywallReason.ONBOARDING) }
    var screen by remember { mutableStateOf<Screen>(Screen.Camera) }
    var permissionsAsked by remember { mutableStateOf(false) }

    val cameraAllowed = ContextCompat.checkSelfPermission(context, Manifest.permission.CAMERA) == PackageManager.PERMISSION_GRANTED
    var permissionAnswered by remember { mutableStateOf(cameraAllowed) }
    val permissions = rememberLauncherForActivityResult(ActivityResultContracts.RequestMultiplePermissions()) { result ->
        permissionAnswered = true
        if (result[Manifest.permission.CAMERA] == true) vm.onPermissionGranted() else vm.onPermissionMissing()
    }

    // Camera and microphone are asked for after the first-launch paywall, never over it.
    LaunchedEffect(onboarded, paywall) {
        if (onboarded && paywall == null && !permissionsAsked && !cameraAllowed) {
            permissionsAsked = true
            permissions.launch(arrayOf(Manifest.permission.CAMERA, Manifest.permission.RECORD_AUDIO))
        }
    }

    // A session is one use of the camera: leaving Lucent ends it.
    val owner = LocalLifecycleOwner.current
    DisposableEffect(owner) {
        val observer = LifecycleEventObserver { _, event ->
            when (event) {
                Lifecycle.Event.ON_START -> vm.onCameraOpened()
                Lifecycle.Event.ON_STOP -> vm.onCameraLeft()
                Lifecycle.Event.ON_RESUME -> BillingManager.refresh()
                else -> Unit
            }
        }
        owner.lifecycle.addObserver(observer)
        onDispose { owner.lifecycle.removeObserver(observer) }
    }

    LaunchedEffect(vm.paywallRequest) {
        vm.paywallRequest?.let { paywall = it; vm.paywallRequest = null }
    }

    Box(Modifier.fillMaxSize()) {
        if (onboarded && permissionAnswered) {
            CameraScreen(
                vm,
                onOpenLatest = {
                    val session = vm.currentSession
                    screen = Screen.Viewer(session.shots.map { ViewerItem(session, it) }, 0)
                },
                onOpenSessions = { screen = Screen.Sessions },
                onPaywall = { paywall = it },
            )
        }
        when (val s = screen) {
            Screen.Camera -> Unit
            is Screen.Viewer -> ViewerScreen(vm, s.items, s.start, onClose = { screen = Screen.Camera },
                onShowAll = { screen = Screen.Sessions }, onEdit = { item -> screen = Screen.Editor(item, s) })
            Screen.Sessions -> SessionsScreen(vm, onOpen = { items, i -> screen = Screen.Viewer(items, i) }, onClose = { screen = Screen.Camera })
            is Screen.Editor -> EditorScreen(vm, s.item, onClose = { screen = s.from })
        }
        paywall?.let { reason ->
            PaywallScreen(reason) {
                paywall = null
                if (reason == PaywallReason.ONBOARDING) {
                    onboarded = true
                    prefs.edit().putBoolean("onboarded", true).apply()
                }
            }
        }
    }
}
