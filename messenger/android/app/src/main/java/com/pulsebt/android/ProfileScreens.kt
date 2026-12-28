package com.pulsebt.android

import androidx.compose.material.icons.outlined.Sync
import androidx.compose.material.icons.outlined.BatteryAlert
import android.widget.Toast
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.PickVisualMediaRequest
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.outlined.Logout
import androidx.compose.material.icons.outlined.AlternateEmail
import androidx.compose.material.icons.outlined.Bluetooth
import androidx.compose.material.icons.outlined.Block
import androidx.compose.material.icons.outlined.ChatBubbleOutline
import androidx.compose.material.icons.outlined.DarkMode
import androidx.compose.material.icons.outlined.DeleteSweep
import androidx.compose.material.icons.outlined.Notifications
import androidx.compose.material.icons.outlined.NotificationsOff
import androidx.compose.material.icons.outlined.Palette
import androidx.compose.material.icons.rounded.ExpandLess
import androidx.compose.material.icons.rounded.ExpandMore
import androidx.compose.material.icons.rounded.Verified
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.Icon
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.platform.LocalClipboardManager
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import kotlinx.coroutines.launch

private val usernameRule = Regex("^[a-z0-9_]{4,24}$")

/** Another person */
@Composable
fun PersonSheet(store: ChatStore, user: String, onMessage: () -> Unit, onClose: () -> Unit) {
    val soft = LocalSoft.current
    val clipboard = LocalClipboardManager.current
    val context = LocalContext.current
    val person = store.people[user]
    val tone = store.tone(user)
    val muted = store.isMuted(user)
    val blocked = store.isBlocked(user)
    var clearing by remember { mutableStateOf(false) }
    LaunchedEffect(user) { store.withPeer(user, refresh = true) }

    ModalBottomSheet(onClose, sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true), containerColor = soft.paper) {
        Column(
            Modifier.verticalScroll(rememberScrollState()).padding(horizontal = 18.dp).padding(bottom = 32.dp),
            horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(18.dp)
        ) {
            Column(horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(4.dp)) {
                Avatar(store.name(user), tone, person?.photo, 124.dp)
                Row(Modifier.padding(top = 10.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                    Text(store.name(user), fontSize = 26.sp, lineHeight = 32.sp, fontWeight = FontWeight.SemiBold, textAlign = TextAlign.Center)
                    if (person?.verified == true) Icon(Icons.Rounded.Verified, "Подтверждён", tint = soft.brand)
                }
                Text(person?.status ?: "", color = soft.quiet)
            }
            Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                ActionTile("Написать", Icons.Outlined.ChatBubbleOutline, tone, onMessage)
                ActionTile(if (muted) "Со звуком" else "Без звука", if (muted) Icons.Outlined.Notifications else Icons.Outlined.NotificationsOff, tone) { store.setMuted(user, !muted) }
            }
            CardGroup {
                Field("Имя пользователя", "@$user") {
                    clipboard.setText(AnnotatedString("@$user"))
                    Toast.makeText(context, "Скопировано", Toast.LENGTH_SHORT).show()
                }
                if (!person?.bio.isNullOrBlank()) Field("О себе", person!!.bio)
                if (!person?.extraNames.isNullOrEmpty()) Field("Другие имена", person!!.extraNames.joinToString { "@$it" })
            }
            CardGroup {
                if (!store.messages[user].isNullOrEmpty()) CardRow("Очистить переписку", Icons.Outlined.DeleteSweep, soft.danger, { clearing = true })
                CardRow(if (blocked) "Разблокировать" else "Заблокировать", Icons.Outlined.Block, if (blocked) soft.ink else soft.danger, { store.setBlocked(user, !blocked) })
            }
            store.fingerprint(user)?.let {
                Text("Код шифрования: $it\nСравни его с кодом на телефоне собеседника. Если совпадает, переписку читаете только вы двое.", color = soft.quiet, fontSize = 13.sp, textAlign = TextAlign.Center)
            }
        }
    }
    if (clearing) {
        AlertDialog(
            onDismissRequest = { clearing = false }, title = { Text("Очистить переписку?") }, text = { Text("Она исчезнет с этого телефона.") },
            confirmButton = { TextButton(onClick = { store.clear(user); clearing = false }) { Text("Очистить", color = soft.danger) } },
            dismissButton = { TextButton(onClick = { clearing = false }) { Text("Отмена") } }
        )
    }
}

