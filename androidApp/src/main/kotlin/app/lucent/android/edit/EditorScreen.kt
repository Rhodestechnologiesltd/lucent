package app.lucent.android.edit

import android.app.Activity
import android.graphics.Bitmap
import android.net.Uri
import android.provider.MediaStore
import androidx.activity.compose.BackHandler
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.IntentSenderRequest
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.detectDragGestures
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.RotateLeft
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Icon
import androidx.compose.material3.Slider
import androidx.compose.material3.SliderDefaults
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.runtime.snapshotFlow
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.PathFillType
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import app.lucent.android.camera.CameraViewModel
import app.lucent.android.logic.AutoLevels
import app.lucent.android.logic.CropAspect
import app.lucent.android.logic.EditGeometry
import app.lucent.android.logic.EditRecipe
import app.lucent.android.logic.NormRect
import app.lucent.android.session.ViewerItem
import app.lucent.android.ui.Palette
import app.lucent.core.looks.CubeLut
import app.lucent.core.suggest.SuggestionEngine
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.collectLatest
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.io.File
import kotlin.math.roundToInt

private enum class Tab(val title: String) { ADJUST("Adjust"), CROP("Crop"), LOOKS("Looks") }

private enum class Tool(val title: String, val range: ClosedFloatingPointRange<Float>) {
    EXPOSURE("Exposure", -2f..2f), HIGHLIGHTS("Highlights", -1f..1f), SHADOWS("Shadows", -1f..1f),
    CONTRAST("Contrast", -1f..1f), WARMTH("Warmth", -1f..1f), SATURATION("Saturation", -1f..1f),
}

/**
 * Edits a photo: light and colour, crop and straighten, looks, Auto. The original is never
 * changed (see [EditSaver]); reopening shows every setting where it was left.
 */
