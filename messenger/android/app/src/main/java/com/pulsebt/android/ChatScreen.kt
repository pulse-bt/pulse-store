package com.pulsebt.android

import android.Manifest
import android.content.ContentValues
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.provider.MediaStore
import android.webkit.MimeTypeMap
import android.widget.MediaController
import android.widget.Toast
import android.widget.VideoView
import androidx.activity.compose.BackHandler
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.PickVisualMediaRequest
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.gestures.detectHorizontalDragGestures
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.gestures.detectTransformGestures
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.outlined.Forward
import androidx.compose.material.icons.automirrored.outlined.Reply
import androidx.compose.material.icons.automirrored.rounded.ArrowBack
import androidx.compose.material.icons.automirrored.outlined.InsertDriveFile
import androidx.compose.material.icons.outlined.ContentCopy
import androidx.compose.material.icons.outlined.Delete
import androidx.compose.material.icons.outlined.Download
import androidx.compose.material.icons.outlined.Edit
import androidx.compose.material.icons.outlined.EmojiEmotions
import androidx.compose.material.icons.outlined.MotionPhotosOn
import androidx.compose.material.icons.outlined.Photo
import androidx.compose.material.icons.outlined.PhotoCamera
import androidx.compose.material.icons.outlined.Share
import androidx.compose.material.icons.outlined.Videocam
import androidx.compose.material.icons.outlined.Search
import androidx.compose.material.icons.outlined.Timer
import androidx.compose.material.icons.rounded.Add
import androidx.compose.material.icons.rounded.ArrowDownward
import androidx.compose.material.icons.rounded.ArrowUpward
import androidx.compose.material.icons.rounded.Check
import androidx.compose.material.icons.rounded.Close
import androidx.compose.material.icons.rounded.Mic
import androidx.compose.material.icons.rounded.Pause
import androidx.compose.material.icons.rounded.PlayArrow
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.Icon
import androidx.compose.material3.LocalTextStyle
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.scale
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.input.pointer.changedToUp
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.platform.LocalClipboardManager
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.onClick
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.viewinterop.AndroidView
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import androidx.core.content.ContextCompat
import androidx.core.content.FileProvider
import dev.chrisbanes.haze.HazeState
import dev.chrisbanes.haze.HazeStyle
import dev.chrisbanes.haze.haze
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import java.io.File
import kotlin.math.roundToInt

/** Notes to self have no delivery marks */
private val LocalSaved = compositionLocalOf { false }

