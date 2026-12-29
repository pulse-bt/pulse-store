package com.pulsebt.store

import android.Manifest
import android.app.Application
import android.os.Build
import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.compose.BackHandler
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.outlined.HelpOutline
import androidx.compose.material.icons.outlined.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.lifecycle.lifecycleScope
import kotlinx.coroutines.launch

class StoreApp : Application() {
    override fun onCreate() {
        super.onCreate()
        Catalog.start(this)
        Installer.start(this)
        CheckJob.plan(this)
    }
}

class MainActivity : ComponentActivity() {
    private var asked = 0L

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge()
        setContent {
            var theme by remember { mutableStateOf(Catalog.settings.getString("theme", "system")!!) }
            var accent by remember { mutableLongStateOf(Catalog.settings.getLong("accent", 0x5A66B0)) }
            StoreTheme(theme, accent) {
                Root(theme, accent, { theme = it; Catalog.settings.edit().putString("theme", it).apply() }) { accent = it; Catalog.settings.edit().putLong("accent", it).apply() }
            }
        }
    }

    override fun onResume() {
        super.onResume()
        Installer.look()
        // The store can stay in memory for days, so every return asks again, but not more than once in five minutes
        val now = android.os.SystemClock.elapsedRealtime()
        if (asked != 0L && now - asked < 300_000) return
        asked = now
        lifecycleScope.launch { CheckJob.lookForUpdates(this@MainActivity, false) }
    }
}

private enum class Panels { VERSIONS, SOURCES, OWN, STORE, HELP }

@Composable
private fun Root(theme: String, accent: Long, onTheme: (String) -> Unit, onAccent: (Long) -> Unit) {
    val soft = LocalSoft.current
    var tab by remember { mutableIntStateOf(0) }
    var panel by remember { mutableStateOf<Panels?>(null) }
    BackHandler(tab == 1) { tab = 0 }
    Box(Modifier.fillMaxSize().background(soft.paper)) {
        key(tab) {
            Column(
                Modifier.fillMaxSize().verticalScroll(rememberScrollState()).systemBarsPadding().padding(horizontal = 18.dp).padding(top = 76.dp, bottom = 100.dp),
                verticalArrangement = Arrangement.spacedBy(22.dp), horizontalAlignment = Alignment.CenterHorizontally
            ) { if (tab == 0) AppPage(Source.PULSE) { panel = it } else SettingsPage(theme, accent, onTheme, onAccent) { panel = it } }
        }
        Row(Modifier.fillMaxWidth().statusBarsPadding().padding(horizontal = 14.dp, vertical = 6.dp), verticalAlignment = Alignment.CenterVertically) {
            Box(Modifier.height(46.dp).floating(CircleShape).padding(horizontal = 19.dp), contentAlignment = Alignment.Center) {
                Text(if (tab == 0) "Pulse Store" else "Настройки", fontSize = 18.sp, fontWeight = FontWeight.SemiBold)
            }
            Spacer(Modifier.weight(1f))
            if (tab == 0) Box(Modifier.size(46.dp).floating(CircleShape).clickable { panel = Panels.SOURCES }, contentAlignment = Alignment.Center) {
                Icon(Icons.Outlined.Link, "Источники", Modifier.size(21.dp), tint = soft.ink)
            }
        }
        Row(Modifier.align(Alignment.BottomCenter).navigationBarsPadding().padding(bottom = 8.dp).floating(CircleShape).padding(5.dp), horizontalArrangement = Arrangement.spacedBy(2.dp)) {
            listOf("Приложения" to Icons.Outlined.ShoppingBag, "Настройки" to Icons.Outlined.Tune).forEachIndexed { i, (name, icon) -> TabButton(name, icon, tab == i) { tab = i } }
        }
    }
    when (panel) {
        Panels.VERSIONS -> VersionsSheet(Source.PULSE) { panel = null }
        Panels.SOURCES -> SourcesSheet { panel = null }
        Panels.OWN -> OwnSheet { panel = null }
        Panels.STORE -> SourceSheet(Source.STORE) { panel = null }
        Panels.HELP -> HelpSheet { panel = null }
        null -> Unit
    }
    Installer.stranger?.let { (name, title) ->
        AlertDialog(
            { Installer.stranger = null }, containerColor = soft.paper, title = { Text("Другая подпись") },
            text = { Text("Установленный $title подписан другим ключом, и Android не обновит его. Если удалить старую версию, её данные на телефоне пропадут, в том числе чаты.") },
            confirmButton = { TextButton({ Installer.stranger = null; Installer.uninstall(name) }) { Text("Удалить старую", color = soft.danger) } },
            dismissButton = { TextButton({ Installer.stranger = null }) { Text("Отмена") } }
        )
    } ?: Installer.problem?.let { text ->
        AlertDialog({ Installer.problem = null }, containerColor = soft.paper, title = { Text("Не получилось") }, text = { Text(text) }, confirmButton = { TextButton({ Installer.problem = null }) { Text("Понятно") } })
    }
}