@Composable
fun EditorScreen(vm: CameraViewModel, item: ViewerItem, onClose: () -> Unit) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val startRecipe = remember(item.shot.id) { EditRenderer.fromJson(item.shot.recipe) ?: EditRecipe() }
    var recipe by remember { mutableStateOf(startRecipe) }
    var base by remember { mutableStateOf<Bitmap?>(null) }
    var original by remember { mutableStateOf<ImageBitmap?>(null) }
    var rendered by remember { mutableStateOf<ImageBitmap?>(null) }
    var renderedSize by remember { mutableStateOf(Size.Zero) }
    var auto by remember { mutableStateOf(AutoLevels.NONE) }
    var look by remember { mutableStateOf<CubeLut?>(null) }
    var tab by remember { mutableStateOf(Tab.ADJUST) }
    var tool by remember { mutableStateOf(Tool.EXPOSURE) }
    var aspect by remember { mutableStateOf(CropAspect.FREE) }
    var showOriginal by remember { mutableStateOf(false) }
    var saving by remember { mutableStateOf(false) }
    var problem by remember { mutableStateOf<String?>(null) }

    BackHandler(enabled = !saving) { onClose() }

    LaunchedEffect(item.shot.id) {
        val decoded = withContext(Dispatchers.IO) {
            EditRenderer.decode(context, Uri.parse(item.shot.originalUri ?: item.shot.uri), 1400)
        }
        if (decoded == null) { problem = "This photo could not be opened. It may have been deleted in the gallery."; return@LaunchedEffect }
        auto = withContext(Dispatchers.Default) { EditRenderer.autoLevels(decoded) }
        original = decoded.asImageBitmap()
        base = decoded
    }
    LaunchedEffect(recipe.lookId) {
        look = recipe.lookId?.let { id -> withContext(Dispatchers.IO) { EditRenderer.loadLook(File(vm.looksFolder, id)) } }
    }
    // Renders the newest settings; settings passed while a render runs are skipped.
    LaunchedEffect(base) {
        val source = base ?: return@LaunchedEffect
        snapshotFlow { Triple(recipe, tab, look) }.collectLatest { (r, t, l) ->
            val out = withContext(Dispatchers.Default) { EditRenderer.render(source, r, l, auto, includeCrop = t != Tab.CROP) }
            renderedSize = Size(out.width.toFloat(), out.height.toFloat())
            rendered = out.asImageBitmap()
        }
    }

    val reverter = rememberLauncherForActivityResult(ActivityResultContracts.StartIntentSenderForResult()) { result ->
        if (result.resultCode == Activity.RESULT_OK) scope.launch {
            saving = true
            val back = withContext(Dispatchers.IO) { EditSaver.reverted(context, item.shot) }
            if (back != null) withContext(Dispatchers.IO) { vm.sessions.replace(item.session, back.shot, back.preview) }
            saving = false
            onClose()
        }
    }

    Column(Modifier.fillMaxSize().background(Color.Black).statusBarsPadding().navigationBarsPadding()) {
        Row(Modifier.fillMaxWidth().padding(horizontal = 12.dp, vertical = 6.dp), verticalAlignment = Alignment.CenterVertically) {
            Text("Cancel", color = Palette.ink, modifier = Modifier.clickable(enabled = !saving) { onClose() }.padding(8.dp))
            Box(Modifier.weight(1f), contentAlignment = Alignment.Center) {
                if (item.shot.originalUri != null) {
                    Text("Revert", color = Palette.warning, modifier = Modifier.clickable(enabled = !saving) {
                        // Deleting the edited copy brings back the original; Android asks first.
                        val request = MediaStore.createDeleteRequest(context.contentResolver, listOf(Uri.parse(item.shot.uri)))
                        reverter.launch(IntentSenderRequest.Builder(request.intentSender).build())
                    }.padding(8.dp))
                }
            }
            Text("Done", color = Palette.onPlate, fontWeight = FontWeight.SemiBold,
                modifier = Modifier.clip(RoundedCornerShape(50)).background(Palette.plate)
                    .clickable(enabled = !saving && base != null) {
                        if (recipe == startRecipe) { onClose(); return@clickable }
                        saving = true
                        scope.launch {
                            val result = withContext(Dispatchers.IO) { EditSaver.save(context, item.shot, recipe, look, vm.isPro) }
                            if (result != null) {
                                withContext(Dispatchers.IO) { vm.sessions.replace(item.session, result.shot, result.preview) }
                                onClose()
                            } else {
                                problem = "The edit could not be saved. Check free space and try again."
                            }
                            saving = false
                        }
                    }.padding(horizontal = 16.dp, vertical = 8.dp))
        }

        BoxWithConstraints(Modifier.weight(1f).fillMaxWidth().padding(12.dp), contentAlignment = Alignment.Center) {
            val shown = if (showOriginal) original else rendered
            shown?.let {
                Image(it, contentDescription = if (showOriginal) "Original photo" else "Edited photo", contentScale = ContentScale.Fit,
                    modifier = Modifier.fillMaxSize().pointerInput(tab) {
                        if (tab == Tab.CROP) return@pointerInput
                        // Touch and hold to see the original.
                        detectTapGestures(onPress = { showOriginal = true; tryAwaitRelease(); showOriginal = false })
                    })
            }
            if (tab == Tab.CROP && renderedSize != Size.Zero) {
                val container = Size(constraints.maxWidth.toFloat(), constraints.maxHeight.toFloat())
                CropOverlay(renderedSize, container, recipe.crop ?: NormRect.FULL, aspect.ratio(renderedSize.width.toDouble(), renderedSize.height.toDouble())) {
                    recipe = recipe.copy(crop = it)
                }
            }
            if (base == null && problem == null) CircularProgressIndicator(color = Palette.ink)
            if (saving) Box(Modifier.fillMaxSize().background(Color.Black.copy(alpha = 0.5f)), contentAlignment = Alignment.Center) {
                CircularProgressIndicator(color = Palette.ink)
            }
            problem?.let { Text(it, color = Palette.warning, fontSize = 13.sp, modifier = Modifier.align(Alignment.BottomCenter).padding(12.dp)) }
        }

        Column(Modifier.fillMaxWidth().background(Palette.surround).padding(vertical = 10.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
            when (tab) {
                Tab.ADJUST -> AdjustTools(recipe, tool, { tool = it }) { recipe = it }
                Tab.CROP -> CropTools(recipe, aspect, { a ->
                    aspect = a
                    recipe = recipe.copy(crop = if (a == CropAspect.FREE) null else
                        EditGeometry.centredCrop(a.ratio(renderedSize.width.toDouble(), renderedSize.height.toDouble()), renderedSize.width.toDouble(), renderedSize.height.toDouble()))
                }) { recipe = it }
                Tab.LOOKS -> LookTools(vm.looks.map { it.name to it.nameWithoutExtension }, recipe) { recipe = it }
            }
            Row(Modifier.fillMaxWidth().padding(horizontal = 16.dp).clip(RoundedCornerShape(10.dp)).background(Palette.deck).padding(3.dp)) {
                Tab.entries.forEach { t ->
                    Box(Modifier.weight(1f).clip(RoundedCornerShape(8.dp)).background(if (t == tab) Palette.plate else Color.Transparent)
                        .clickable { tab = t }.padding(vertical = 8.dp), contentAlignment = Alignment.Center) {
                        Text(t.title, color = if (t == tab) Palette.onPlate else Palette.ink, fontSize = 14.sp, fontWeight = FontWeight.SemiBold)
                    }
                }
            }
        }
    }
}