@Composable
fun ChatScreen(store: ChatStore, voice: Voice, user: String, onPerson: () -> Unit, onBack: () -> Unit) {
    val soft = LocalSoft.current
    val context = LocalContext.current
    val density = LocalDensity.current
    val scope = rememberCoroutineScope()
    val haze = remember { HazeState() }
    val list = rememberLazyListState()
    val focus = remember { FocusRequester() }
    val tone = store.tone(user)
    val person = store.people[user]

    var text by remember { mutableStateOf(store.rooms.firstOrNull { it.user == user }?.draft ?: "") }
    var replyTo by remember { mutableStateOf<OnlineMessage?>(null) }
    var editing by remember { mutableStateOf<OnlineMessage?>(null) }
    var forwarding by remember { mutableStateOf<OnlineMessage?>(null) }
    var deleting by remember { mutableStateOf<OnlineMessage?>(null) }
    var photo by remember { mutableStateOf<OnlineMessage?>(null) }
    var movie by remember { mutableStateOf<OnlineMessage?>(null) }
    var circling by remember { mutableStateOf(false) }
    var stickers by remember { mutableStateOf(false) }
    val saved = user == ChatStore.SAVED
    var ttl by remember { mutableStateOf(TTLOption.OFF) }
    var searching by remember { mutableStateOf(false) }
    var query by remember { mutableStateOf("") }
    var composerHeight by remember { mutableIntStateOf(0) }

    val all = store.messages[user].orEmpty()
    val shown = remember(all, searching, query) {
        (if (searching && query.isNotBlank()) all.filter { it.text.contains(query.trim(), ignoreCase = true) } else all).asReversed()
    }

    DisposableEffect(user) {
        store.active = user
        store.markRead(user)
        store.withPeer(user, refresh = true)
        onDispose {
            if (store.active == user) store.active = null
            voice.cancel()
            voice.stopPlaying()
            if (editing == null && store.rooms.any { it.user == user }) store.setDraft(user, text)
        }
    }
    LaunchedEffect(all.lastOrNull()?.id) {
        val last = all.lastOrNull() ?: return@LaunchedEffect
        if (last.mine || list.firstVisibleItemIndex < 4) list.animateScrollToItem(0)
    }
    LaunchedEffect(Unit) { // keeps "был(а) в сети" current
        while (true) {
            delay(30_000)
            store.withPeer(user, refresh = true)
        }
    }
    BackHandler {
        when {
            movie != null -> movie = null
            stickers -> stickers = false
            searching -> { searching = false; query = "" }
            else -> onBack()
        }
    }

    val picker = rememberLauncherForActivityResult(ActivityResultContracts.PickVisualMedia()) { uri ->
        if (uri != null) scope.launch {
            val jpeg = Pictures.forMessage(context, uri)
            if (jpeg == null) Toast.makeText(context, "Не удалось открыть фото", Toast.LENGTH_SHORT).show()
            else store.sendPhoto(user, jpeg, ttl.seconds)
        }
    }

    val videoPicker = rememberLauncherForActivityResult(ActivityResultContracts.PickVisualMedia()) { uri ->
        if (uri != null) { store.sendVideo(user, uri, ttl.seconds, replyTo); replyTo = null }
    }
    val filePicker = rememberLauncherForActivityResult(ActivityResultContracts.OpenDocument()) { uri ->
        if (uri != null) { store.sendDocument(user, uri, ttl.seconds, replyTo); replyTo = null }
    }
    var shot by remember { mutableStateOf<Uri?>(null) }
    val takePhoto = rememberLauncherForActivityResult(ActivityResultContracts.TakePicture()) { ok ->
        val uri = shot
        if (ok && uri != null) scope.launch { Pictures.forMessage(context, uri)?.let { store.sendPhoto(user, it, ttl.seconds) } }
    }
    val takeVideo = rememberLauncherForActivityResult(ActivityResultContracts.CaptureVideo()) { ok ->
        val uri = shot
        if (ok && uri != null) { store.sendVideo(user, uri, ttl.seconds, replyTo); replyTo = null }
    }
    var wantsVideo by remember { mutableStateOf(false) }
    fun shoot() {
        val folder = File(context.cacheDir, "shots").apply { mkdirs() }
        folder.listFiles()?.filter { System.currentTimeMillis() - it.lastModified() > 3_600_000 }?.forEach { it.delete() }
        val uri = FileProvider.getUriForFile(context, "${context.packageName}.files", File(folder, "${System.currentTimeMillis()}" + if (wantsVideo) ".mp4" else ".jpg"))
        shot = uri
        try {
            if (wantsVideo) takeVideo.launch(uri) else takePhoto.launch(uri)
        } catch (_: Exception) {
            Toast.makeText(context, "На телефоне нет приложения камеры", Toast.LENGTH_SHORT).show()
        }
    }
    val cameraAccess = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) { ok ->
        if (ok) shoot() else Toast.makeText(context, "Разреши Pulse доступ к камере", Toast.LENGTH_SHORT).show()
    }
    val camera = { video: Boolean ->
        wantsVideo = video
        if (ContextCompat.checkSelfPermission(context, Manifest.permission.CAMERA) == PackageManager.PERMISSION_GRANTED) shoot()
        else cameraAccess.launch(Manifest.permission.CAMERA)
    }

    CompositionLocalProvider(LocalHaze provides haze, LocalSaved provides saved) {
        Box(Modifier.fillMaxSize().imePadding()) {
            Box(
                Modifier.fillMaxSize().haze(haze, HazeStyle(tint = soft.paper.copy(alpha = 0.62f)))
                    .background(soft.paper).background(tone.fill.copy(alpha = 0.05f))
            ) {
                LazyColumn(
                    Modifier.fillMaxSize(), list, reverseLayout = true,
                    contentPadding = PaddingValues(
                        start = 12.dp, end = 12.dp, bottom = with(density) { composerHeight.toDp() } + 4.dp,
                        top = WindowInsets.statusBars.asPaddingValues().calculateTopPadding() + if (searching) 118.dp else 64.dp
                    )
                ) {
                    itemsIndexed(shown, key = { _, m -> m.id }) { i, msg ->
                        val older = shown.getOrNull(i + 1)
                        val newDay = older == null || !When.sameDay(older.time, msg.time)
                        Column {
                            if (newDay) {
                                Text(When.day(msg.time), Modifier.align(Alignment.CenterHorizontally).padding(vertical = 14.dp), color = soft.quiet, fontSize = 13.sp, fontWeight = FontWeight.Medium)
                            }
                            Spacer(Modifier.height(if (!newDay && older?.mine != msg.mine) 10.dp else 3.dp))
                            Bubble(
                                store, voice, user, msg, tone,
                                onReply = { replyTo = msg; editing = null; focus.requestFocus() },
                                onEdit = { editing = msg; replyTo = null; text = msg.text; focus.requestFocus() },
                                onForward = { forwarding = msg },
                                onDelete = { deleting = msg },
                                onPhoto = { photo = msg },
                                onOpen = {
                                    if (!store.isHere(msg)) store.download(user, msg.id)
                                    else if (msg.kind == "video") { voice.stopPlaying(); movie = msg }
                                    else openFile(context, store, msg)
                                },
                                onQuote = { id ->
                                    val at = shown.indexOfFirst { it.id == id }
                                    if (at >= 0) scope.launch { list.animateScrollToItem(at) }
                                }
                            )
                        }
                    }
                }
                if (shown.isEmpty()) {
                    Text(if (searching) "Ничего не нашлось" else if (saved) "Сохраняй сюда заметки, фото и файлы. Они остаются на этом телефоне" else "Напиши первое сообщение", Modifier.align(Alignment.Center).padding(horizontal = 40.dp), color = soft.quiet, textAlign = TextAlign.Center)
                }
            }

            // Header: messages scroll under it
            Column(Modifier.statusBarsPadding().padding(horizontal = 12.dp, vertical = 6.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    GlassIcon(Icons.AutoMirrored.Rounded.ArrowBack, "Назад", tone.text(), onBack)
                    Row(
                        Modifier.weight(1f).height(46.dp).glass(CircleShape, tone.text()).clickable(enabled = !saved, onClickLabel = "Профиль", onClick = onPerson).padding(start = 6.dp, end = 14.dp),
                        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)
                    ) {
                        ChatAvatar(store, user, 34.dp)
                        Column {
                            val typing = store.typing.containsKey(user)
                            Text(store.name(user), fontSize = 16.sp, lineHeight = 19.sp, fontWeight = FontWeight.SemiBold, maxLines = 1, overflow = TextOverflow.Ellipsis)
                            val status = if (typing) "печатает…" else if (saved) "видишь только ты" else person?.status
                            if (status != null) Text(status, color = if (typing) tone.text() else soft.quiet, fontSize = 12.sp, lineHeight = 15.sp, maxLines = 1, overflow = TextOverflow.Ellipsis)
                        }
                    }
                    GlassIcon(if (searching) Icons.Rounded.Close else Icons.Outlined.Search, if (searching) "Закрыть поиск" else "Поиск в чате", tone.text()) {
                        searching = !searching
                        query = ""
                    }
                }
                if (searching) GlassField(query, { query = it }, "Искать в чате", Modifier.fillMaxWidth(), 1)
            }

            // Composer
            Column(
                Modifier.align(Alignment.BottomCenter).onSizeChanged { composerHeight = it.height }
                    .windowInsetsPadding(WindowInsets.navigationBars).padding(horizontal = 12.dp, vertical = 8.dp),
                verticalArrangement = Arrangement.spacedBy(6.dp)
            ) {
                (editing ?: replyTo)?.let { msg ->
                    Row(
                        Modifier.fillMaxWidth().height(50.dp).glass(RoundedCornerShape(20.dp)).padding(start = 16.dp),
                        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)
                    ) {
                        Icon(if (editing != null) Icons.Outlined.Edit else Icons.AutoMirrored.Outlined.Reply, null, Modifier.size(20.dp), tint = tone.text())
                        Column(Modifier.weight(1f)) {
                            Text(if (editing != null) "Изменение" else if (msg.mine) "Ответ себе" else "Ответ: ${store.name(user)}", color = tone.text(), fontSize = 13.sp, lineHeight = 17.sp, fontWeight = FontWeight.SemiBold, maxLines = 1)
                            Text(msg.text, color = soft.quiet, fontSize = 13.sp, lineHeight = 17.sp, maxLines = 1, overflow = TextOverflow.Ellipsis)
                        }
                        Box(Modifier.size(48.dp).clickable(onClickLabel = "Отмена") {
                            if (editing != null) text = ""
                            editing = null
                            replyTo = null
                        }, contentAlignment = Alignment.Center) { Icon(Icons.Rounded.Close, "Отмена", Modifier.size(20.dp), tint = soft.quiet) }
                    }
                }
                if (store.preparing > 0) {
                    Row(Modifier.height(38.dp).glass(CircleShape).padding(horizontal = 16.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                        CircularProgressIndicator(Modifier.size(16.dp), strokeWidth = 2.dp, color = tone.text())
                        Text("Готовим к отправке…", fontSize = 13.sp)
                    }
                }
                Row(verticalAlignment = Alignment.Bottom, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    if (!voice.recording) {
                        AttachButton(
                            tone, ttl, { ttl = it },
                            onPhoto = { picker.launch(PickVisualMediaRequest(ActivityResultContracts.PickVisualMedia.ImageOnly)) },
                            onVideo = { videoPicker.launch(PickVisualMediaRequest(ActivityResultContracts.PickVisualMedia.VideoOnly)) },
                            onFile = { filePicker.launch(arrayOf("*/*")) },
                            onCamera = camera
                        )
                        var lastTyping by remember { mutableLongStateOf(0L) }
                        GlassField(
                            text,
                            {
                                text = it
                                val now = System.currentTimeMillis()
                                if (!saved && it.isNotBlank() && now - lastTyping > 3_000) {
                                    lastTyping = now
                                    store.relay.sendTyping(user)
                                }
                            },
                            if (ttl != TTLOption.OFF) "Исчезнет через ${ttl.label}" else if (saved) "Заметка" else "Сообщение", Modifier.weight(1f).focusRequester(focus), 6
                        ) {
                            if (text.isEmpty() && editing == null) {
                                FieldButton(Icons.Outlined.EmojiEmotions, "Стикеры") { stickers = !stickers }
                                FieldButton(Icons.Outlined.MotionPhotosOn, "Записать кружок") { stickers = false; voice.stopPlaying(); circling = true }
                            }
                        }
                    }
                    if (text.isNotBlank() && !voice.recording) {
                        FilledIcon(
                            if (editing != null) Icons.Rounded.Check else Icons.Rounded.ArrowUpward, if (editing != null) "Сохранить" else "Отправить", tone,
                            Modifier.clip(CircleShape).clickable {
                                val old = editing
                                if (old != null) store.edit(user, old, text) else store.sendText(user, text, ttl.seconds, replyTo)
                                editing = null
                                replyTo = null
                                text = ""
                            }
                        )
                    } else {
                        Recorder(voice, tone) { clip ->
                            store.sendVoice(user, clip, ttl.seconds, replyTo)
                            replyTo = null
                        }
                    }
                }
                if (stickers && text.isEmpty()) {
                    Column(Modifier.fillMaxWidth().glass(RoundedCornerShape(26.dp)).padding(14.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
                        Sticker.all.indices.chunked(3).forEach { row ->
                            Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceEvenly) {
                                row.forEach { index ->
                                    StickerView(index, Modifier.size(92.dp).clip(RoundedCornerShape(22.dp)).clickable {
                                        store.sendSticker(user, index, ttl.seconds, replyTo)
                                        replyTo = null
                                        stickers = false
                                    })
                                }
                            }
                        }
                    }
                }
            }
            movie?.let { MovieViewer(store.mediaFile(it.id)) { movie = null } }
        }
    }

    if (circling) CircleRecorder(tone, { circling = false }) { file ->
        circling = false
        store.sendCircle(user, file, ttl.seconds, replyTo)
        replyTo = null
    }
    photo?.let { PhotoViewer(store.mediaFile(it.id)) { photo = null } }
    forwarding?.let { msg ->
        ModalBottomSheet(onDismissRequest = { forwarding = null }, containerColor = soft.paper) {
            Text("Кому переслать", Modifier.padding(horizontal = 20.dp, vertical = 8.dp), fontSize = 20.sp, fontWeight = FontWeight.SemiBold)
            LazyColumn(contentPadding = PaddingValues(bottom = 32.dp)) {
                itemsIndexed(store.rooms.sortedByDescending { it.updated }, key = { _, r -> r.user }) { _, room ->
                    Row(
                        Modifier.fillMaxWidth().clickable { store.forward(msg, room.user); forwarding = null }.padding(horizontal = 20.dp, vertical = 9.dp),
                        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(14.dp)
                    ) {
                        ChatAvatar(store, room.user, 42.dp)
                        Text(store.name(room.user), fontSize = 17.sp)
                    }
                }
            }
        }
    }
    deleting?.let { msg ->
        AlertDialog(
            onDismissRequest = { deleting = null },
            title = { Text("Удалить сообщение?") },
            text = { if (msg.mine && !saved) Text("У собеседника оно тоже исчезнет, если выбрать «У обоих».") },
            confirmButton = {
                Row {
                    TextButton(onClick = { store.delete(user, msg, false); deleting = null }) { Text("У меня", color = soft.danger) }
                    if (msg.mine && !saved) TextButton(onClick = { store.delete(user, msg, true); deleting = null }) { Text("У обоих", color = soft.danger) }
                }
            },
            dismissButton = { TextButton(onClick = { deleting = null }) { Text("Отмена") } }
        )
    }
}

