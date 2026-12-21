package app.lucent.android.ui

import android.content.Intent
import android.os.Build
import android.provider.OpenableColumns
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.camera.video.Quality
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.Switch
import androidx.compose.material3.SwitchDefaults
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.core.content.FileProvider
import app.lucent.android.camera.CameraViewModel
import app.lucent.android.camera.PaywallReason
import app.lucent.android.log.AppLog
import app.lucent.core.scenes.SceneEngine

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun CameraSheet(which: Sheet, vm: CameraViewModel, onDismiss: () -> Unit, onPaywall: (PaywallReason) -> Unit) {
    ModalBottomSheet(onDismissRequest = onDismiss, containerColor = Palette.surround, contentColor = Palette.ink) {
        Column(Modifier.fillMaxWidth().verticalScroll(rememberScrollState()).padding(horizontal = 20.dp).navigationBarsPadding().padding(bottom = 16.dp),
            verticalArrangement = Arrangement.spacedBy(10.dp)) {
            when (which) {
                Sheet.SCENES -> ScenesSheet(vm, onDismiss)
                Sheet.VIDEO -> VideoSheet(vm, onDismiss, onPaywall)
                Sheet.LOOKS -> LooksSheet(vm)
                Sheet.INFO -> InfoSheet(vm)
            }
        }
    }
}

@Composable
private fun Heading(text: String) = Text(text, fontSize = 20.sp, fontWeight = FontWeight.Bold, color = Palette.ink)

@Composable
private fun OptionRow(title: String, detail: String?, selected: Boolean, onClick: () -> Unit) {
    Column(
        Modifier.fillMaxWidth().clip(RoundedCornerShape(12.dp)).background(if (selected) Palette.plate else Palette.deck)
            .clickable(onClick = onClick).padding(14.dp),
    ) {
        Text(title, fontWeight = FontWeight.SemiBold, color = if (selected) Palette.onPlate else Palette.ink)
        detail?.let { Text(it, fontSize = 13.sp, color = if (selected) Palette.onPlate.copy(alpha = 0.75f) else Palette.quiet) }
    }
}

@Composable
private fun ScenesSheet(vm: CameraViewModel, onDismiss: () -> Unit) {
    Heading("Scenes")
    OptionRow("Auto", "Everything automatic, or exactly as you set it.", vm.activeProfileId == null) { vm.applyProfile(null); onDismiss() }
    vm.scenes.forEach { profile ->
        val changes = SceneEngine.changes(profile).joinToString(" · ") { "${it.control} ${it.value}" }
        OptionRow(profile.name, listOf(changes, profile.guidance).filter { it.isNotEmpty() }.joinToString("\n"), vm.activeProfileId == profile.profileId) {
            vm.applyProfile(profile.profileId); onDismiss()
        }
    }
    Text("A scene only sets what it lists. Anything you change by hand afterwards stays yours.", fontSize = 12.sp, color = Palette.quiet)
}

@Composable
private fun VideoSheet(vm: CameraViewModel, onDismiss: () -> Unit, onPaywall: (PaywallReason) -> Unit) {
    val caps = vm.caps
    Heading("Video")
    Text("Resolution", color = Palette.quiet, fontSize = 13.sp)
    Row(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
        listOf(Quality.UHD to "4K", Quality.FHD to "1080p", Quality.HD to "720p").forEach { (q, label) ->
            val available = caps?.qualities?.contains(q) != false
            Pill(label, Modifier.clickable(enabled = available) { vm.applyVideoConfig(vm.video.copy(quality = q)) },
                color = if (vm.video.quality == q) Palette.onPlate else if (available) Palette.ink else Palette.disabled,
                background = if (vm.video.quality == q) Palette.plate else Palette.deck)
        }
    }
    Text("Frame rate", color = Palette.quiet, fontSize = 13.sp)
    Row(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
        listOf(24, 25, 30, 60).filter { caps?.frameRates?.contains(it) != false }.forEach { fps ->
            Pill("$fps fps", Modifier.clickable { vm.applyVideoConfig(vm.video.copy(fps = fps)) },
                color = if (vm.video.fps == fps) Palette.onPlate else Palette.ink,
                background = if (vm.video.fps == fps) Palette.plate else Palette.deck)
        }
    }
    ToggleRow("HDR (10-bit HLG)" + if (vm.isPro) "" else "  · Pro", vm.video.hdr && vm.isPro, enabled = caps?.hdrSupported == true) {
        if (!vm.isPro) { onDismiss(); onPaywall(PaywallReason.HDR_VIDEO) } else vm.applyVideoConfig(vm.video.copy(hdr = it))
    }
    if (caps?.hdrSupported != true) Text("This camera does not offer HDR video to other apps.", fontSize = 12.sp, color = Palette.quiet)
    ToggleRow("Stabilisation", vm.video.stabilization, enabled = caps?.stabilizationSupported == true) { vm.applyVideoConfig(vm.video.copy(stabilization = it)) }
    HorizontalDivider(color = Palette.separator)
    Heading("Presets")
    OptionRow("Auto", "Everything automatic.", vm.activePresetId == null) { vm.applyVideoPreset(null); onDismiss() }
    vm.presets.forEach { preset ->
        OptionRow(preset.name, preset.guidance, vm.activePresetId == preset.presetId) { vm.applyVideoPreset(preset.presetId); onDismiss() }
    }
}

