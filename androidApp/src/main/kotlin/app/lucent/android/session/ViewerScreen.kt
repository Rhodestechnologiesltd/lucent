package app.lucent.android.session

import android.app.Activity
import android.content.Intent
import android.graphics.BitmapFactory
import android.net.Uri
import android.provider.MediaStore
import android.widget.MediaController
import android.widget.VideoView
import androidx.activity.compose.BackHandler
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.IntentSenderRequest
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.gestures.calculatePan
import androidx.compose.foundation.gestures.calculateZoom
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.gestures.detectVerticalDragGestures
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.lazy.grid.GridCells
import androidx.compose.foundation.lazy.grid.GridItemSpan
import androidx.compose.foundation.lazy.grid.LazyVerticalGrid
import androidx.compose.foundation.lazy.grid.items
import androidx.compose.foundation.pager.HorizontalPager
import androidx.compose.foundation.pager.rememberPagerState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Delete
import androidx.compose.material.icons.filled.GridView
import androidx.compose.material.icons.filled.KeyboardArrowDown
import androidx.compose.material.icons.filled.Share
import androidx.compose.material.icons.filled.Videocam
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableStateListOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.input.pointer.positionChanged
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.viewinterop.AndroidView
import androidx.compose.foundation.layout.offset
import app.lucent.android.camera.CameraViewModel
import app.lucent.android.edit.EditRenderer
import app.lucent.android.ui.Palette
import app.lucent.android.ui.RoundIcon
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.text.DateFormat
import java.util.Date
import kotlin.math.abs
import kotlin.math.roundToInt

data class ViewerItem(val session: CameraSession, val shot: SessionShot)

// MARK: - All sessions

@Composable
fun SessionsScreen(vm: CameraViewModel, onOpen: (List<ViewerItem>, Int) -> Unit, onClose: () -> Unit) {
    BackHandler { onClose() }
    var confirmClear by remember { mutableStateOf(false) }
    val revision = vm.sessionRevision
    val sessions = remember(revision) { vm.sessions.loadPast(); listOf(vm.sessions.current) + vm.sessions.past }

    Column(Modifier.fillMaxSize().background(Palette.surround).statusBarsPadding().navigationBarsPadding()) {
        Row(Modifier.fillMaxWidth().padding(horizontal = 8.dp), verticalAlignment = Alignment.CenterVertically) {
            Text("Clear", color = Palette.warning, modifier = Modifier.clickable { confirmClear = true }.padding(12.dp))
            Text("Sessions", color = Palette.ink, fontWeight = FontWeight.SemiBold, fontSize = 17.sp, modifier = Modifier.weight(1f), textAlign = androidx.compose.ui.text.style.TextAlign.Center)
            Text("Done", color = Palette.ink, modifier = Modifier.clickable { onClose() }.padding(12.dp))
        }
        LazyVerticalGrid(GridCells.Adaptive(104.dp), Modifier.weight(1f), horizontalArrangement = Arrangement.spacedBy(2.dp), verticalArrangement = Arrangement.spacedBy(2.dp)) {
            sessions.forEachIndexed { i, session ->
                item(span = { GridItemSpan(maxLineSpan) }) {
                    Row(Modifier.padding(horizontal = 16.dp, vertical = 12.dp), verticalAlignment = Alignment.CenterVertically) {
                        Text(if (i == 0) "Now" else title(session.started), color = Palette.ink, fontWeight = FontWeight.SemiBold, modifier = Modifier.weight(1f))
                        Text(if (session.shots.isEmpty()) "Nothing yet" else session.summary, color = Palette.quiet, fontSize = 13.sp)
                    }
                }
                items(session.shots, key = { it.id }) { shot ->
                    Box(Modifier.aspectRatio(1f).background(Color(0xFF202124)).clickable {
                        val list = session.shots.map { ViewerItem(session, it) }
                        onOpen(list, list.indexOfFirst { it.shot.id == shot.id }.coerceAtLeast(0))
                    }) {
                        Thumbnail(vm, session, shot, revision)
                        if (shot.kind == SessionShot.Kind.VIDEO) {
                            Icon(Icons.Filled.Videocam, "Video", tint = Color.White, modifier = Modifier.align(Alignment.BottomStart).padding(4.dp).size(16.dp))
                        }
                    }
                }
            }
            item(span = { GridItemSpan(maxLineSpan) }) {
                Text("Previews only: every photo and video is in your gallery (DCIM/Lensora). Lensora keeps the last ${SessionLibrary.KEEP} sessions here, on this phone only.",
                    color = Palette.quiet, fontSize = 12.sp, modifier = Modifier.padding(16.dp))
            }
        }
    }
    if (confirmClear) {
        AlertDialog(
            onDismissRequest = { confirmClear = false },
            title = { Text("Remove all session previews?") },
            text = { Text("Only Lensora's previews are removed. Your photos and videos stay in the gallery.") },
            confirmButton = { TextButton(onClick = { vm.sessions.clearAll(); confirmClear = false }) { Text("Remove previews") } },
            dismissButton = { TextButton(onClick = { confirmClear = false }) { Text("Cancel") } },
        )
    }
}