@Composable
private fun RowScope.ActionTile(title: String, icon: ImageVector, tone: Tone, onClick: () -> Unit) {
    Column(
        Modifier.weight(1f).height(70.dp).clip(RoundedCornerShape(22.dp)).background(tone.wash).clickable(onClick = onClick),
        horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.Center
    ) {
        Icon(icon, null, tint = tone.text())
        Text(title, Modifier.padding(top = 4.dp), color = tone.text(), fontSize = 13.sp, fontWeight = FontWeight.Medium)
    }
}

@Composable
private fun Field(title: String, value: String, onClick: (() -> Unit)? = null) {
    Column(Modifier.fillMaxWidth().then(if (onClick != null) Modifier.clickable(onClick = onClick) else Modifier).padding(horizontal = 18.dp, vertical = 9.dp)) {
        Text(title, color = LocalSoft.current.quiet, fontSize = 13.sp)
        Text(value, fontSize = 16.sp)
    }
}

/** Me */
@Composable
fun MyProfileScreen(store: ChatStore, theme: String, version: String, onTheme: (String) -> Unit, onNearby: () -> Unit) {
    val soft = LocalSoft.current
    val mesh = store.mesh
    val signedIn = store.auth.isAuthenticated.value
    var editing by remember { mutableStateOf(false) }
    var leaving by remember { mutableStateOf(false) }

    Column(
        Modifier.fillMaxSize().verticalScroll(rememberScrollState()).statusBarsPadding().padding(horizontal = 18.dp).padding(top = 28.dp, bottom = 120.dp),
        horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(18.dp)
    ) {
        Column(horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(4.dp)) {
            Avatar(mesh.myName.value, store.myTone, store.myPhoto, 112.dp)
            Text(mesh.myName.value, Modifier.padding(top = 10.dp), fontSize = 26.sp, lineHeight = 32.sp, fontWeight = FontWeight.SemiBold)
            if (store.username.isNotEmpty()) Text("@${store.username}", color = soft.quiet)
            if (mesh.myBio.value.isNotBlank()) Text(mesh.myBio.value, textAlign = TextAlign.Center)
        }
        if (signedIn) CardGroup { CardRow("Изменить профиль и цвет", Icons.Outlined.Palette, onClick = { editing = true }) }
        LaunchedEffect(signedIn) { if (signedIn) store.loadExtraNames() }
        if (signedIn && store.extraNames.isNotEmpty()) ExtraNames(store.extraNames)
        CardGroup {
            var menu by remember { mutableStateOf(false) }
            val themes = listOf("system" to "Системная", "light" to "Светлая", "dark" to "Тёмная")
            CardRow("Тема", Icons.Outlined.DarkMode, onClick = { menu = true }) {
                Box {
                    Text(themes.firstOrNull { it.first == theme }?.second ?: "Системная", color = soft.brand)
                    DropdownMenu(menu, { menu = false }) {
                        themes.forEach { (key, title) -> DropdownMenuItem({ Text(title) }, { menu = false; onTheme(key) }) }
                    }
                }
            }
            CardRow("Звук уведомлений", Icons.Outlined.Notifications, onClick = { mesh.setSound(!mesh.soundEnabled.value) }) {
                Switch(mesh.soundEnabled.value, { mesh.setSound(it) })
            }
            if (signedIn) {
                val context = LocalContext.current
                var stay by remember { mutableStateOf(ConnectionService.wanted(context)) }
                var free by remember { mutableStateOf(ConnectionService.unrestricted(context)) }
                val change = { on: Boolean ->
                    stay = on
                    ConnectionService.setWanted(context, on)
                }
                val battery = rememberLauncherForActivityResult(ActivityResultContracts.StartActivityForResult()) { free = ConnectionService.unrestricted(context) }
                CardRow("Сообщения в фоне", Icons.Outlined.Sync, onClick = { change(!stay) }) { Switch(stay, change) }
                if (stay && !free) CardRow("Не ограничивать в фоне", Icons.Outlined.BatteryAlert, onClick = {
                    try { battery.launch(ConnectionService.batteryIntent(context)) } catch (_: Exception) { battery.launch(ConnectionService.batteryList) }
                })
            }
        }
        CardGroup { CardRow("Рядом, без интернета", Icons.Outlined.Bluetooth, onClick = onNearby) }
        CardGroup {
            CardRow(if (signedIn) "Выйти" else "Войти в аккаунт", Icons.AutoMirrored.Outlined.Logout, if (signedIn) soft.danger else soft.ink, {
                if (signedIn) leaving = true else store.auth.logout()
            })
        }
        Text("Pulse $version", color = soft.quiet, fontSize = 13.sp)
    }

    if (editing) EditProfileSheet(store) { editing = false }
    if (leaving) {
        AlertDialog(
            onDismissRequest = { leaving = false }, title = { Text("Выйти из аккаунта?") },
            text = { Text("Чаты останутся на телефоне и откроются, когда ты войдёшь снова.") },
            confirmButton = { TextButton(onClick = { leaving = false; store.signOut(); store.auth.logout() }) { Text("Выйти", color = soft.danger) } },
            dismissButton = { TextButton(onClick = { leaving = false }) { Text("Отмена") } }
        )
    }
}