@Composable
private fun GlassField(value: String, onChange: (String) -> Unit, hint: String, modifier: Modifier, maxLines: Int, end: @Composable RowScope.() -> Unit = {}) {
    val soft = LocalSoft.current
    BasicTextField(
        value, onChange, modifier, maxLines = maxLines, singleLine = maxLines == 1, cursorBrush = SolidColor(soft.brand),
        textStyle = LocalTextStyle.current.copy(color = soft.ink, fontSize = 16.sp, lineHeight = 21.sp)
    ) { field ->
        Row(Modifier.heightIn(min = 46.dp).glass(RoundedCornerShape(23.dp)), verticalAlignment = Alignment.CenterVertically) {
            Box(Modifier.weight(1f).padding(start = 16.dp, end = 8.dp, top = 12.dp, bottom = 12.dp), contentAlignment = Alignment.CenterStart) {
                if (value.isEmpty()) Text(hint, color = soft.quiet, fontSize = 16.sp, lineHeight = 21.sp, maxLines = 1, overflow = TextOverflow.Ellipsis)
                field()
            }
            end()
        }
    }
}

@Composable
private fun FieldButton(icon: ImageVector, label: String, onClick: () -> Unit) {
    Box(Modifier.size(42.dp).clip(CircleShape).clickable(onClickLabel = label, onClick = onClick), contentAlignment = Alignment.Center) {
        Icon(icon, label, Modifier.size(22.dp), tint = LocalSoft.current.quiet)
    }
}

