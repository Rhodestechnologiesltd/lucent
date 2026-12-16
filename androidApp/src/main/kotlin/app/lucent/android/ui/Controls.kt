package app.lucent.android.ui

import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.detectHorizontalDragGestures
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.AutoAwesome
import androidx.compose.material.icons.filled.Close
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import app.lucent.android.camera.Chip
import app.lucent.core.suggest.Suggestion

/** Direction A ("Instrument") colours: each colour has exactly one meaning, as on iOS. */
object Palette {
    val surround = Color(0xFF1C1D1F)
    val deck = Color(0xFF26282B)
    val separator = Color(0xFF3B3E42)
    val ink = Color(0xFFF1F1EC)
    val quiet = Color(0xFFA9ADB1)
    val disabled = Color(0xFF74787D)
    val plate = ink
    val onPlate = Color(0xFF18191B)
    /** Focus, peaking, level only. */
    val focus = Color(0xFF4FD3EA)
    /** Warnings and changed settings, always with words or ⚠. */
    val warning = Color(0xFFF4B544)
    /** Recording only. */
    val record = Color(0xFFFF4D3D)
    val scrim = surround.copy(alpha = 0.55f)
}

/** Tabular figures so numbers do not jitter while a value changes. */
val Tabular = TextStyle(fontFeatureSettings = "tnum")
val LabelStyle = TextStyle(fontSize = 11.sp, fontWeight = FontWeight.SemiBold, letterSpacing = 0.6.sp)
val ValueStyle = TextStyle(fontSize = 16.sp, fontWeight = FontWeight.SemiBold, fontFeatureSettings = "tnum")

@Composable
fun Pill(text: String, modifier: Modifier = Modifier, color: Color = Palette.ink, background: Color = Palette.scrim) {
    Text(
        text, color = color, fontSize = 13.sp, fontWeight = FontWeight.Medium, style = Tabular, maxLines = 1,
        modifier = modifier.clip(RoundedCornerShape(50)).background(background).padding(horizontal = 10.dp, vertical = 6.dp),
    )
}

@Composable
fun RoundIcon(icon: ImageVector, label: String, modifier: Modifier = Modifier, tint: Color = Palette.ink,
              background: Color = Palette.scrim, enabled: Boolean = true, onClick: () -> Unit) {
    Box(
        modifier.size(48.dp).clickable(enabled = enabled, role = Role.Button, onClickLabel = label, onClick = onClick),
        contentAlignment = Alignment.Center,
    ) {
        Box(Modifier.size(40.dp).clip(CircleShape).background(background), contentAlignment = Alignment.Center) {
            Icon(icon, contentDescription = label, tint = if (enabled) tint else Palette.disabled, modifier = Modifier.size(20.dp))
        }
    }
}

/** One readout: label and badge over the value; the selected one sits on the light plate. */
@Composable
fun ReadoutChip(chip: Chip, selected: Boolean, modifier: Modifier = Modifier, onClick: () -> Unit) {
    val userSet = chip.badge == "M" || chip.badge == "P"
    val fg = if (selected) Palette.onPlate else Palette.ink
    Column(
        modifier
            .clip(RoundedCornerShape(10.dp))
            .background(if (selected) Palette.plate else Color.Transparent)
            .clickable(role = Role.Button, onClick = onClick)
            .heightIn(min = 50.dp)
            .padding(vertical = 6.dp)
            .semantics { this.selected = selected; contentDescription = "${chip.title} ${chip.value}, ${badgeWords(chip.badge)}" },
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.Center,
    ) {
        Row {
            Text(chip.title, style = LabelStyle, color = if (selected) fg.copy(alpha = 0.75f) else Palette.quiet)
            Spacer(Modifier.width(3.dp))
            Text(if (userSet) "▪${chip.badge}" else chip.badge, style = LabelStyle, color = if (selected) fg else if (userSet) Palette.ink else Palette.quiet)
        }
        Text(chip.value, style = ValueStyle, color = if (selected) fg else if (chip.available) Palette.ink else Palette.disabled, maxLines = 1)
    }
}

private fun badgeWords(b: String) = when (b) { "M" -> "set by hand"; "P" -> "set by scene"; else -> "automatic" }

/**
 * A ruler dial: drag sideways to step through [count] values (one tick per 14 dp); the centre
 * mark is the current value. Labels appear on the ticks [label] returns text for.
 */