/** Only for accounts that own more than one name. A tap copies. */
@Composable
private fun ExtraNames(names: List<String>) {
    val soft = LocalSoft.current
    val clipboard = LocalClipboardManager.current
    val context = LocalContext.current
    var open by remember { mutableStateOf(false) }
    CardGroup {
        Row(
            Modifier.fillMaxWidth().clickable { open = !open }.padding(horizontal = 18.dp, vertical = 9.dp),
            verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(14.dp)
        ) {
            Icon(Icons.Outlined.AlternateEmail, null, Modifier.size(22.dp))
            Column(Modifier.weight(1f)) {
                Text("Дополнительные юзы", fontSize = 16.sp)
                Text("${names.size} шт. По каждому тебя могут найти", color = soft.quiet, fontSize = 13.sp)
            }
            Icon(if (open) Icons.Rounded.ExpandLess else Icons.Rounded.ExpandMore, if (open) "Свернуть" else "Показать", tint = soft.quiet)
        }
        if (open) Column(Modifier.fillMaxWidth().padding(horizontal = 14.dp, vertical = 8.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            names.chunked(3).forEach { row ->
                Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    row.forEach { name ->
                        Box(
                            Modifier.weight(1f).height(44.dp).clip(CircleShape).background(soft.brand.copy(alpha = 0.12f)).clickable(onClickLabel = "Скопировать") {
                                clipboard.setText(AnnotatedString("@$name"))
                                Toast.makeText(context, "Скопировано", Toast.LENGTH_SHORT).show()
                            }, contentAlignment = Alignment.Center
                        ) { Text("@$name", color = soft.brand, fontSize = 15.sp, fontWeight = FontWeight.Medium, maxLines = 1) }
                    }
                    repeat(3 - row.size) { Spacer(Modifier.weight(1f)) }
                }
            }
        }
    }
}

@Composable
private fun EditProfileSheet(store: ChatStore, onClose: () -> Unit) {
    val soft = LocalSoft.current
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    var name by remember { mutableStateOf(store.mesh.myName.value) }
    var username by remember { mutableStateOf(store.username) }
    var bio by remember { mutableStateOf(store.mesh.myBio.value) }
    var color by remember { mutableStateOf(store.myColor) }
    var photo by remember { mutableStateOf(store.myPhoto) }
    var saving by remember { mutableStateOf(false) }
    var error by remember { mutableStateOf<String?>(null) }
    val clean = OnlineRelayManager.clean(username)
    val picker = rememberLauncherForActivityResult(ActivityResultContracts.PickVisualMedia()) { uri ->
        if (uri != null) scope.launch { Pictures.forAvatar(context, uri)?.let { photo = it } }
    }

    ModalBottomSheet(onClose, sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true), containerColor = soft.paper) {
        Column(
            Modifier.verticalScroll(rememberScrollState()).imePadding().padding(horizontal = 20.dp).padding(bottom = 32.dp),
            horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(12.dp)
        ) {
            Column(
                Modifier.clip(RoundedCornerShape(24.dp)).clickable { picker.launch(PickVisualMediaRequest(ActivityResultContracts.PickVisualMedia.ImageOnly)) }.padding(8.dp),
                horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(8.dp)
            ) {
                Avatar(name, Tone.of(clean, color), photo, 104.dp)
                Text("Выбрать фото", color = soft.brand)
            }
            SoftField(name, { name = it }, "Имя")
            SoftField(username, { username = it }, "@username", keyboard = KeyboardOptions(KeyboardCapitalization.None, false, KeyboardType.Ascii))
            SoftField(bio, { bio = it }, "О себе", maxLines = 4)
            Text("Твой цвет. Его увидят все, кто с тобой переписывается", Modifier.fillMaxWidth(), color = soft.quiet, fontSize = 13.sp)
            Tone.palette.chunked(4).forEach { row ->
                Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceEvenly) {
                    row.forEach { hex ->
                        val i = Tone.palette.indexOf(hex)
                        ColorDot(hex, Tone.index(clean, color) == i, "Цвет ${i + 1}") { color = hex }
                    }
                }
            }
            error?.let { Text(it, color = soft.danger, fontSize = 13.sp) }
            BigButton(if (saving) "Сохраняем…" else "Готово", !saving && name.isNotBlank() && usernameRule.matches(clean)) {
                saving = true
                error = null
                store.saveProfile(name.trim(), clean, bio.trim(), color, photo) { problem ->
                    saving = false
                    if (problem == null) onClose() else error = problem
                }
            }
        }
    }
}