@Composable
private fun TabButton(name: String, icon: ImageVector, on: Boolean, onClick: () -> Unit) {
    val soft = LocalSoft.current
    val color = if (on) soft.brand else soft.quiet
    Column(
        Modifier.width(118.dp).height(52.dp).clip(CircleShape).background(if (on) soft.brand.copy(alpha = 0.14f) else Color.Transparent).clickable(onClick = onClick),
        horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.Center
    ) {
        Icon(icon, null, Modifier.size(22.dp), tint = color)
        Text(name, color = color, fontSize = 11.sp, lineHeight = 14.sp, fontWeight = FontWeight.Medium)
    }
}

@Composable
private fun AppIcon(source: Source, size: Dp = 104.dp) {
    val shape = RoundedCornerShape(size * 0.23f)
    if (source.isPulse || source.isStore) Image(painterResource(if (source.isPulse) R.drawable.pulse else R.drawable.store), null, Modifier.size(size).clip(shape))
    else Box(Modifier.size(size).background(LocalSoft.current.fill, shape), contentAlignment = Alignment.Center) {
        Text(source.title.take(1).uppercase(), color = Color.White, fontSize = (size.value * 0.46f).sp, fontWeight = FontWeight.SemiBold)
    }
}

/** One app: Pulse on the main screen, apps from added sources in a sheet */
@Composable
private fun ColumnScope.AppPage(source: Source, onPanel: (Panels) -> Unit) {
    val soft = LocalSoft.current
    val scope = rememberCoroutineScope()
    val release = Catalog.latest(source)
    val beta = Catalog.beta(source)
    val installed = Installer.installed(source)
    val broken = Catalog.failed[source.id] == true
    if (source.isPulse) {
        val new = Catalog.latest(Source.STORE)
        if (new != null && Release.isNewer(new.version, Installer.installed(Source.STORE) ?: "0")) Panel {
            Line("Вышел Pulse Store ${new.version}", Icons.Outlined.ArrowCircleDown, "Обновить стор", onClick = { onPanel(Panels.STORE) }) { Next() }
        }
    }
    Column(Modifier.fillMaxWidth(), horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(5.dp)) {
        AppIcon(source)
        Text(source.title, Modifier.padding(top = 10.dp), fontSize = 28.sp, fontWeight = FontWeight.Bold)
        Text(if (source.isPulse) "Мессенджер для своих" else if (source.isStore) "Этот стор" else source.repo, color = soft.quiet, textAlign = TextAlign.Center)
        Text(
            when {
                release == null -> if (installed != null) "Стоит ${Release.title(installed)}" else if (broken) (if (Catalog.limited) "GitHub просит подождать, попробуй через час" else "Не получилось узнать версию") else if (beta != null) "Пока только бета" else "Узнаём версию…"
                installed == null -> "Версия ${release.version}, ${release.sizeText}"
                Release.isNewer(release.version, installed) -> "Стоит ${Release.title(installed)}. Вышла ${release.version}"
                installed == release.version -> "Стоит последняя версия, $installed"
                else -> "Стоит ${Release.title(installed)}"
            }, color = soft.quiet, fontSize = 15.sp, textAlign = TextAlign.Center
        )
    }
    Column(Modifier.fillMaxWidth(), verticalArrangement = Arrangement.spacedBy(10.dp), horizontalAlignment = Alignment.CenterHorizontally) {
        if (Installer.target == source.id && !Installer.beta) {
            Progress()
            if (source.isStore) Text("В конце Pulse Store закроется сам. Потом открой его снова.", color = soft.quiet, fontSize = 13.sp, textAlign = TextAlign.Center)
        } else if (release == null) {
            if (broken) BigButton("Попробовать ещё раз") { scope.launch { try { Catalog.load(source) } catch (_: Exception) {} } }
        } else if (installed == null || Release.isNewer(release.version, installed)) {
            BigButton(if (installed == null) "Установить" else "Обновить до ${release.version}", Installer.phase == null) { Installer.install(source, release) }
            if (!Installer.allowed()) Text("В первый раз Android попросит разрешить стору ставить приложения.", color = soft.quiet, fontSize = 13.sp, textAlign = TextAlign.Center)
        }
        if (installed != null && !source.isStore && Installer.target != source.id) BigButton("Открыть", soft = true) { Installer.open(source) }
    }
    if (beta != null) BetaCard(source, beta, installed)
    if (release != null && release.notes.isNotBlank()) {
        var all by remember { mutableStateOf(false) }
        val lines = release.parts.let { it.first + it.second }
        Column(Modifier.fillMaxWidth(), verticalArrangement = Arrangement.spacedBy(6.dp)) {
            Heading("Что нового в ${release.version}")
            Points(lines.take(if (all) 200 else 5))
            if (lines.size > 5) TextButton({ all = !all }) { Text(if (all) "Свернуть" else "Показать всё", color = soft.brand) }
        }
    }
    if (source.isPulse) Panel("Ещё") {
        val older = Catalog.older(source).size
        if (older > 0) Line("Прошлые версии", Icons.Outlined.History, onClick = { onPanel(Panels.VERSIONS) }) { Next("$older") }
        Line("Свой APK", Icons.Outlined.Description, "Поставить файл с телефона", onClick = { onPanel(Panels.OWN) }) { Next() }
        Line("Источники", Icons.Outlined.Link, "Откуда берутся приложения", onClick = { onPanel(Panels.SOURCES) }) { Next("${Catalog.sources.size}") }
    }
}