@Composable
private fun AttachButton(tone: Tone, ttl: TTLOption, onTtl: (TTLOption) -> Unit, onPhoto: () -> Unit, onVideo: () -> Unit, onFile: () -> Unit, onCamera: (video: Boolean) -> Unit) {
    var open by remember { mutableStateOf(false) }
    Box {
        GlassIcon(if (ttl == TTLOption.OFF) Icons.Rounded.Add else Icons.Outlined.Timer, "Прикрепить", tone.text()) { open = true }
        DropdownMenu(open, { open = false }) {
            DropdownMenuItem({ Text("Фото") }, { open = false; onPhoto() }, leadingIcon = { Icon(Icons.Outlined.Photo, null) })
            DropdownMenuItem({ Text("Видео") }, { open = false; onVideo() }, leadingIcon = { Icon(Icons.Outlined.Videocam, null) })
            DropdownMenuItem({ Text("Файл") }, { open = false; onFile() }, leadingIcon = { Icon(Icons.AutoMirrored.Outlined.InsertDriveFile, null) })
            DropdownMenuItem({ Text("Снять фото") }, { open = false; onCamera(false) }, leadingIcon = { Icon(Icons.Outlined.PhotoCamera, null) })
            DropdownMenuItem({ Text("Снять видео") }, { open = false; onCamera(true) }, leadingIcon = { Icon(Icons.Outlined.PhotoCamera, null) })
            Text("Самоуничтожение", Modifier.padding(horizontal = 12.dp, vertical = 8.dp), color = LocalSoft.current.quiet, fontSize = 13.sp)
            TTLOption.entries.forEach { option ->
                DropdownMenuItem({ Text(option.label) }, { open = false; onTtl(option) }, trailingIcon = { if (option == ttl) Icon(Icons.Rounded.Check, "Выбрано") })
            }
        }
    }
}

private fun clock(seconds: Int) = "%d:%02d".format(seconds / 60, seconds % 60)