@Composable
private fun Chip(text: String, selected: Boolean, changed: Boolean = false, onClick: () -> Unit) {
    Box {
        Text(text, color = if (selected) Palette.onPlate else Palette.ink, fontSize = 13.sp, fontWeight = FontWeight.SemiBold,
            modifier = Modifier.clip(RoundedCornerShape(50)).background(if (selected) Palette.plate else Palette.deck)
                .clickable(onClick = onClick).padding(horizontal = 14.dp, vertical = 9.dp))
        if (changed && !selected) Box(Modifier.align(Alignment.TopEnd).padding(4.dp).size(5.dp).clip(CircleShape).background(Palette.ink))
    }
}

private fun EditRecipe.value(tool: Tool): Double = when (tool) {
    Tool.EXPOSURE -> exposure; Tool.HIGHLIGHTS -> highlights; Tool.SHADOWS -> shadows
    Tool.CONTRAST -> contrast; Tool.WARMTH -> warmth; Tool.SATURATION -> saturation
}

private fun EditRecipe.with(tool: Tool, v: Double): EditRecipe = when (tool) {
    Tool.EXPOSURE -> copy(exposure = v); Tool.HIGHLIGHTS -> copy(highlights = v); Tool.SHADOWS -> copy(shadows = v)
    Tool.CONTRAST -> copy(contrast = v); Tool.WARMTH -> copy(warmth = v); Tool.SATURATION -> copy(saturation = v)
}

@Composable
private fun AdjustTools(recipe: EditRecipe, tool: Tool, onTool: (Tool) -> Unit, onChange: (EditRecipe) -> Unit) {
    Row(Modifier.fillMaxWidth().horizontalScroll(rememberScrollState()).padding(horizontal = 16.dp), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
        Chip("Auto", recipe.auto) { onChange(recipe.copy(auto = !recipe.auto)) }
        Tool.entries.forEach { t -> Chip(t.title, t == tool, recipe.value(t) != 0.0) { onTool(t) } }
    }
    val v = recipe.value(tool)
    Row(Modifier.fillMaxWidth().padding(horizontal = 16.dp), verticalAlignment = Alignment.CenterVertically) {
        Text(if (tool == Tool.EXPOSURE) (if (v == 0.0) "0 EV" else "${SuggestionEngine.format(v)} EV") else "${(v * 100).roundToInt().let { if (it > 0) "+$it" else "$it" }}",
            color = Palette.ink, fontSize = 13.sp, fontWeight = FontWeight.SemiBold, modifier = Modifier.width(64.dp))
        Slider(
            value = v.toFloat(), onValueChange = { nv -> onChange(recipe.with(tool, if (kotlin.math.abs(nv) < 0.03f) 0.0 else nv.toDouble())) },
            valueRange = tool.range, modifier = Modifier.weight(1f),
            colors = SliderDefaults.colors(thumbColor = Palette.ink, activeTrackColor = Palette.ink, inactiveTrackColor = Palette.separator),
        )
        Text("Reset", color = if (v == 0.0) Palette.disabled else Palette.ink, fontSize = 13.sp,
            modifier = Modifier.clickable(enabled = v != 0.0) { onChange(recipe.with(tool, 0.0)) }.padding(8.dp))
    }
}