@Composable
fun RulerDial(count: Int, index: Int, onChange: (Int) -> Unit, modifier: Modifier = Modifier, label: (Int) -> String? = { null }) {
    var drag by remember { mutableFloatStateOf(0f) }
    val stepPx = 14f * 3f
    Canvas(
        modifier
            .height(40.dp)
            .pointerInput(count, index) {
                detectHorizontalDragGestures(onDragEnd = { drag = 0f }) { _, amount ->
                    drag += amount
                    val steps = (drag / stepPx).toInt()
                    if (steps != 0 && count > 0) {
                        drag -= steps * stepPx
                        onChange((index - steps).coerceIn(0, count - 1))
                    }
                }
            },
    ) {
        val spacing = 14.dp.toPx()
        val centre = size.width / 2
        for (i in 0 until count) {
            val x = centre + (i - index) * spacing + drag / 3f
            if (x < 0 || x > size.width) continue
            val major = label(i) != null
            val h = if (major) size.height * 0.55f else size.height * 0.3f
            drawLine(Palette.quiet, Offset(x, size.height - h), Offset(x, size.height), strokeWidth = if (major) 2f else 1.2f)
        }
        drawLine(Palette.ink, Offset(centre, 0f), Offset(centre, size.height), strokeWidth = 5f)
    }
}