/** Hold to record, slide left to cancel, slide up to lock. */
@Composable
private fun RowScope.Recorder(voice: Voice, tone: Tone, onClip: (VoiceClip) -> Unit) {
    val soft = LocalSoft.current
    val context = LocalContext.current
    val density = LocalDensity.current
    var locked by remember { mutableStateOf(false) }
    val send by rememberUpdatedState(onClip)
    val permission = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) { ok ->
        Toast.makeText(context, if (ok) "Удерживай микрофон, чтобы записать" else "Без доступа к микрофону голосовое не записать", Toast.LENGTH_SHORT).show()
    }
    fun begin(): Boolean {
        if (ContextCompat.checkSelfPermission(context, Manifest.permission.RECORD_AUDIO) != PackageManager.PERMISSION_GRANTED) {
            permission.launch(Manifest.permission.RECORD_AUDIO)
            return false
        }
        locked = false
        return voice.start()
    }
    fun finish() {
        locked = false
        voice.finish()?.let { send(it) }
    }
    fun cancel() {
        locked = false
        voice.cancel()
    }

    if (voice.recording) {
        if (locked) GlassIcon(Icons.Outlined.Delete, "Удалить запись", soft.danger) { cancel() }
        Row(Modifier.weight(1f).height(46.dp).glass(CircleShape).padding(horizontal = 16.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
            Box(Modifier.size(9.dp).background(soft.danger, CircleShape))
            Text(clock(voice.seconds), fontSize = 16.sp)
            Spacer(Modifier.weight(1f))
            if (!locked) Text("Влево: отмена, вверх: закрепить", color = soft.quiet, fontSize = 12.sp, maxLines = 1, overflow = TextOverflow.Ellipsis)
        }
    }
    if (voice.recording && locked) {
        FilledIcon(Icons.Rounded.ArrowUpward, "Отправить запись", tone, Modifier.clip(CircleShape).clickable { finish() })
    } else {
        FilledIcon(
            Icons.Rounded.Mic, "Голосовое сообщение", tone,
            Modifier.scale(if (voice.recording) 1.2f else 1f)
                .semantics { onClick("Записать голосовое") { if (begin()) locked = true; true } }
                .pointerInput(Unit) {
                    val up = with(density) { 60.dp.toPx() }
                    val left = with(density) { 90.dp.toPx() }
                    awaitEachGesture {
                        val down = awaitFirstDown()
                        down.consume()
                        if (!begin()) return@awaitEachGesture
                        while (true) {
                            val change = awaitPointerEvent().changes.firstOrNull { it.id == down.id }
                            if (change == null) { cancel(); break }
                            val move = change.position - down.position
                            val released = change.changedToUp()
                            change.consume()
                            if (move.y < -up) { locked = true; break }
                            if (move.x < -left) { cancel(); break }
                            if (released) {
                                if (change.uptimeMillis - down.uptimeMillis < 350) {
                                    cancel()
                                    Toast.makeText(context, "Удерживай, чтобы записать", Toast.LENGTH_SHORT).show()
                                } else finish()
                                break
                            }
                        }
                    }
                }
        )
    }
}