@Composable
private fun Thumbnail(vm: CameraViewModel, session: CameraSession, shot: SessionShot, revision: Int) {
    val image by produceState<ImageBitmap?>(null, shot.id, revision) {
        value = withContext(Dispatchers.IO) {
            vm.sessions.thumbnail(session, shot).takeIf { it.exists() }?.let { BitmapFactory.decodeFile(it.path)?.asImageBitmap() }
        }
    }
    image?.let { Image(it, null, contentScale = ContentScale.Crop, modifier = Modifier.fillMaxSize()) }
}

private fun title(millis: Long): String = DateFormat.getDateTimeInstance(DateFormat.MEDIUM, DateFormat.SHORT).format(Date(millis))

// MARK: - Viewer

/**
 * Full-screen viewer like the gallery app: swipe between shots, pinch or double-tap to zoom,
 * swipe down to close, tap to hide the controls. Share, Edit (photos) and Delete.
 */
@Composable
fun ViewerScreen(
    vm: CameraViewModel, start: List<ViewerItem>, startIndex: Int,
    onClose: () -> Unit, onShowAll: () -> Unit, onEdit: (ViewerItem) -> Unit,
) {
    BackHandler { onClose() }
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val items = remember(start) { mutableStateListOf(*start.toTypedArray()) }
    val pager = rememberPagerState(startIndex.coerceIn(0, (items.size - 1).coerceAtLeast(0))) { items.size }
    var chrome by remember { mutableStateOf(true) }
    var zoomed by remember { mutableStateOf(false) }
    var drag by remember { mutableFloatStateOf(0f) }

    // Keep the list in step with edits made in the editor.
    LaunchedEffect(vm.sessionRevision) {
        val fresh = (listOf(vm.sessions.current) + vm.sessions.past)
        for (i in items.indices) {
            val s = fresh.firstOrNull { it.id == items[i].session.id } ?: continue
            s.shots.firstOrNull { it.id == items[i].shot.id }?.let { items[i] = ViewerItem(s, it) }
        }
    }

    val deleter = rememberLauncherForActivityResult(ActivityResultContracts.StartIntentSenderForResult()) { result ->
        if (result.resultCode == Activity.RESULT_OK) {
            val index = pager.currentPage
            items.getOrNull(index)?.let { item ->
                scope.launch(Dispatchers.IO) { vm.sessions.remove(item.session, item.shot) }
                items.removeAt(index)
                if (items.isEmpty()) onClose()
            }
        }
    }

    Box(Modifier.fillMaxSize().background(Color.Black.copy(alpha = 1f - (abs(drag) / 1200f).coerceAtMost(0.7f)))) {
        HorizontalPager(
            pager, Modifier.fillMaxSize()
                .offset { IntOffset(0, drag.roundToInt()) }
                .pointerInput(zoomed) {
                    if (zoomed) return@pointerInput
                    detectVerticalDragGestures(
                        onDragEnd = { if (abs(drag) > 280f) onClose() else drag = 0f },
                        onDragCancel = { drag = 0f },
                    ) { _, amount -> drag += amount }
                },
            key = { items.getOrNull(it)?.shot?.id ?: it },
        ) { page ->
            val item = items.getOrNull(page) ?: return@HorizontalPager
            if (item.shot.kind == SessionShot.Kind.PHOTO) {
                PhotoPage(vm, item, onZoom = { zoomed = it }, onTap = { chrome = !chrome })
            } else {
                VideoPage(item, isCurrent = page == pager.currentPage)
            }
        }

        if (chrome) {
            val current = items.getOrNull(pager.currentPage)
            Column(Modifier.fillMaxSize().statusBarsPadding().navigationBarsPadding()) {
                Row(Modifier.fillMaxWidth().background(Palette.surround.copy(alpha = 0.6f)).padding(horizontal = 8.dp, vertical = 4.dp),
                    verticalAlignment = Alignment.CenterVertically) {
                    RoundIcon(Icons.Filled.KeyboardArrowDown, "Close") { onClose() }
                    Column(Modifier.weight(1f), horizontalAlignment = Alignment.CenterHorizontally) {
                        current?.let {
                            Text(DateFormat.getDateInstance(DateFormat.MEDIUM).format(Date(it.shot.date)), color = Palette.ink, fontWeight = FontWeight.SemiBold, fontSize = 15.sp)
                            Text("${DateFormat.getTimeInstance(DateFormat.SHORT).format(Date(it.shot.date))} · ${pager.currentPage + 1} of ${items.size}" +
                                if (it.shot.originalUri != null) " · Edited" else "", color = Palette.quiet, fontSize = 12.sp)
                        }
                    }
                    RoundIcon(Icons.Filled.GridView, "All sessions") { onShowAll() }
                }
                Spacer(Modifier.weight(1f))
                if (!vm.isPro) {
                    // Said before sharing, so nobody is surprised by the mark.
                    Text("Free version: saved with the Lensora mark. Lensora Pro removes it from new shots.",
                        color = Palette.quiet, fontSize = 12.sp, textAlign = TextAlign.Center,
                        modifier = Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 6.dp))
                }
                Row(Modifier.fillMaxWidth().background(Palette.surround.copy(alpha = 0.6f)).padding(horizontal = 20.dp, vertical = 8.dp),
                    verticalAlignment = Alignment.CenterVertically) {
                    RoundIcon(Icons.Filled.Share, "Share") {
                        current ?: return@RoundIcon
                        val send = Intent(Intent.ACTION_SEND)
                            .setType(if (current.shot.kind == SessionShot.Kind.VIDEO) "video/*" else "image/*")
                            .putExtra(Intent.EXTRA_STREAM, Uri.parse(current.shot.uri))
                            .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                        context.startActivity(Intent.createChooser(send, null))
                    }
                    Spacer(Modifier.weight(1f))
                    if (current?.shot?.kind == SessionShot.Kind.PHOTO) {
                        Text("Edit", color = Palette.onPlate, fontWeight = FontWeight.SemiBold,
                            modifier = Modifier.clip(RoundedCornerShape(50)).background(Palette.plate).clickable { onEdit(current) }
                                .padding(horizontal = 22.dp, vertical = 9.dp))
                    }
                    Spacer(Modifier.weight(1f))
                    RoundIcon(Icons.Filled.Delete, "Delete") {
                        current ?: return@RoundIcon
                        // Android asks the user to confirm; nothing is deleted without that.
                        val request = MediaStore.createDeleteRequest(context.contentResolver, listOf(Uri.parse(current.shot.uri)))
                        deleter.launch(IntentSenderRequest.Builder(request.intentSender).build())
                    }
                }
            }
        }
    }
}

