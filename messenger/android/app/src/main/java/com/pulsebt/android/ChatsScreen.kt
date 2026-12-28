package com.pulsebt.android

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.asPaddingValues
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBars
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.Delete
import androidx.compose.material.icons.outlined.NotificationsOff
import androidx.compose.material.icons.outlined.PushPin
import androidx.compose.material.icons.outlined.Search
import androidx.compose.material.icons.rounded.Close
import androidx.compose.material.icons.rounded.Verified
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.Icon
import androidx.compose.material3.LocalTextStyle
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.text.withStyle
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import dev.chrisbanes.haze.HazeState
import dev.chrisbanes.haze.HazeStyle
import dev.chrisbanes.haze.haze
import kotlinx.coroutines.delay

@Composable
fun ChatsScreen(store: ChatStore, onOpen: (String) -> Unit, onPerson: (String) -> Unit, onNearbyRoom: (ChatRoom) -> Unit) {
    val soft = LocalSoft.current
    val haze = remember { HazeState() }
    var searching by remember { mutableStateOf(false) }
    var query by remember { mutableStateOf("") }
    var deleting by remember { mutableStateOf<String?>(null) }
    val q = OnlineRelayManager.clean(query)

    LaunchedEffect(q) {
        if (q.isNotEmpty()) delay(250)
        store.relay.searchUsers(q)
    }
    LaunchedEffect(Unit) { store.rooms.toList().forEach { store.withPeer(it.user) } }

    val rooms = store.rooms.filter { q.isEmpty() || it.user.contains(q) || store.name(it.user).lowercase().contains(q) }
        .sortedWith(compareByDescending<OnlineRoom> { it.pinned }.thenByDescending { it.updated })
    val nearby = store.mesh.rooms.filter { it.id != "global" && (q.isEmpty() || it.title.lowercase().contains(q)) }

    CompositionLocalProvider(LocalHaze provides haze) {
        Box(Modifier.fillMaxSize()) {
            LazyColumn(
                Modifier.fillMaxSize().haze(haze, HazeStyle(tint = soft.paper.copy(alpha = 0.62f))).background(soft.paper),
                contentPadding = PaddingValues(top = WindowInsets.statusBars.asPaddingValues().calculateTopPadding() + 64.dp, bottom = 120.dp)
            ) {
                items(rooms, key = { it.user }) { room ->
                    ChatRow(store, room, onOpen = { onOpen(room.user) }, onDelete = { deleting = room.user })
                }
                if (nearby.isNotEmpty()) {
                    item(key = "nearby") { SectionTitle("Без интернета") }
                    items(nearby, key = { "ble:" + it.id }) { room -> NearbyRow(room) { onNearbyRoom(room) } }
                }
                if (q.isNotEmpty()) {
                    val people = store.relay.searchResults.filter { it.username != store.username }
                    item(key = "people") { SectionTitle(if (people.isEmpty()) "Никого не нашли" else "Люди") }
                    items(people, key = { "person:" + it.username }) { person -> PersonRow(person) { onPerson(person.username) } }
                } else if (rooms.none { it.user != ChatStore.SAVED } && nearby.isEmpty()) {
                    item(key = "empty") {
                        Column(Modifier.fillMaxWidth().padding(top = 90.dp, start = 40.dp, end = 40.dp), horizontalAlignment = Alignment.CenterHorizontally) {
                            Text("Здесь появятся чаты", fontSize = 21.sp, fontWeight = FontWeight.SemiBold)
                            Text("Найди человека по @имени и напиши ему", Modifier.padding(top = 8.dp, bottom = 20.dp), color = soft.quiet, textAlign = TextAlign.Center)
                            Box(Modifier.widthIn(max = 240.dp)) { BigButton("Найти человека") { searching = true } }
                        }
                    }
                }
            }

            Row(
                Modifier.statusBarsPadding().fillMaxWidth().padding(horizontal = 14.dp, vertical = 6.dp),
                horizontalArrangement = Arrangement.spacedBy(8.dp)
            ) {
                if (searching) {
                    val focus = remember { FocusRequester() }
                    LaunchedEffect(Unit) { focus.requestFocus() }
                    Row(
                        Modifier.weight(1f).height(46.dp).glass(CircleShape).padding(horizontal = 16.dp),
                        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)
                    ) {
                        Icon(Icons.Outlined.Search, null, Modifier.size(20.dp), tint = soft.quiet)
                        BasicTextField(
                            query, { query = it }, Modifier.weight(1f).focusRequester(focus), singleLine = true, cursorBrush = SolidColor(soft.brand),
                            textStyle = LocalTextStyle.current.copy(color = soft.ink, fontSize = 16.sp)
                        ) { field ->
                            Box { if (query.isEmpty()) Text("Имя или @username", color = soft.quiet, fontSize = 16.sp); field() }
                        }
                    }
                    GlassIcon(Icons.Rounded.Close, "Закрыть поиск") { searching = false; query = "" }
                } else {
                    Row(Modifier.height(46.dp).glass(CircleShape).padding(horizontal = 18.dp), verticalAlignment = Alignment.CenterVertically) {
                        Text("Чаты", fontSize = 20.sp, fontWeight = FontWeight.SemiBold)
                        if (store.auth.isAuthenticated.value && !store.relay.isConnected) {
                            CircularProgressIndicator(Modifier.padding(start = 10.dp).size(16.dp), strokeWidth = 2.dp, color = soft.quiet)
                        }
                    }
                    Spacer(Modifier.weight(1f))
                    GlassIcon(Icons.Outlined.Search, "Поиск и новый чат") { searching = true }
                }
            }
        }
    }

    deleting?.let { user ->
        AlertDialog(
            onDismissRequest = { deleting = null },
            title = { Text(if (user == ChatStore.SAVED) "Очистить «Избранное»?" else "Удалить чат?") },
            text = { Text(if (user == ChatStore.SAVED) "Всё из «Избранного» исчезнет, копии нигде нет." else "Переписка с ${store.name(user)} исчезнет с этого телефона.") },
            confirmButton = { TextButton(onClick = { store.deleteRoom(user); deleting = null }) { Text("Удалить", color = soft.danger) } },
            dismissButton = { TextButton(onClick = { deleting = null }) { Text("Отмена") } }
        )
    }
}