@Composable
private fun CropTools(recipe: EditRecipe, aspect: CropAspect, onAspect: (CropAspect) -> Unit, onChange: (EditRecipe) -> Unit) {
    Row(Modifier.fillMaxWidth().horizontalScroll(rememberScrollState()).padding(horizontal = 16.dp), horizontalArrangement = Arrangement.spacedBy(6.dp)) {
        CropAspect.entries.forEach { a -> Chip(a.label, a == aspect) { onAspect(a) } }
    }
    Row(Modifier.fillMaxWidth().padding(horizontal = 12.dp), verticalAlignment = Alignment.CenterVertically) {
        Box(Modifier.size(48.dp).clickable { onChange(recipe.copy(quarterTurns = (recipe.quarterTurns + 1) % 4, crop = null)) }, contentAlignment = Alignment.Center) {
            Icon(Icons.AutoMirrored.Filled.RotateLeft, "Rotate 90 degrees", tint = Palette.ink)
        }
        Text("${if (recipe.straighten >= 0) "+" else ""}${"%.1f".format(recipe.straighten)}°", color = Palette.ink, fontSize = 13.sp, modifier = Modifier.width(56.dp))
        Slider(
            value = recipe.straighten.toFloat(), onValueChange = { onChange(recipe.copy(straighten = if (kotlin.math.abs(it) < 0.3f) 0.0 else it.toDouble())) },
            valueRange = -15f..15f, modifier = Modifier.weight(1f),
            colors = SliderDefaults.colors(thumbColor = Palette.ink, activeTrackColor = Palette.ink, inactiveTrackColor = Palette.separator),
        )
        Text("Reset", color = if (recipe.hasGeometry) Palette.ink else Palette.disabled, fontSize = 13.sp,
            modifier = Modifier.clickable(enabled = recipe.hasGeometry) { onChange(recipe.copy(quarterTurns = 0, straighten = 0.0, crop = null)) }.padding(8.dp))
    }
}

@Composable
private fun LookTools(looks: List<Pair<String, String>>, recipe: EditRecipe, onChange: (EditRecipe) -> Unit) {
    if (looks.isEmpty()) {
        Text("Import looks (.cube files) from the camera's ⋯ menu › Looks.", color = Palette.quiet, fontSize = 13.sp, modifier = Modifier.padding(horizontal = 16.dp, vertical = 14.dp))
        return
    }
    Row(Modifier.fillMaxWidth().horizontalScroll(rememberScrollState()).padding(horizontal = 16.dp), horizontalArrangement = Arrangement.spacedBy(6.dp)) {
        Chip("None", recipe.lookId == null) { onChange(recipe.copy(lookId = null)) }
        looks.forEach { (file, name) -> Chip(name, recipe.lookId == file) { onChange(recipe.copy(lookId = file, lookAmount = if (recipe.lookAmount <= 0) 1.0 else recipe.lookAmount)) } }
    }
    if (recipe.lookId != null) {
        Row(Modifier.fillMaxWidth().padding(horizontal = 16.dp), verticalAlignment = Alignment.CenterVertically) {
            Text("${(recipe.lookAmount * 100).roundToInt()}%", color = Palette.ink, fontSize = 13.sp, modifier = Modifier.width(52.dp))
            Slider(value = recipe.lookAmount.toFloat(), onValueChange = { onChange(recipe.copy(lookAmount = it.toDouble())) }, valueRange = 0f..1f,
                modifier = Modifier.weight(1f), colors = SliderDefaults.colors(thumbColor = Palette.ink, activeTrackColor = Palette.ink, inactiveTrackColor = Palette.separator))
        }
    }
}