@Composable
private fun Bubble(
    store: ChatStore, voice: Voice, user: String, msg: OnlineMessage, tone: Tone,
    onReply: () -> Unit, onEdit: () -> Unit, onForward: () -> Unit, onDelete: () -> Unit, onPhoto: () -> Unit, onOpen: () -> Unit, onQuote: (String) -> Unit
) {
    val soft = LocalSoft.current
    val clipboard = LocalClipboardManager.current
    val main = if (msg.mine) Color.White else soft.ink
    val bare = msg.kind == "sticker" || msg.kind == "circle"
    val context = LocalContext.current
    var watching by remember(msg.id) { mutableStateOf(false) }
    val quiet = if (msg.mine && !bare) Color.White.copy(alpha = 0.85f) else soft.quiet
    var menu by remember { mutableStateOf(false) }
    var pull by remember { mutableFloatStateOf(0f) }
    val reach = with(LocalDensity.current) { 64.dp.toPx() }
    val reply by rememberUpdatedState(onReply)

    Box(
        Modifier.fillMaxWidth().pointerInput(msg.id) {
            detectHorizontalDragGestures(
                onDragEnd = { if (pull < -reach * 0.7f) reply(); pull = 0f },
                onDragCancel = { pull = 0f }
            ) { change, by ->
                val next = (pull + by).coerceIn(-reach, 0f)
                if (next != pull) change.consume()
                pull = next
            }
        }
    ) {
        if (pull < 0) {
            Icon(Icons.AutoMirrored.Outlined.Reply, null, Modifier.align(Alignment.CenterEnd).size(22.dp), tint = tone.text().copy(alpha = -pull / reach))
        }
        Column(
            Modifier.align(if (msg.mine) Alignment.CenterEnd else Alignment.CenterStart).padding(end = if (msg.status == Status.FAILED) 36.dp else 0.dp).offset { IntOffset(pull.roundToInt(), 0) },
            horizontalAlignment = if (msg.mine) Alignment.End else Alignment.Start, verticalArrangement = Arrangement.spacedBy(4.dp)
        ) {
            Box {
                Column(
                    Modifier.widthIn(max = 300.dp).clip(RoundedCornerShape(if (bare) 4.dp else 20.dp)).background(if (bare) Color.Transparent else if (msg.mine) tone.fill else soft.card)
                        .combinedClickable(onClick = {
                            when (msg.kind) {
                                "photo" -> onPhoto()
                                "video", "file" -> onOpen()
                                "circle" -> if (store.isHere(msg)) { voice.stopPlaying(); watching = !watching } else store.download(user, msg.id)
                            }
                        }, onLongClick = { menu = true }, onLongClickLabel = "Действия с сообщением")
                        .padding(horizontal = if (bare) 2.dp else 13.dp, vertical = if (bare) 2.dp else 9.dp),
                    verticalArrangement = Arrangement.spacedBy(6.dp)
                ) {
                    msg.forwardedFrom?.let { Text("Переслано: $it", color = quiet, fontSize = 13.sp) }
                    msg.replyText?.let { quote ->
                        Text(
                            quote,
                            Modifier.clip(RoundedCornerShape(10.dp)).background((if (msg.mine) Color.White else tone.fill).copy(alpha = 0.14f))
                                .clickable { msg.replyId?.let(onQuote) }.padding(horizontal = 10.dp, vertical = 6.dp),
                            color = quiet, fontSize = 13.sp, maxLines = 2, overflow = TextOverflow.Ellipsis
                        )
                    }
                    when (msg.kind) {
                        "photo" -> {
                            val picture = rememberPhoto(store.mediaFile(msg.id))
                            val ratio = picture?.let { it.width.toFloat() / it.height } ?: 1f
                            Box(Modifier.width(250.dp).height((250 / ratio).coerceIn(120f, 320f).dp).clip(RoundedCornerShape(14.dp)).background(soft.ink.copy(alpha = 0.08f))) {
                                if (picture != null) Image(picture, "Фото", Modifier.fillMaxSize(), contentScale = ContentScale.Crop)
                            }
                            Footer(msg, quiet, Modifier.align(Alignment.End))
                        }
                        "voice" -> VoiceContent(store, voice, msg, tone, main, quiet)
                        "sticker" -> {
                            StickerView(msg.sticker, Modifier.size(136.dp))
                            Footer(msg, quiet, Modifier.align(Alignment.End))
                        }
                        "circle" -> {
                            CircleContent(store, msg, watching) { watching = false }
                            Row(Modifier.width(200.dp), horizontalArrangement = Arrangement.SpaceBetween) {
                                Text(if (msg.lost) "Больше не хранится" else clock(msg.duration.roundToInt()), color = quiet, fontSize = 12.sp, lineHeight = 15.sp)
                                Footer(msg, quiet)
                            }
                        }
                        "video" -> VideoContent(store, msg, quiet)
                        "file" -> FileContent(store, msg, tone, main, quiet)
                        else -> TextWithFooter(msg, main, quiet)
                    }
                }
                DropdownMenu(menu, { menu = false }) {
                    Row(Modifier.padding(horizontal = 6.dp)) {
                        listOf("❤️", "👍", "😂", "😮", "😢", "🔥").forEach { emoji ->
                            Box(Modifier.size(44.dp).clip(CircleShape).clickable { menu = false; store.react(user, msg, emoji) }, contentAlignment = Alignment.Center) { Text(emoji, fontSize = 22.sp) }
                        }
                    }
                    DropdownMenuItem({ Text("Ответить") }, { menu = false; onReply() }, leadingIcon = { Icon(Icons.AutoMirrored.Outlined.Reply, null) })
                    if (msg.kind == "text") {
                        DropdownMenuItem({ Text("Скопировать") }, { menu = false; clipboard.setText(AnnotatedString(msg.text)) }, leadingIcon = { Icon(Icons.Outlined.ContentCopy, null) })
                        if (msg.mine && msg.status >= Status.SENT) DropdownMenuItem({ Text("Изменить") }, { menu = false; onEdit() }, leadingIcon = { Icon(Icons.Outlined.Edit, null) })
                    }
                    if (store.isHere(msg)) DropdownMenuItem({ Text("Поделиться") }, { menu = false; shareFile(context, store, msg) }, leadingIcon = { Icon(Icons.Outlined.Share, null) })
                    if (msg.ttl == 0 && (msg.info == null || store.isHere(msg))) DropdownMenuItem({ Text("Переслать") }, { menu = false; onForward() }, leadingIcon = { Icon(Icons.AutoMirrored.Outlined.Forward, null) })
                    DropdownMenuItem({ Text("Удалить", color = soft.danger) }, { menu = false; onDelete() }, leadingIcon = { Icon(Icons.Outlined.Delete, null, tint = soft.danger) })
                }
            }
            if (msg.reactions.isNotEmpty()) {
                Row(horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                    msg.reactions.toSortedMap().forEach { (who, emoji) ->
                        Text(emoji, Modifier.clip(CircleShape).background(tone.wash).clickable(enabled = who == "me") { store.react(user, msg, emoji) }.padding(horizontal = 9.dp, vertical = 4.dp), fontSize = 15.sp)
                    }
                }
            }
            if (msg.status == Status.FAILED) {
                Text("Не доставлено. Повторить", Modifier.clip(CircleShape).clickable { store.retry(user, msg) }.padding(horizontal = 8.dp, vertical = 8.dp), color = soft.danger, fontSize = 13.sp, fontWeight = FontWeight.Medium)
            }
        }
        if (msg.status == Status.FAILED) {
            Box(
                Modifier.align(Alignment.CenterEnd).size(width = 36.dp, height = 44.dp)
                    .clickable(onClickLabel = "Отправить ещё раз") { store.retry(user, msg) },
                contentAlignment = Alignment.Center
            ) {
                Box(Modifier.size(22.dp).background(Color(0xFFD93A32), CircleShape), contentAlignment = Alignment.Center) {
                    Text("!", color = Color.White, fontSize = 15.sp, lineHeight = 15.sp, fontWeight = FontWeight.Bold)
                }
            }
        }
    }
}