@Composable
private fun SectionTitle(text: String) {
    Text(text, Modifier.padding(start = 20.dp, top = 18.dp, bottom = 6.dp), color = LocalSoft.current.quiet, fontWeight = FontWeight.SemiBold, fontSize = 15.sp)
}

@Composable
private fun ChatRow(store: ChatStore, room: OnlineRoom, onOpen: () -> Unit, onDelete: () -> Unit) {
    val soft = LocalSoft.current
    val person = store.people[room.user]
    val tone = store.tone(room.user)
    val last = store.messages[room.user]?.lastOrNull()
    val muted = store.isMuted(room.user)
    var menu by remember { mutableStateOf(false) }

    Box(Modifier.padding(horizontal = 8.dp, vertical = 1.dp)) {
        Row(
            Modifier.fillMaxWidth().clip(RoundedCornerShape(22.dp))
                .background(if (room.unread > 0) tone.wash else Color.Transparent)
                .combinedClickable(onClick = onOpen, onLongClick = { menu = true }, onLongClickLabel = "Действия с чатом")
                .padding(horizontal = 12.dp, vertical = 11.dp),
            verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(14.dp)
        ) {
            ChatAvatar(store, room.user, online = person?.online == true)
            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(3.dp)) {
                Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(5.dp)) {
                    Text(
                        store.name(room.user), Modifier.weight(1f, fill = false), fontSize = 17.sp, maxLines = 1, overflow = TextOverflow.Ellipsis,
                        fontWeight = if (room.unread > 0) FontWeight.SemiBold else FontWeight.Medium
                    )
                    if (muted) Icon(Icons.Outlined.NotificationsOff, "Без звука", Modifier.size(14.dp), tint = soft.quiet)
                    Spacer(Modifier.weight(0.01f))
                    if (last != null) {
                        if (last.mine && room.user != ChatStore.SAVED) StatusMark(last.status, soft.quiet)
                        Text(When.short(last.time), color = soft.quiet, fontSize = 13.sp)
                    }
                }
                Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    val typing = store.typing.containsKey(room.user)
                    Text(
                        buildAnnotatedString {
                            if (!typing && room.draft.isNotEmpty()) withStyle(SpanStyle(color = soft.danger)) { append("Черновик: ") }
                            append(if (typing) "печатает…" else room.draft.ifEmpty { last?.text ?: if (room.user == ChatStore.SAVED) "Видишь только ты" else "Нет сообщений" })
                        },
                        Modifier.weight(1f), color = if (typing) tone.text() else soft.quiet, fontSize = 15.sp, maxLines = 1, overflow = TextOverflow.Ellipsis
                    )
                    if (room.unread > 0) {
                        Box(Modifier.widthIn(min = 22.dp).height(22.dp).background(tone.fill, CircleShape).padding(horizontal = 7.dp), contentAlignment = Alignment.Center) {
                            Text("${room.unread}", color = Color.White, fontSize = 13.sp, fontWeight = FontWeight.SemiBold, lineHeight = 13.sp)
                        }
                    } else if (room.pinned) Icon(Icons.Outlined.PushPin, "Закреплён", Modifier.size(15.dp), tint = soft.quiet)
                }
            }
        }
        DropdownMenu(menu, { menu = false }) {
            DropdownMenuItem({ Text(if (room.pinned) "Открепить" else "Закрепить") }, { menu = false; store.togglePin(room.user) }, leadingIcon = { Icon(Icons.Outlined.PushPin, null) })
            if (room.user != ChatStore.SAVED) DropdownMenuItem({ Text(if (muted) "Включить звук" else "Без звука") }, { menu = false; store.setMuted(room.user, !muted) }, leadingIcon = { Icon(Icons.Outlined.NotificationsOff, null) })
            DropdownMenuItem({ Text("Удалить", color = soft.danger) }, { menu = false; onDelete() }, leadingIcon = { Icon(Icons.Outlined.Delete, null, tint = soft.danger) })
        }
    }
}

