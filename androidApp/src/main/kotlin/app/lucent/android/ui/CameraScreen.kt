package app.lucent.android.ui

import android.graphics.BitmapFactory
import androidx.camera.view.PreviewView
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Cameraswitch
import androidx.compose.material.icons.filled.Mic
import androidx.compose.material.icons.filled.MicOff
import androidx.compose.material.icons.filled.MoreHoriz
import androidx.compose.material.icons.filled.PhotoLibrary
import androidx.compose.material.icons.filled.Tune
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.ui.platform.LocalContext
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.rotate
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.viewinterop.AndroidView
import androidx.lifecycle.compose.LocalLifecycleOwner
import app.lucent.android.camera.CameraStatus
import app.lucent.android.camera.CameraViewModel
import app.lucent.android.camera.CaptureMode
import app.lucent.android.camera.Control
import app.lucent.android.camera.PaywallReason
import app.lucent.android.camera.RecordingPhase
import app.lucent.android.logic.MeterMath
import app.lucent.core.scenes.PriorityLimit
import kotlinx.coroutines.delay
import kotlin.math.abs
import kotlin.math.roundToInt

enum class Sheet { SCENES, VIDEO, LOOKS, INFO }

@Composable
fun CameraScreen(
    vm: CameraViewModel,
    onOpenLatest: () -> Unit,
    onOpenSessions: () -> Unit,
    onPaywall: (PaywallReason) -> Unit,
) {
    val owner = LocalLifecycleOwner.current
    var previewView by remember { mutableStateOf<PreviewView?>(null) }
    var tap by remember { mutableStateOf<Offset?>(null) }
    var sheet by remember { mutableStateOf<Sheet?>(null) }

    Box(Modifier.fillMaxSize().background(Palette.surround)) {
        // The live picture: fills the screen, or the whole photo when chosen in ⋯.
        AndroidView(
            factory = { ctx ->
                PreviewView(ctx).apply {
                    implementationMode = PreviewView.ImplementationMode.COMPATIBLE
                    previewView = this
                    vm.attach(owner, this)
                }
            },
            update = { it.scaleType = if (vm.fullScreen) PreviewView.ScaleType.FILL_CENTER else PreviewView.ScaleType.FIT_CENTER },
            modifier = Modifier.fillMaxSize().pointerInput(Unit) {
                detectTapGestures { offset ->
                    previewView?.let { vm.focusAt(it, offset.x, offset.y) }
                    tap = offset
                }
            },
        )

        // Peaking or false colour, scaled like the preview (mirrored on the front camera).
        vm.overlay?.let { bitmap ->
            Image(
                bitmap.asImageBitmap(), contentDescription = null,
                contentScale = if (vm.fullScreen) ContentScale.Crop else ContentScale.Fit,
                modifier = Modifier.fillMaxSize().graphicsLayer { scaleX = if (vm.isFront) -1f else 1f },
            )
        }

        tap?.let { point ->
            Box(
                Modifier.offset { IntOffset((point.x - 36.dp.toPx()).roundToInt(), (point.y - 36.dp.toPx()).roundToInt()) }
                    .size(72.dp).border(1.5.dp, Palette.focus, RoundedCornerShape(4.dp)),
            )
            LaunchedEffect(point) { delay(1500); tap = null }
        }

        if (vm.showLevel && vm.status == CameraStatus.RUNNING) LevelGuide(vm.roll)

        // Recording only: a red frame round the picture.
        if (vm.phase == RecordingPhase.RECORDING) Box(Modifier.fillMaxSize().border(3.dp, Palette.record))

        Column(Modifier.fillMaxSize().statusBarsPadding().navigationBarsPadding()) {
            TopBar(vm, onMenu = { sheet = it }, onPaywall = onPaywall)
            Column(Modifier.padding(horizontal = 10.dp, vertical = 6.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                if (vm.proControls) vm.stats?.let { Histogram(it.bins, it.highlightsClipped, it.shadowsClipped) }
                if (vm.thermalWarning) WarningBanner("The phone is hot. Long 4K recording may stop; let it cool.")
                vm.dimLightShutter?.let { WarningBanner("Dim light: shutter slowed to 1/${(1 / it).roundToInt()} s to keep the picture bright.") }
                when (vm.priorityLimit) {
                    PriorityLimit.TOO_DARK -> WarningBanner("Too dark for this scene's shutter speed.")
                    PriorityLimit.TOO_BRIGHT -> WarningBanner("Too bright even at the fastest shutter.")
                    else -> Unit
                }
            }
            Spacer(Modifier.weight(1f))
            vm.message?.let { text ->
                Pill(text, Modifier.align(Alignment.CenterHorizontally).padding(bottom = 6.dp))
                LaunchedEffect(text) { delay(3500); if (vm.message == text) vm.message = null }
            }
            BottomControls(vm, onOpenLatest, onOpenSessions, onSheet = { sheet = it })
        }

        when (vm.status) {
            CameraStatus.NEEDS_PERMISSION -> CenterNote("Lensora needs the camera. Allow it in Settings › Apps › Lensora › Permissions.")
            CameraStatus.FAILED -> CenterNote(vm.message ?: "The camera could not start.")
            else -> Unit
        }
    }

    sheet?.let { which -> CameraSheet(which, vm, onDismiss = { sheet = null }, onPaywall = onPaywall) }
}

@Composable
private fun CenterNote(text: String) {
    Box(Modifier.fillMaxSize().background(Palette.surround.copy(alpha = 0.9f)), contentAlignment = Alignment.Center) {
        Text(text, color = Palette.ink, fontSize = 15.sp, modifier = Modifier.padding(32.dp))
    }
}

@Composable
private fun TopBar(vm: CameraViewModel, onMenu: (Sheet) -> Unit, onPaywall: (PaywallReason) -> Unit) {
    var menu by remember { mutableStateOf(false) }
    Row(Modifier.fillMaxWidth().height(52.dp).padding(horizontal = 8.dp), verticalAlignment = Alignment.CenterVertically) {
        if (vm.isRecordingBusy) {
            RecordingTally(vm)
        } else if (vm.proControls) {
            val parts = listOfNotNull(
                vm.selectedLens?.label, vm.caps?.focal35mm?.let { "$it mm" }, vm.caps?.fNumber?.let { "f/${(it * 10).roundToInt() / 10.0}" },
                if (vm.mode == CaptureMode.VIDEO) vm.video.summary else if (vm.raw) "RAW" else "JPEG",
            )
            Pill(parts.joinToString(" · "))
            if (vm.mode == CaptureMode.PHOTO) {
                Spacer(Modifier.width(6.dp))
                Pill(if (vm.raw) "RAW" else "JPEG", Modifier.clickable { vm.toggleRaw() }, color = if (vm.raw) Palette.onPlate else Palette.ink,
                    background = if (vm.raw) Palette.plate else Palette.scrim)
            }
        } else {
            val simple = if (vm.mode == CaptureMode.VIDEO) vm.video.summary else if (vm.raw && vm.isPro) "RAW" else null
            simple?.let { Pill(it) }
        }
        Spacer(Modifier.weight(1f))
        if (!vm.isRecordingBusy) {
            Box {
                RoundIcon(Icons.Filled.MoreHoriz, "More") { menu = true }
                DropdownMenu(expanded = menu, onDismissRequest = { menu = false }) {
                    DropdownMenuItem(text = { Text("Looks") }, onClick = { menu = false; onMenu(Sheet.LOOKS) })
                    DropdownMenuItem(text = { Text(check(vm.showLevel) + "Level guide") }, onClick = { vm.setLevel(!vm.showLevel) })
                    DropdownMenuItem(text = { Text(check(vm.peaking) + "Focus peaking" + proTag(vm)) }, onClick = { vm.setPeaking(!vm.peaking); menu = false })
                    DropdownMenuItem(text = { Text(check(vm.falseColor) + "False colour" + proTag(vm)) }, onClick = { vm.setFalseColor(!vm.falseColor); menu = false })
                    DropdownMenuItem(text = { Text(check(!vm.fullScreen) + "Show whole photo") }, onClick = { vm.setFullScreen(!vm.fullScreen) })
                    DropdownMenuItem(text = { Text(check(vm.suggestionsOn) + "Scene suggestions") }, onClick = { vm.setSuggestions(!vm.suggestionsOn) })
                    HorizontalDivider()
                    DropdownMenuItem(text = { Text("Camera info and logs") }, onClick = { menu = false; onMenu(Sheet.INFO) })
                    DropdownMenuItem(
                        text = { Text(if (vm.isPro) "Lensora Pro · Active" else "Lensora Pro · Remove watermark") },
                        onClick = { menu = false; onPaywall(if (vm.isPro) PaywallReason.SETTINGS else PaywallReason.WATERMARK) },
                    )
                }
            }
            RoundIcon(
                Icons.Filled.Tune, if (vm.proControls) "Hide pro controls" else "Show pro controls",
                tint = if (vm.proControls) Palette.onPlate else Palette.ink,
                background = if (vm.proControls) Palette.plate else Palette.scrim,
            ) { vm.toggleProControls() }
        }
    }
}

private fun check(on: Boolean) = if (on) "✓  " else "     "
private fun proTag(vm: CameraViewModel) = if (vm.isPro) "" else "  · Pro"

@Composable
private fun RecordingTally(vm: CameraViewModel) {
    var blink by remember { mutableStateOf(true) }
    LaunchedEffect(vm.phase) { while (true) { delay(500); blink = !blink } }
    Row(
        Modifier.clip(RoundedCornerShape(50)).background(Palette.scrim).padding(horizontal = 12.dp, vertical = 6.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Box(Modifier.size(9.dp).clip(CircleShape).background(Palette.record.copy(alpha = if (blink || vm.phase != RecordingPhase.RECORDING) 1f else 0.35f)))
        Spacer(Modifier.width(8.dp))
        Text(
            when (vm.phase) { RecordingPhase.STARTING -> "STARTING"; RecordingPhase.SAVING -> "SAVING"; else -> "REC" },
            color = Palette.record, fontSize = 13.sp, fontWeight = FontWeight.Bold,
        )
        if (vm.phase == RecordingPhase.RECORDING) {
            Spacer(Modifier.width(8.dp))
            Text(CameraViewModel.duration(vm.recordedSeconds), color = Palette.ink, fontSize = 13.sp, fontFamily = FontFamily.Monospace, fontWeight = FontWeight.SemiBold)
        }
        if (vm.micMuted) { Spacer(Modifier.width(8.dp)); Icon(Icons.Filled.MicOff, "Microphone muted", tint = Palette.warning, modifier = Modifier.size(14.dp)) }
    }
    vm.minutesLeft?.let { left ->
        Spacer(Modifier.width(8.dp))
        if (left < 10) Pill("⚠ $left min left", color = Palette.onPlate, background = Palette.warning) else Pill("$left min left")
    }
}

@Composable
private fun BottomControls(vm: CameraViewModel, onOpenLatest: () -> Unit, onOpenSessions: () -> Unit, onSheet: (Sheet) -> Unit) {
    Column(Modifier.fillMaxWidth().padding(bottom = 8.dp), verticalArrangement = Arrangement.spacedBy(8.dp), horizontalAlignment = Alignment.CenterHorizontally) {
        val suggestion = vm.suggestion
        if (suggestion != null && vm.suggestionsOn && !vm.isRecordingBusy) {
            SuggestionCard(suggestion, onApply = { vm.applySuggestion(suggestion) }, onDismiss = { vm.dismissSuggestion(suggestion) })
        }
        if (vm.proControls) {
            val context = LocalContext.current
            // Any touch on the panel keeps it open; 5 s after the last one it closes by itself.
            // With TalkBack on it stays open: a timer would pull focus away.
            LaunchedEffect(vm.panelActivity) {
                delay(5_000)
                val a11y = context.getSystemService(android.content.Context.ACCESSIBILITY_SERVICE) as android.view.accessibility.AccessibilityManager
                if (!a11y.isTouchExplorationEnabled) vm.closeProPanelWhenIdle()
            }
            Box(Modifier.pointerInput(Unit) {
                awaitPointerEventScope {
                    while (true) {
                        awaitPointerEvent(androidx.compose.ui.input.pointer.PointerEventPass.Initial)
                        vm.notePanelActivity()
                    }
                }
            }) { ProPanel(vm) }
        } else if (vm.isRecordingBusy) {
            val parts = listOfNotNull(vm.video.summary, vm.presets.firstOrNull { it.presetId == vm.activePresetId }?.name,
                if (vm.micMuted) "Mic off" else null)
            Pill(parts.joinToString("  ·  "), color = Palette.quiet)
        }

        val stripItems = listOf("auto" to "Auto") + if (vm.mode == CaptureMode.VIDEO) vm.presets.map { it.presetId to shortPreset(it.name) }
        else vm.scenes.map { it.profileId to shortScene(it.name) }
        val active = (if (vm.mode == CaptureMode.VIDEO) vm.activePresetId else vm.activeProfileId) ?: "auto"
        SceneStrip(stripItems, active, enabled = !vm.isRecordingBusy, onSelect = { id ->
            val value = id.takeUnless { it == "auto" }
            if (vm.mode == CaptureMode.VIDEO) vm.applyVideoPreset(value) else vm.applyProfile(value)
        }, onMore = { onSheet(if (vm.mode == CaptureMode.VIDEO) Sheet.VIDEO else Sheet.SCENES) })

        Box(Modifier.fillMaxWidth().padding(horizontal = 20.dp)) {
            if (vm.mode == CaptureMode.VIDEO && vm.hasMicrophone) {
                RoundIcon(
                    if (vm.micMuted) Icons.Filled.MicOff else Icons.Filled.Mic, if (vm.micMuted) "Unmute microphone" else "Mute microphone",
                    modifier = Modifier.align(Alignment.CenterStart),
                    tint = if (vm.micMuted) Palette.onPlate else Palette.ink,
                    background = if (vm.micMuted) Palette.warning else Palette.scrim,
                ) { vm.setMicMuted(!vm.micMuted) }
            }
            Box(Modifier.align(Alignment.Center)) {
                ModeSwitch(vm.mode == CaptureMode.VIDEO, locked = vm.isRecordingBusy || vm.switching,
                    onPhoto = { vm.setMode(CaptureMode.PHOTO) }, onVideo = { vm.setMode(CaptureMode.VIDEO) })
            }
            if (vm.lenses.any { it.isFront }) {
                RoundIcon(Icons.Filled.Cameraswitch, if (vm.isFront) "Switch to back camera" else "Switch to front camera",
                    modifier = Modifier.align(Alignment.CenterEnd), enabled = !vm.isRecordingBusy) { vm.flip() }
            }
        }

        Row(Modifier.fillMaxWidth().padding(horizontal = 20.dp), verticalAlignment = Alignment.CenterVertically) {
            Box(Modifier.weight(1f)) { SessionThumbnail(vm, onOpenLatest, onOpenSessions) }
            if (vm.mode == CaptureMode.VIDEO) {
                RecordButton(recording = vm.isRecordingBusy, enabled = vm.status == CameraStatus.RUNNING && vm.phase != RecordingPhase.SAVING) { vm.toggleRecording() }
            } else {
                ShutterButton(enabled = vm.status == CameraStatus.RUNNING && !vm.capturing) { vm.takePhoto() }
            }
            Box(Modifier.weight(1f), contentAlignment = Alignment.CenterEnd) {
                if (!vm.isFront) {
                    LensPicker(vm.lenses.filterNot { it.isFront }.map { it.key to it.label }, vm.selectedLens?.key,
                        enabled = !vm.switching) { key -> vm.lenses.firstOrNull { it.key == key }?.let(vm::select) }
                }
            }
        }
    }
}

private fun shortScene(name: String) = when {
    name.startsWith("Snow") -> "Snow"
    name.startsWith("Action") -> "Action"
    name.contains("Night") -> "Night"
    name.startsWith("Backlit") -> "Backlit"
    else -> name
}

private fun shortPreset(name: String) = when (name) {
    "Snow / Beach" -> "Snow"; "Bright Sun" -> "Sun"; "Night / Dark" -> "Night"; else -> name
}

/** Like the system camera: the latest shot of this use of the camera, beside the shutter. */
@Composable
private fun SessionThumbnail(vm: CameraViewModel, onOpenLatest: () -> Unit, onOpenSessions: () -> Unit) {
    val session = vm.currentSession
    val shot = session.shots.firstOrNull()
    val image = remember(shot?.id, vm.sessionRevision) {
        shot?.let { s -> vm.sessions.thumbnail(session, s).takeIf { it.exists() }?.let { BitmapFactory.decodeFile(it.path)?.asImageBitmap() } }
    }
    Box(
        Modifier.size(48.dp).clickable(onClickLabel = "Session previews") { if (shot != null) onOpenLatest() else onOpenSessions() },
        contentAlignment = Alignment.Center,
    ) {
        Box(Modifier.size(42.dp).clip(RoundedCornerShape(8.dp)).background(Palette.scrim).border(1.dp, Palette.ink.copy(alpha = 0.8f), RoundedCornerShape(8.dp)),
            contentAlignment = Alignment.Center) {
            if (image != null) Image(image, null, contentScale = ContentScale.Crop, modifier = Modifier.fillMaxSize())
            else Icon(Icons.Filled.PhotoLibrary, null, tint = Palette.ink, modifier = Modifier.size(18.dp))
        }
    }
}

/** Readouts and the dial for the selected one (PRO). */
@Composable
private fun ProPanel(vm: CameraViewModel) {
    Column(Modifier.padding(horizontal = 8.dp).fillMaxWidth().clip(RoundedCornerShape(14.dp)).background(Palette.surround.copy(alpha = 0.72f)).padding(4.dp)) {
        Row(horizontalArrangement = Arrangement.spacedBy(4.dp)) {
            Control.entries.forEach { c ->
                ReadoutChip(vm.chip(c), vm.selectedControl == c, Modifier.weight(1f)) { vm.selectedControl = c }
            }
        }
        Row(Modifier.fillMaxWidth().padding(top = 4.dp), verticalAlignment = Alignment.CenterVertically) {
            val chip = vm.chip(vm.selectedControl)
            Text(
                "AUTO", fontSize = 12.sp, fontWeight = FontWeight.SemiBold,
                color = if (chip.badge == "A") Palette.onPlate else Palette.ink,
                modifier = Modifier.clip(RoundedCornerShape(8.dp)).background(if (chip.badge == "A") Palette.plate else Palette.scrim)
                    .clickable { vm.setAuto(vm.selectedControl) }.padding(horizontal = 10.dp, vertical = 10.dp),
            )
            Box(Modifier.weight(1f).padding(horizontal = 8.dp)) { Dial(vm) }
            Text(chip.value, style = ValueStyle, color = Palette.ink, modifier = Modifier.width(72.dp))
        }
    }
}

@Composable
private fun Dial(vm: CameraViewModel) {
    when (vm.selectedControl) {
        Control.ISO -> {
            val stops = vm.isoStops
            if (stops.isEmpty() || !vm.manualAvailable) return Text("Not available on this lens", color = Palette.quiet, fontSize = 12.sp)
            val current = (vm.manual.iso ?: vm.reading?.iso)?.toDouble() ?: stops.first()
            val index = stops.indices.minBy { abs(stops[it] - current) }
            RulerDial(stops.size, index, { vm.setIso(stops[it]) }, Modifier.fillMaxWidth()) { i -> if (i % 3 == 0) "" else null }
        }
        Control.SHUTTER -> {
            val stops = vm.shutterStops
            if (stops.isEmpty() || !vm.manualAvailable) return Text("Not available on this lens", color = Palette.quiet, fontSize = 12.sp)
            val current = (vm.manual.exposureNs ?: vm.reading?.exposureNs)?.let { it / 1e9 } ?: stops.last().seconds
            val index = stops.indices.minBy { abs(kotlin.math.ln(stops[it].seconds / current)) }
            RulerDial(stops.size, index, { vm.setShutter(stops[it].seconds) }, Modifier.fillMaxWidth()) { i -> if (i % 3 == 0) "" else null }
        }
        Control.EV -> {
            val caps = vm.caps ?: return
            val count = caps.evRange.upper - caps.evRange.lower + 1
            RulerDial(count, vm.evIndex - caps.evRange.lower, { vm.setEv((it + caps.evRange.lower) * caps.evStep) }, Modifier.fillMaxWidth()) { i ->
                if ((i + caps.evRange.lower) % 3 == 0) "" else null
            }
        }
        Control.WB -> {
            val presets = MeterMath.whiteBalancePresets
            RulerDial(presets.size, vm.wbPreset ?: 2, { vm.setWhiteBalance(it) }, Modifier.fillMaxWidth()) { "" }
        }
        Control.FOCUS -> {
            val caps = vm.caps
            if (caps?.manualFocus != true) return Text("Fixed focus on this lens", color = Palette.quiet, fontSize = 12.sp)
            val steps = 50
            val current = vm.manual.focusDiopters ?: vm.reading?.focusDiopters ?: 0f
            val index = ((current / caps.minFocusDiopters) * (steps - 1)).roundToInt().coerceIn(0, steps - 1)
            Row(verticalAlignment = Alignment.CenterVertically) {
                Box(Modifier.weight(1f)) {
                    RulerDial(steps, index, { vm.setFocus(it / (steps - 1f) * caps.minFocusDiopters) }, Modifier.fillMaxWidth()) { i -> if (i % 10 == 0) "" else null }
                }
                Text(
                    "PK", fontSize = 12.sp, fontWeight = FontWeight.SemiBold, color = Palette.focus,
                    modifier = Modifier.padding(start = 6.dp).border(1.dp, if (vm.peaking) Palette.focus else Palette.separator, RoundedCornerShape(8.dp))
                        .clickable { vm.setPeaking(!vm.peaking) }.padding(horizontal = 8.dp, vertical = 8.dp),
                )
            }
        }
    }
}

/** A line across the picture that turns cyan when the phone is level. */
@Composable
private fun LevelGuide(roll: Double) {
    val level = abs(roll) < 1.0
    Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
        Canvas(Modifier.fillMaxWidth(0.6f).height(2.dp).rotate(-roll.toFloat())) {
            drawLine(if (level) Palette.focus else Palette.ink.copy(alpha = 0.8f), Offset(0f, 0f), Offset(size.width, 0f), strokeWidth = 3f)
        }
        if (!level) Text("${abs(roll).roundToInt()}°", color = Palette.ink, fontSize = 12.sp, modifier = Modifier.offset(y = 16.dp))
    }
}