@Composable
private fun Points(lines: List<String>) = lines.forEach { line ->
    Row(Modifier.padding(horizontal = 6.dp), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
        Text("•", fontSize = 16.sp)
        Text(line, fontSize = 16.sp, lineHeight = 21.sp)
    }
}

@Composable
private fun Progress() {
    val phase = Installer.phase ?: return
    BigButton(phase.text, part = phase.part) { Installer.askAgain() }
    BigButton("Отмена", soft = true) { Installer.cancel() }
}

@Composable
private fun BetaCard(source: Source, beta: Release, installed: String?) {
    val soft = LocalSoft.current
    var asking by remember { mutableStateOf(false) }
    val (news, untested) = beta.parts
    Column(Modifier.fillMaxWidth().background(soft.caution.copy(alpha = 0.1f), RoundedCornerShape(24.dp)).padding(18.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
            Text("${source.title} ${Release.core(beta.version)}", fontSize = 20.sp, fontWeight = FontWeight.SemiBold)
            Text(beta.title.substringAfter(", ", "бета").replaceFirstChar { it.uppercase() }, Modifier.background(soft.caution.copy(alpha = 0.22f), CircleShape).padding(horizontal = 10.dp, vertical = 3.dp), fontSize = 13.sp, fontWeight = FontWeight.SemiBold)
        }
        if (news.isNotEmpty()) { Heading("Что нового"); Points(news.take(12)) }
        Heading("Ещё не проверено")
        Points(untested.take(12).ifEmpty { listOf("Автор не написал, что именно") })
        Spacer(Modifier.height(4.dp))
        if (Installer.target == source.id && Installer.beta) Progress()
        else if (installed == beta.version) Text("Эта бета сейчас стоит на телефоне", color = soft.quiet, fontSize = 15.sp)
        else BigButton("Попробовать бету", Installer.phase == null, soft = true) { asking = true }
    }
    if (asking) Sheet("Поставить бету?", "${source.title} ${beta.title} собран, но прошёл не все проверки. Что-то может работать не так.", { asking = false }) {
        Panel {
            Line("Встанет поверх обычной версии", Icons.Outlined.Sync, "Данные на телефоне сохранятся")
            Line("Назад просто так не вернуться", Icons.Outlined.Delete, "Придётся удалить ${source.title} вместе с данными на телефоне")
        }
        BigButton("Поставить бету") { asking = false; Installer.install(source, beta) }
        BigButton("Не надо", soft = true) { asking = false }
    }
}