@Composable
private fun NearbyRow(room: ChatRoom, onClick: () -> Unit) {
    Row(
        Modifier.padding(horizontal = 8.dp).fillMaxWidth().clip(RoundedCornerShape(22.dp)).clickable(onClick = onClick).padding(horizontal = 12.dp, vertical = 10.dp),
        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(14.dp)
    ) {
        Avatar(room.title, Tone.of(room.id), null)
        Column(Modifier.weight(1f)) {
            Text(room.title, fontSize = 17.sp, fontWeight = FontWeight.Medium, maxLines = 1, overflow = TextOverflow.Ellipsis)
            Text(room.lastMessageText, color = LocalSoft.current.quiet, fontSize = 15.sp, maxLines = 1, overflow = TextOverflow.Ellipsis)
        }
    }
}

@Composable
private fun PersonRow(person: RemoteUser, onClick: () -> Unit) {
    val soft = LocalSoft.current
    Row(
        Modifier.fillMaxWidth().clickable(onClick = onClick).padding(horizontal = 20.dp, vertical = 8.dp),
        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(14.dp)
    ) {
        Avatar(person.name, Tone.of(person.username, person.color), person.photo, 46.dp, person.online)
        Column {
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                Text(person.name, fontSize = 17.sp, fontWeight = FontWeight.Medium)
                if (person.verified) Icon(Icons.Rounded.Verified, "Подтверждён", Modifier.size(16.dp), tint = soft.brand)
            }
            Text("@${person.username}", color = soft.quiet, fontSize = 14.sp)
        }
    }
}