@Composable
fun AuthScreen(store: ChatStore) {
    val soft = LocalSoft.current
    val auth = store.auth
    val key = store.mesh.crypto.publicKeyBase64
    var registering by remember { mutableStateOf(false) }
    var codeStep by remember { mutableStateOf(false) }
    var email by remember { mutableStateOf("") }
    var password by remember { mutableStateOf("") }
    var code by remember { mutableStateOf("") }
    var username by remember { mutableStateOf("") }
    var name by remember { mutableStateOf("") }
    val mail = email.trim().lowercase()
    val user = OnlineRelayManager.clean(username)
    val ready = if (codeStep) code.length == 6 else '@' in mail && password.length >= 6 && (!registering || usernameRule.matches(user))
    val plain = KeyboardOptions(KeyboardCapitalization.None, false, KeyboardType.Ascii)

    Column(
        Modifier.fillMaxSize().verticalScroll(rememberScrollState()).systemBarsPadding().imePadding().padding(horizontal = 24.dp).padding(top = 64.dp, bottom = 24.dp),
        verticalArrangement = Arrangement.spacedBy(12.dp)
    ) {
        Text(if (codeStep) "Код из письма" else if (registering) "Новый аккаунт" else "С возвращением", fontSize = 32.sp, lineHeight = 38.sp, fontWeight = FontWeight.SemiBold)
        Text(
            if (codeStep) "Отправили 6 цифр на $mail" else if (registering) "Почта нужна только для входа, другие её не видят" else "Войди, чтобы продолжить переписку",
            Modifier.padding(bottom = 10.dp), color = soft.quiet
        )
        if (codeStep) {
            SoftField(code, { value -> code = value.filter { it.isDigit() }.take(6) }, "000000", keyboard = KeyboardOptions(keyboardType = KeyboardType.Number))
        } else {
            SoftField(email, { email = it }, "Почта", keyboard = KeyboardOptions(KeyboardCapitalization.None, false, KeyboardType.Email))
            SoftField(password, { password = it }, "Пароль, от 6 символов", keyboard = KeyboardOptions(KeyboardCapitalization.None, false, KeyboardType.Password), visual = PasswordVisualTransformation())
            if (registering) {
                SoftField(username, { username = it }, "@username, от 4 символов", keyboard = plain)
                SoftField(name, { name = it }, "Имя")
            }
        }
        if (auth.statusMessage.value.isNotEmpty()) Text(auth.statusMessage.value, color = soft.danger, fontSize = 14.sp)
        BigButton(if (auth.isLoading.value) "Подключаемся…" else if (codeStep) "Подтвердить" else if (registering) "Получить код" else "Войти", ready && !auth.isLoading.value) {
            when {
                codeStep -> auth.register(mail, password, code, user, name.trim(), key, store::signedIn)
                registering -> auth.sendVerificationCode(mail) { codeStep = true }
                else -> auth.login(mail, password, key, store::signedIn)
            }
        }
        Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween) {
            if (codeStep) {
                LinkText("Назад") { codeStep = false; code = ""; auth.statusMessage.value = "" }
                LinkText("Отправить ещё раз") { if (!auth.isLoading.value) auth.sendVerificationCode(mail) {} }
            } else {
                LinkText(if (registering) "Уже есть аккаунт" else "Создать аккаунт") { registering = !registering; auth.statusMessage.value = "" }
                LinkText("Без интернета") { auth.continueOffline() }
            }
        }
    }
}

@Composable
private fun LinkText(text: String, onClick: () -> Unit) {
    Text(text, Modifier.clip(CircleShape).clickable(onClick = onClick).padding(horizontal = 10.dp, vertical = 12.dp), color = LocalSoft.current.brand)
}