@Composable
private fun SourceSheet(source: Source, onClose: () -> Unit) = Sheet("Приложение", null, onClose) { AppPage(source) {} }

@Composable
private fun VersionsSheet(source: Source, onClose: () -> Unit) =
    Sheet("Прошлые версии", "Чтобы вернуться назад, ${source.title} сначала придётся удалить, и чаты на телефоне пропадут.", onClose) {
        Panel {
            Catalog.older(source).forEach { release ->
                Line("${source.title} ${release.title}", Icons.Outlined.Sell, if (release.beta) "Не проверена до конца, ${release.sizeText}" else release.sizeText, enabled = Installer.phase == null, onClick = { onClose(); Installer.install(source, release) }) {
                    Text("Установить", color = LocalSoft.current.brand, fontSize = 15.sp)
                }
            }
        }
    }

@Composable
private fun SourcesSheet(onClose: () -> Unit) {
    val soft = LocalSoft.current
    val scope = rememberCoroutineScope()
    var link by remember { mutableStateOf("") }
    var busy by remember { mutableStateOf(false) }
    var problem by remember { mutableStateOf<String?>(null) }
    var opened by remember { mutableStateOf<Source?>(null) }
    Sheet("Источники", "Чужой источник может раздавать что угодно. Добавляй только те, которым доверяешь.", onClose) {
        Panel {
            Catalog.sources.forEach { source ->
                if (source.isPulse) Line("Pulse", Icons.Outlined.Verified, "Официальный")
                else Line(source.title, Icons.Outlined.Link, source.repo, onClick = { opened = source }) {
                    Box(Modifier.size(44.dp).clip(CircleShape).clickable { Catalog.remove(source) }, contentAlignment = Alignment.Center) { Icon(Icons.Outlined.Delete, "Удалить ${source.title}", tint = soft.danger) }
                }
            }
        }
        Field(link, "github.com/автор/приложение") { link = it }
        problem?.let { Text(it, color = soft.danger, fontSize = 15.sp) }
        BigButton(if (busy) "Проверяем…" else "Добавить по ссылке", link.isNotBlank() && !busy) {
            busy = true
            problem = null
            scope.launch {
                try { Catalog.add(link); link = "" } catch (e: Problem) { problem = e.message }
                busy = false
            }
        }
    }
    opened?.let { SourceSheet(it) { opened = null } }
}

@Composable
private fun OwnSheet(onClose: () -> Unit) {
    val pick = rememberLauncherForActivityResult(ActivityResultContracts.OpenDocument()) { uri -> if (uri != null) Installer.installFile(uri) }
    Sheet("Свой APK", "Ставь только файлы, которым доверяешь: приложение не из Google Play никто не проверял.", onClose) {
        if (Installer.target == "file") Progress()
        else BigButton("Выбрать файл .apk", Installer.phase == null) { if (Installer.allowed()) pick.launch(arrayOf("application/vnd.android.package-archive", "application/octet-stream")) else Installer.askAllowed() }
    }
}

@Composable
private fun HelpSheet(onClose: () -> Unit) = Sheet("Установка и обновления", null, onClose) {
    Panel {
        Line("Сертификаты не нужны", Icons.Outlined.VerifiedUser, "Их требует только iPhone. Android сам сверяет подпись каждой новой версии со старой.")
        Line("Как не потерять чаты", Icons.Outlined.Forum, "Не удаляй Pulse, ставь новую версию поверх.")
        Line("Android не даёт установить", Icons.Outlined.Block, "Разреши стору установку: настройки телефона → Приложения → Pulse Store → Неизвестные приложения.")
    }
    BigButton("Понятно", soft = true, onClick = onClose)
}