/** Every scene in one row above the shutter; one tap applies it. */
@Composable
fun SceneStrip(items: List<Pair<String, String>>, active: String, enabled: Boolean, onSelect: (String) -> Unit, onMore: () -> Unit) {
    Row(
        Modifier.fillMaxWidth().horizontalScroll(rememberScrollState()).padding(horizontal = 16.dp),
        horizontalArrangement = Arrangement.spacedBy(6.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        items.forEach { (id, title) ->
            val selected = id == active
            Text(
                title, fontSize = 13.sp, fontWeight = FontWeight.SemiBold, maxLines = 1,
                color = if (selected) Palette.onPlate else if (enabled) Palette.ink else Palette.disabled,
                modifier = Modifier
                    .heightIn(min = 44.dp).padding(vertical = 6.dp)
                    .clip(RoundedCornerShape(50))
                    .background(if (selected) Palette.plate else Palette.scrim)
                    .clickable(enabled = enabled, role = Role.Button) { onSelect(id) }
                    .padding(horizontal = 14.dp, vertical = 7.dp)
                    .semantics { this.selected = selected },
            )
        }
        Text(
            "More", fontSize = 13.sp, color = Palette.quiet,
            modifier = Modifier.clip(RoundedCornerShape(50)).clickable(onClick = onMore).padding(horizontal = 10.dp, vertical = 10.dp),
        )
    }
}

@Composable
fun ModeSwitch(isVideo: Boolean, locked: Boolean, onPhoto: () -> Unit, onVideo: () -> Unit) {
    Row(Modifier.clip(RoundedCornerShape(50)).background(Palette.scrim).padding(horizontal = 6.dp)) {
        listOf("PHOTO" to false, "VIDEO" to true).forEach { (title, video) ->
            val selected = video == isVideo
            Column(
                Modifier.widthIn(min = 72.dp).heightIn(min = 40.dp)
                    .clickable(enabled = !locked, role = Role.Tab) { if (video) onVideo() else onPhoto() }
                    .padding(top = 8.dp)
                    .semantics { this.selected = selected },
                horizontalAlignment = Alignment.CenterHorizontally,
            ) {
                Text(title, fontSize = 14.sp, fontWeight = FontWeight.SemiBold, color = if (selected) Palette.ink else Palette.quiet, letterSpacing = 0.5.sp)
                Spacer(Modifier.height(4.dp))
                Box(Modifier.size(width = 18.dp, height = 2.dp).background(if (selected) Palette.ink else Color.Transparent))
            }
        }
    }
}

@Composable
fun LensPicker(labels: List<Pair<String, String>>, selected: String?, enabled: Boolean, onSelect: (String) -> Unit) {
    Row(Modifier.clip(RoundedCornerShape(12.dp)).background(Palette.scrim).padding(3.dp)) {
        labels.forEach { (key, label) ->
            val on = key == selected
            Box(
                Modifier.size(width = 46.dp, height = 40.dp).clip(RoundedCornerShape(9.dp))
                    .background(if (on) Palette.plate else Color.Transparent)
                    .clickable(enabled = enabled, role = Role.Button) { onSelect(key) }
                    .semantics { this.selected = on; contentDescription = "Lens $label" },
                contentAlignment = Alignment.Center,
            ) {
                Text(label, fontSize = 13.sp, fontWeight = FontWeight.SemiBold, style = Tabular, color = if (on) Palette.onPlate else if (enabled) Palette.ink else Palette.disabled)
            }
        }
    }
}

@Composable
fun ShutterButton(enabled: Boolean, onClick: () -> Unit) {
    Box(
        Modifier.size(76.dp).clickable(enabled = enabled, role = Role.Button, onClickLabel = "Take photo", onClick = onClick),
        contentAlignment = Alignment.Center,
    ) {
        Box(Modifier.size(72.dp).border(3.dp, Palette.ink.copy(alpha = if (enabled) 1f else 0.4f), CircleShape))
        Box(Modifier.size(58.dp).clip(CircleShape).background(Palette.ink.copy(alpha = if (enabled) 1f else 0.4f)))
    }
}

@Composable
fun RecordButton(recording: Boolean, enabled: Boolean, onClick: () -> Unit) {
    Box(
        Modifier.size(76.dp).clickable(enabled = enabled, role = Role.Button, onClickLabel = if (recording) "Stop recording" else "Record", onClick = onClick),
        contentAlignment = Alignment.Center,
    ) {
        Box(Modifier.size(72.dp).border(3.dp, Palette.ink, CircleShape))
        Box(
            Modifier.size(if (recording) 30.dp else 58.dp)
                .clip(if (recording) RoundedCornerShape(6.dp) else CircleShape)
                .background(Palette.record),
        )
    }
}

@Composable
fun SuggestionCard(item: Suggestion, onApply: () -> Unit, onDismiss: () -> Unit) {
    Row(
        Modifier.padding(horizontal = 12.dp).fillMaxWidth().clip(RoundedCornerShape(14.dp))
            .background(Palette.surround.copy(alpha = 0.82f)).padding(start = 12.dp, end = 4.dp, top = 8.dp, bottom = 8.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Icon(Icons.Filled.AutoAwesome, contentDescription = null, tint = Palette.ink, modifier = Modifier.size(18.dp))
        Spacer(Modifier.width(10.dp))
        Column(Modifier.weight(1f)) {
            Text(item.title, color = Palette.ink, fontSize = 14.sp, fontWeight = FontWeight.SemiBold)
            Text(item.reason, color = Palette.quiet, fontSize = 12.sp, maxLines = 2, overflow = TextOverflow.Ellipsis)
        }
        Text(
            "Apply", color = Palette.onPlate, fontSize = 13.sp, fontWeight = FontWeight.SemiBold,
            modifier = Modifier.padding(start = 8.dp).clip(RoundedCornerShape(50)).background(Palette.plate)
                .clickable(role = Role.Button, onClick = onApply).padding(horizontal = 14.dp, vertical = 8.dp),
        )
        Box(Modifier.size(44.dp).clickable(role = Role.Button, onClickLabel = "Not now", onClick = onDismiss), contentAlignment = Alignment.Center) {
            Icon(Icons.Filled.Close, contentDescription = "Not now", tint = Palette.quiet, modifier = Modifier.size(16.dp))
        }
    }
}

/** Amber banner with a warning sign and plain words. */
@Composable
fun WarningBanner(text: String) {
    Text(
        "⚠  $text", color = Palette.onPlate, fontSize = 13.sp, fontWeight = FontWeight.Medium,
        modifier = Modifier.clip(RoundedCornerShape(10.dp)).background(Palette.warning).padding(horizontal = 12.dp, vertical = 7.dp),
    )
}

/** Brightness histogram; an amber edge marks clipping (red stays for recording). */
@Composable
fun Histogram(bins: FloatArray, highlights: Double, shadows: Double, modifier: Modifier = Modifier) {
    Canvas(modifier.size(width = 150.dp, height = 56.dp).clip(RoundedCornerShape(8.dp)).background(Palette.scrim).padding(6.dp)) {
        val w = size.width / bins.size
        bins.forEachIndexed { i, v ->
            val h = v * size.height
            drawRect(Palette.ink.copy(alpha = 0.85f), topLeft = Offset(i * w, size.height - h), size = androidx.compose.ui.geometry.Size(w + 0.5f, h))
        }
        if (shadows > 0.01) drawRect(Palette.warning, Offset(0f, 0f), androidx.compose.ui.geometry.Size(3f, size.height))
        if (highlights > 0.01) drawRect(Palette.warning, Offset(size.width - 3f, 0f), androidx.compose.ui.geometry.Size(3f, size.height))
    }
}