@Composable
private fun Footer(msg: OnlineMessage, color: Color, modifier: Modifier = Modifier) {
    Row(modifier, verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(4.dp)) {
        if (msg.ttl > 0) Icon(Icons.Outlined.Timer, "Исчезнет", Modifier.size(12.dp), tint = color)
        Text((if (msg.edited) "изменено " else "") + When.time(msg.time), color = color, fontSize = 12.sp, lineHeight = 15.sp)
        if (msg.mine && msg.status != Status.FAILED && !LocalSaved.current) StatusMark(msg.status, color)
    }
}

/** Short texts share a line with the time, long ones get it underneath. */
@Composable
private fun TextWithFooter(msg: OnlineMessage, main: Color, quiet: Color) {
    if (msg.text.length <= 22 && '\n' !in msg.text) {
        Row(verticalAlignment = Alignment.Bottom, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
            Text(msg.text, Modifier.weight(1f, fill = false), color = main, fontSize = 16.sp, lineHeight = 21.sp)
            Footer(msg, quiet)
        }
    } else {
        Column(horizontalAlignment = Alignment.End) {
            Text(msg.text, color = main, fontSize = 16.sp, lineHeight = 21.sp)
            Footer(msg, quiet)
        }
    }
}

@Composable
private fun VoiceContent(store: ChatStore, voice: Voice, msg: OnlineMessage, tone: Tone, main: Color, quiet: Color) {
    val playing = voice.playingId == msg.id
    val seconds = msg.duration.roundToInt()
    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
        Box(
            Modifier.size(44.dp).clip(CircleShape).background(if (msg.mine) Color.White else tone.fill)
                .clickable { voice.toggle(msg.id, store.mediaFile(msg.id)) }
                .semantics { contentDescription = if (playing) "Остановить голосовое" else "Слушать голосовое, $seconds секунд" },
            contentAlignment = Alignment.Center
        ) { Icon(if (playing) Icons.Rounded.Pause else Icons.Rounded.PlayArrow, null, tint = if (msg.mine) tone.fill else Color.White) }
        Column(Modifier.width(168.dp), verticalArrangement = Arrangement.spacedBy(4.dp)) {
            Row(Modifier.fillMaxWidth().height(24.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.SpaceBetween) {
                msg.wave.ifEmpty { List(32) { 12 } }.forEach { level ->
                    Box(Modifier.width(2.5.dp).height((4 + 20 * level / 100f).dp).background(main.copy(alpha = if (playing) 1f else 0.6f), CircleShape))
                }
            }
            Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween) {
                Text(clock(seconds), color = quiet, fontSize = 12.sp, lineHeight = 15.sp)
                Footer(msg, quiet)
            }
        }
    }
}

private fun transferText(store: ChatStore, msg: OnlineMessage): String? =
    if (msg.lost) "Больше не хранится" else store.transfers[msg.id]?.let { "${if (msg.mine && !msg.ready) "Отправляем" else "Скачиваем"}, ${(it * 100).toInt()}%" }

@Composable
private fun ColumnScope.VideoContent(store: ChatStore, msg: OnlineMessage, quiet: Color) {
    val here = store.isHere(msg)
    val picture = msg.preview?.let { Pictures.avatar(it) }
    val ratio = msg.info?.let { if (it.w > 0 && it.h > 0) it.w.toFloat() / it.h else null } ?: 1f
    Box(
        Modifier.width(250.dp).height((250 / ratio).coerceIn(120f, 320f).dp).clip(RoundedCornerShape(14.dp)).background(Color.Black.copy(alpha = 0.25f)),
        contentAlignment = Alignment.Center
    ) {
        if (picture != null) Image(picture, "Видео", Modifier.fillMaxSize(), contentScale = ContentScale.Crop)
        TransferMark(store.transfers[msg.id], here, msg.lost)
        Text(
            transferText(store, msg) ?: if (here) clock(msg.duration.roundToInt()) else msg.info?.sizeText ?: "",
            Modifier.align(Alignment.TopStart).padding(8.dp).background(Color.Black.copy(alpha = 0.45f), CircleShape).padding(horizontal = 9.dp, vertical = 4.dp),
            color = Color.White, fontSize = 12.sp, lineHeight = 15.sp
        )
    }
    Footer(msg, quiet, Modifier.align(Alignment.End))
}