/** The crop frame over the uncropped picture: drag inside to move, drag a corner to resize. */
@Composable
private fun CropOverlay(image: Size, container: Size, crop: NormRect, ratio: Double?, onChange: (NormRect) -> Unit) {
    val scale = minOf(container.width / image.width, container.height / image.height)
    val shown = Size(image.width * scale, image.height * scale)
    val origin = Offset((container.width - shown.width) / 2, (container.height - shown.height) / 2)
    val frame = Rect(
        origin.x + (crop.x * shown.width).toFloat(), origin.y + (crop.y * shown.height).toFloat(),
        origin.x + (crop.right * shown.width).toFloat(), origin.y + (crop.bottom * shown.height).toFloat(),
    )
    var start by remember { mutableStateOf(crop) }
    val density = LocalDensity.current

    Box(Modifier.fillMaxSize()) {
        Canvas(Modifier.fillMaxSize()) {
            val dim = Path().apply {
                fillType = PathFillType.EvenOdd
                addRect(Rect(origin, shown)); addRect(frame)
            }
            drawPath(dim, Color.Black.copy(alpha = 0.55f))
            drawRect(Color.White, frame.topLeft, frame.size, style = Stroke(width = 3f))
            for (i in 1..2) {
                val x = frame.left + frame.width * i / 3; val y = frame.top + frame.height * i / 3
                drawLine(Color.White.copy(alpha = 0.35f), Offset(x, frame.top), Offset(x, frame.bottom), 1f)
                drawLine(Color.White.copy(alpha = 0.35f), Offset(frame.left, y), Offset(frame.right, y), 1f)
            }
        }
        // Move the whole frame.
        Box(Modifier.offset { IntOffset(frame.left.roundToInt(), frame.top.roundToInt()) }
            .size(with(density) { frame.width.toDp() }, with(density) { frame.height.toDp() })
            .pointerInput(shown) {
                detectDragGestures(onDragStart = { start = crop }) { change, amount ->
                    change.consume()
                    start = start.copy(x = start.x + amount.x / shown.width, y = start.y + amount.y / shown.height)
                    onChange(EditGeometry.clamp(start))
                }
            })
        // Corners: 0 top-left, 1 top-right, 2 bottom-left, 3 bottom-right.
        for (corner in 0..3) {
            val px = if (corner % 2 == 0) frame.left else frame.right
            val py = if (corner < 2) frame.top else frame.bottom
            Box(
                Modifier.offset { IntOffset((px - 24.dp.toPx()).roundToInt(), (py - 24.dp.toPx()).roundToInt()) }.size(48.dp)
                    .pointerInput(corner, shown, ratio) {
                        detectDragGestures(onDragStart = { start = crop }) { change, amount ->
                            change.consume()
                            start = resized(start, corner, amount.x / shown.width.toDouble(), amount.y / shown.height.toDouble(), ratio, image)
                            onChange(EditGeometry.clamp(start))
                        }
                    },
                contentAlignment = Alignment.Center,
            ) { Box(Modifier.size(18.dp).clip(CircleShape).background(Color.White)) }
        }
    }
}

private fun resized(r: NormRect, corner: Int, dx: Double, dy: Double, ratio: Double?, image: Size): NormRect {
    val left = corner % 2 == 0; val top = corner < 2
    var x0 = r.x; var x1 = r.right; var y0 = r.y; var y1 = r.bottom
    if (left) x0 += dx else x1 += dx
    if (top) y0 += dy else y1 += dy
    var out = NormRect(minOf(x0, x1), minOf(y0, y1), kotlin.math.abs(x1 - x0), kotlin.math.abs(y1 - y0))
    if (ratio != null && image.height > 0) {
        val h = out.width * image.width / (image.height * ratio)
        out = out.copy(height = h, y = if (top) r.bottom - h else out.y)
    }
    return out
}