@Composable
private fun ToggleRow(title: String, checked: Boolean, enabled: Boolean = true, onChange: (Boolean) -> Unit) {
    Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
        Text(title, color = if (enabled) Palette.ink else Palette.disabled, modifier = Modifier.weight(1f))
        Switch(checked = checked, onCheckedChange = onChange, enabled = enabled,
            colors = SwitchDefaults.colors(checkedTrackColor = Palette.quiet, checkedThumbColor = Palette.ink))
    }
}

@Composable
private fun LooksSheet(vm: CameraViewModel) {
    val context = LocalContext.current
    val picker = rememberLauncherForActivityResult(ActivityResultContracts.OpenDocument()) { uri ->
        if (uri != null) {
            val name = context.contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use { c ->
                if (c.moveToFirst()) c.getString(0) else null
            } ?: "Look.cube"
            vm.importLook(uri, name)
        }
    }
    Heading("Looks")
    Text("Looks are .cube colour tables. Apply them to any photo in the editor; the original is never changed.", fontSize = 13.sp, color = Palette.quiet)
    vm.looks.forEach { file ->
        Row(Modifier.fillMaxWidth().clip(RoundedCornerShape(12.dp)).background(Palette.deck).padding(14.dp),
            verticalAlignment = Alignment.CenterVertically) {
            Text(file.nameWithoutExtension, color = Palette.ink, modifier = Modifier.weight(1f))
            Text("Delete", color = Palette.warning, fontSize = 13.sp, modifier = Modifier.clickable { vm.deleteLook(file) })
        }
    }
    Pill("Import a .cube file", Modifier.clickable { picker.launch(arrayOf("*/*")) }, color = Palette.onPlate, background = Palette.plate)
}

@Composable
private fun InfoSheet(vm: CameraViewModel) {
    val context = LocalContext.current
    val c = vm.caps
    Heading("Camera info")
    val lines = listOf(
        "Phone" to "${Build.MANUFACTURER} ${Build.MODEL} · Android ${Build.VERSION.RELEASE}",
        "Lenses" to vm.lenses.joinToString(" · ") { it.label },
        "Manual exposure" to if (c?.manualSensor == true) "Yes (ISO ${c.isoRange?.lower}–${c.isoRange?.upper})" else "Not on this lens",
        "Manual focus" to if (c?.manualFocus == true) "Yes" else "No",
        "RAW (DNG)" to if (c?.rawSupported == true) "Yes" else "Not offered to other apps",
        "HDR video" to if (c?.hdrSupported == true) "Yes (10-bit HLG)" else "No",
        "Frame rates" to (c?.frameRates?.joinToString(", ") ?: "—"),
        "Lensora Pro" to if (vm.isPro) "Active" else "Free version",
    )
    lines.forEach { (k, v) ->
        Row(Modifier.fillMaxWidth()) {
            Text(k, color = Palette.quiet, fontSize = 13.sp, modifier = Modifier.weight(0.4f))
            Text(v, color = Palette.ink, fontSize = 13.sp, modifier = Modifier.weight(0.6f))
        }
    }
    Spacer(Modifier.height(8.dp))
    Text("Lensora keeps a log on this phone to help fix problems. Share it only if you want to.", fontSize = 12.sp, color = Palette.quiet)
    Pill("Share logs", Modifier.clickable {
        val latest = AppLog.folder(context).listFiles()?.maxByOrNull { it.lastModified() } ?: return@clickable
        val uri = FileProvider.getUriForFile(context, context.packageName + ".files", latest)
        val send = Intent(Intent.ACTION_SEND).setType("text/plain").putExtra(Intent.EXTRA_STREAM, uri)
            .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
        context.startActivity(Intent.createChooser(send, "Share Lensora log"))
    }, color = Palette.onPlate, background = Palette.plate)
}