@Composable
private fun ColumnScope.FileContent(store: ChatStore, msg: OnlineMessage, tone: Tone, main: Color, quiet: Color) {
    val waits = !store.isHere(msg) && !msg.lost && msg.id !in store.transfers
    Row(Modifier.widthIn(min = 190.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
        Box(Modifier.size(44.dp).background(if (msg.mine) Color.White else tone.fill, CircleShape), contentAlignment = Alignment.Center) {
            Icon(if (waits) Icons.Rounded.ArrowDownward else Icons.AutoMirrored.Outlined.InsertDriveFile, null, Modifier.size(22.dp), tint = if (msg.mine) tone.fill else Color.White)
        }
        Column {
            Text(msg.text, color = main, fontSize = 16.sp, lineHeight = 20.sp, fontWeight = FontWeight.Medium, maxLines = 2, overflow = TextOverflow.Ellipsis)
            Text(transferText(store, msg) ?: msg.info?.sizeText ?: "", color = quiet, fontSize = 13.sp, lineHeight = 17.sp)
        }
    }
    Footer(msg, quiet, Modifier.align(Alignment.End))
}

private fun fileIntent(context: Context, store: ChatStore, msg: OnlineMessage, action: String): Intent {
    val name = msg.info?.safeName ?: "file"
    val uri = FileProvider.getUriForFile(context, "${context.packageName}.files", store.mediaFile(msg.id), name)
    val type = MimeTypeMap.getSingleton().getMimeTypeFromExtension(name.substringAfterLast('.', "").lowercase()) ?: "application/octet-stream"
    val intent = Intent(action).addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
    return if (action == Intent.ACTION_VIEW) intent.setDataAndType(uri, type)
    else intent.setType(type).putExtra(Intent.EXTRA_STREAM, uri).apply { clipData = android.content.ClipData.newRawUri(name, uri) }
}

private fun openFile(context: Context, store: ChatStore, msg: OnlineMessage) = try {
    context.startActivity(fileIntent(context, store, msg, Intent.ACTION_VIEW))
} catch (_: Exception) {
    shareFile(context, store, msg) // nothing opens this type, so at least let it be saved elsewhere
}

private fun shareFile(context: Context, store: ChatStore, msg: OnlineMessage) = try {
    context.startActivity(Intent.createChooser(fileIntent(context, store, msg, Intent.ACTION_SEND), null))
} catch (_: Exception) {
    Toast.makeText(context, "Не удалось открыть файл", Toast.LENGTH_SHORT).show()
}

@Composable
private fun MovieViewer(file: File, onClose: () -> Unit) {
    val context = LocalContext.current
    Box(Modifier.fillMaxSize().background(Color.Black).clickable(enabled = false) {}, contentAlignment = Alignment.Center) {
        AndroidView({ ctx ->
            VideoView(ctx).apply {
                val controls = MediaController(ctx)
                controls.setAnchorView(this)
                setMediaController(controls)
                setOnPreparedListener { start() }
                setOnErrorListener { _, _, _ -> Toast.makeText(ctx, "Не удалось открыть видео", Toast.LENGTH_SHORT).show(); onClose(); true }
                setVideoPath(file.path)
            }
        }, onRelease = { it.stopPlayback() })
        Row(Modifier.align(Alignment.TopCenter).fillMaxWidth().statusBarsPadding().padding(14.dp), horizontalArrangement = Arrangement.SpaceBetween) {
            GlassIcon(Icons.Rounded.Close, "Закрыть", onClick = onClose)
            if (Build.VERSION.SDK_INT >= 29) GlassIcon(Icons.Outlined.Download, "Сохранить в галерею") {
                Toast.makeText(context, if (saveMedia(context, file, true)) "Сохранено в галерею" else "Не удалось сохранить", Toast.LENGTH_SHORT).show()
            }
        }
    }
}

@Composable
private fun PhotoViewer(file: File, onClose: () -> Unit) {
    val context = LocalContext.current
    val picture = rememberPhoto(file)
    var zoom by remember { mutableFloatStateOf(1f) }
    var shift by remember { mutableStateOf(Offset.Zero) }
    Dialog(onClose, DialogProperties(usePlatformDefaultWidth = false, decorFitsSystemWindows = false)) {
        Box(Modifier.fillMaxSize().background(Color.Black)) {
            if (picture != null) {
                Image(
                    picture, "Фото",
                    Modifier.fillMaxSize()
                        .pointerInput(Unit) { detectTapGestures(onDoubleTap = { zoom = if (zoom > 1f) 1f else 2.5f; shift = Offset.Zero }) }
                        .pointerInput(Unit) {
                            detectTransformGestures { _, pan, by, _ ->
                                zoom = (zoom * by).coerceIn(1f, 5f)
                                shift = if (zoom > 1f) shift + pan else Offset.Zero
                            }
                        }
                        .graphicsLayer { scaleX = zoom; scaleY = zoom; translationX = shift.x; translationY = shift.y },
                    contentScale = ContentScale.Fit
                )
            }
            Row(Modifier.fillMaxWidth().statusBarsPadding().padding(14.dp), horizontalArrangement = Arrangement.SpaceBetween) {
                GlassIcon(Icons.Rounded.Close, "Закрыть", onClick = onClose)
                if (Build.VERSION.SDK_INT >= 29) GlassIcon(Icons.Outlined.Download, "Сохранить в галерею") {
                    Toast.makeText(context, if (saveMedia(context, file, false)) "Сохранено в галерею" else "Не удалось сохранить", Toast.LENGTH_SHORT).show()
                }
            }
        }
    }
}

private fun saveMedia(context: Context, file: File, video: Boolean): Boolean = try {
    val values = ContentValues().apply {
        put(MediaStore.MediaColumns.DISPLAY_NAME, "pulse_${System.currentTimeMillis()}" + if (video) ".mp4" else ".jpg")
        put(MediaStore.MediaColumns.MIME_TYPE, if (video) "video/mp4" else "image/jpeg")
        if (Build.VERSION.SDK_INT >= 29) put(MediaStore.MediaColumns.RELATIVE_PATH, if (video) "Movies/Pulse" else "Pictures/Pulse")
    }
    val uri = context.contentResolver.insert(if (video) MediaStore.Video.Media.EXTERNAL_CONTENT_URI else MediaStore.Images.Media.EXTERNAL_CONTENT_URI, values)!!
    context.contentResolver.openOutputStream(uri)!!.use { out -> file.inputStream().use { it.copyTo(out) } }
    true
} catch (_: Exception) {
    false
}