@Composable
private fun PhotoPage(vm: CameraViewModel, item: ViewerItem, onZoom: (Boolean) -> Unit, onTap: () -> Unit) {
    val context = LocalContext.current
    val image by produceState<ImageBitmap?>(null, item.shot.uri, vm.sessionRevision) {
        // The session preview first (instant), then the gallery photo at screen size.
        value = withContext(Dispatchers.IO) {
            vm.sessions.preview(item.session, item.shot).takeIf { it.exists() }?.let { BitmapFactory.decodeFile(it.path)?.asImageBitmap() }
        }
        withContext(Dispatchers.IO) { EditRenderer.decode(context, Uri.parse(item.shot.uri), 2560)?.asImageBitmap() }?.let { value = it }
    }
    var scale by remember { mutableFloatStateOf(1f) }
    var offset by remember { mutableStateOf(Offset.Zero) }
    Box(
        Modifier.fillMaxSize()
            .pointerInput(Unit) {
                detectTapGestures(
                    onTap = { onTap() },
                    onDoubleTap = { p ->
                        if (scale > 1.01f) { scale = 1f; offset = Offset.Zero } else {
                            scale = 2.5f
                            offset = Offset((size.width / 2f - p.x) * 1.5f, (size.height / 2f - p.y) * 1.5f)
                        }
                        onZoom(scale > 1.01f)
                    },
                )
            }
            .pointerInput(Unit) {
                // Pinch to zoom; one-finger drags only pan when zoomed, so swiping between photos still works.
                awaitEachGesture {
                    awaitFirstDown(requireUnconsumed = false)
                    do {
                        val event = awaitPointerEvent()
                        if (event.changes.size > 1 || scale > 1.01f) {
                            scale = (scale * event.calculateZoom()).coerceIn(1f, 6f)
                            offset = if (scale > 1.01f) offset + event.calculatePan() else Offset.Zero
                            onZoom(scale > 1.01f)
                            event.changes.forEach { if (it.positionChanged()) it.consume() }
                        }
                    } while (event.changes.any { it.pressed })
                }
            },
    ) {
        image?.let {
            Image(it, contentDescription = "Photo", contentScale = ContentScale.Fit,
                modifier = Modifier.fillMaxSize().graphicsLayer { scaleX = scale; scaleY = scale; translationX = offset.x; translationY = offset.y })
        }
    }
}

@Composable
private fun VideoPage(item: ViewerItem, isCurrent: Boolean) {
    Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
        AndroidView(
            factory = { ctx ->
                VideoView(ctx).apply {
                    setVideoURI(Uri.parse(item.shot.uri))
                    setMediaController(MediaController(ctx).also { it.setAnchorView(this) })
                }
            },
            update = { view -> if (isCurrent) view.start() else view.pause() },
            modifier = Modifier.fillMaxWidth(),
        )
    }
}