@Composable
private fun SettingsPage(theme: String, accent: Long, onTheme: (String) -> Unit, onAccent: (Long) -> Unit, onPanel: (Panels) -> Unit) {
    val soft = LocalSoft.current
    var early by remember { mutableStateOf(Catalog.on("autoDownload", true)) }
    var wifi by remember { mutableStateOf(Catalog.on("wifiOnly", true)) }
    var notify by remember { mutableStateOf(Catalog.on("notify", false)) }
    var size by remember { mutableLongStateOf(Catalog.filesSize()) }
    var menu by remember { mutableStateOf(false) }
    val themes = listOf("system" to "Как в телефоне", "light" to "Светлая", "dark" to "Тёмная")
    val have = Installer.installed(Source.STORE) ?: ""
    fun setNotify(on: Boolean) { notify = on; Catalog.set("notify", on) }
    val ask = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) { setNotify(it) }
    Panel("Обновления") {
        val new = Catalog.latest(Source.STORE)?.takeIf { Release.isNewer(it.version, have) }
        Line("Обновить Pulse Store", Icons.Outlined.ShoppingBag, onClick = { onPanel(Panels.STORE) }) { Next(if (new != null) "Вышла ${new.version}" else Release.title(have)) }
        SwitchLine("Скачивать заранее", Icons.Outlined.ArrowCircleDown, "Останется только подтвердить установку", early) { early = it; Catalog.set("autoDownload", it) }
        SwitchLine("Только по Wi-Fi", Icons.Outlined.Wifi, "Для скачивания заранее", wifi, early) { wifi = it; Catalog.set("wifiOnly", it) }
        SwitchLine("Сообщать о новых версиях", Icons.Outlined.Notifications, "Проверяем пару раз в день", notify) { on ->
            if (on && Build.VERSION.SDK_INT >= 33) ask.launch(Manifest.permission.POST_NOTIFICATIONS) else setNotify(on)
        }
    }
    Panel("Для смелых") { SwitchLine("Бета-версии", Icons.Outlined.Science, "Новое раньше всех, но проверено не до конца", Catalog.betas) { Catalog.set("betas", it) } }
    Text("Беты сами не скачиваются и не ставятся, уведомлений о них нет.", Modifier.padding(horizontal = 6.dp), color = soft.quiet, fontSize = 13.sp)
    Panel("Вид") {
        Line("Тема", Icons.Outlined.DarkMode, onClick = { menu = true }) {
            Box {
                Next(themes.first { it.first == theme }.second)
                DropdownMenu(menu, { menu = false }) { themes.forEach { (key, name) -> DropdownMenuItem({ Text(name) }, { menu = false; onTheme(key) }) } }
            }
        }
        Column(Modifier.padding(horizontal = 18.dp, vertical = 8.dp)) {
            Text("Цвет стора", fontSize = 16.sp)
            Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween) {
                Soft.accents.forEach { (hex, name) ->
                    Box(
                        Modifier.size(46.dp).clip(CircleShape).clickable(onClickLabel = name) { onAccent(hex) }
                            .then(if (accent == hex) Modifier.border(2.dp, soft.ink, CircleShape) else Modifier).padding(6.dp).background(Color(0xFF000000 or hex), CircleShape)
                    )
                }
            }
        }
    }
    Panel("Память и помощь") {
        Line("Очистить загрузки", Icons.Outlined.Delete, enabled = Installer.phase == null, onClick = { Catalog.clear(); size = Catalog.filesSize() }) { Text("%.1f МБ".format(size / 1e6), color = soft.quiet, fontSize = 15.sp) }
        Line("Источники", Icons.Outlined.Link, onClick = { onPanel(Panels.SOURCES) }) { Next("${Catalog.sources.size}") }
        Line("Если не устанавливается", Icons.AutoMirrored.Outlined.HelpOutline, onClick = { onPanel(Panels.HELP) }) { Next() }
    }
    Text("Pulse Store ${Release.title(have)}", color = soft.quiet, fontSize = 13.sp)
}
