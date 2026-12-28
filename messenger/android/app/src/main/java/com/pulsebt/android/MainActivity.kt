package com.pulsebt.android

import android.Manifest
import android.app.Application
import android.content.Context
import android.content.Intent
import android.nfc.NfcAdapter
import android.nfc.Tag
import android.nfc.tech.Ndef
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import androidx.activity.ComponentActivity
import androidx.activity.SystemBarStyle
import androidx.activity.compose.BackHandler
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.systemBarsPadding
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.ChatBubbleOutline
import androidx.compose.material.icons.outlined.Person
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import dev.chrisbanes.haze.HazeState
import dev.chrisbanes.haze.HazeStyle
import dev.chrisbanes.haze.haze

/** One set of managers for the whole app, so rotating the phone does not open second connections. */
class PulseApplication : Application() {
    lateinit var store: ChatStore
        private set
    lateinit var voice: Voice
        private set

    override fun onCreate() {
        super.onCreate()
        val secure = SecureStore(this)
        val crypto = CryptoHelper(secure)
        store = ChatStore(this, crypto, AuthManager(this, secure), BleMeshManager(this, crypto))
        voice = Voice(this)
    }
}

class MainActivity : ComponentActivity(), NfcAdapter.ReaderCallback {
    private val pulse get() = application as PulseApplication
    private val store get() = pulse.store
    private var nfcAdapter: NfcAdapter? = null
    private val nfcStatus = mutableStateOf("")
    private val openChat = mutableStateOf<String?>(null)
    private val version by lazy { packageManager.getPackageInfo(packageName, 0).versionName ?: "" }

    private val permissions = registerForActivityResult(ActivityResultContracts.RequestMultiplePermissions()) {
        store.mesh.startBle()
    }

    private val ticker = Handler(Looper.getMainLooper())
    private val checkUpdates = object : Runnable {
        override fun run() {
            UpdateChecker.checkSilently(applicationContext, version, store.username) { id, text ->
                store.mesh.deliverOfficialAnnouncement(id, text)
            }
            ticker.postDelayed(this, 30 * 60_000L) // GitHub allows only 60 requests an hour
        }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        nfcAdapter = NfcAdapter.getDefaultAdapter(this)
        ticker.post(checkUpdates)
        if (savedInstanceState == null) {
            openChat.value = intent.getStringExtra("chat")
            val wanted = mutableListOf<String>()
            if (Build.VERSION.SDK_INT >= 33) wanted += Manifest.permission.POST_NOTIFICATIONS
            if (Build.VERSION.SDK_INT >= 31) {
                wanted += listOf(Manifest.permission.BLUETOOTH_SCAN, Manifest.permission.BLUETOOTH_ADVERTISE, Manifest.permission.BLUETOOTH_CONNECT)
            } else {
                wanted += Manifest.permission.ACCESS_FINE_LOCATION
            }
            permissions.launch(wanted.toTypedArray())
        }

        val prefs = getSharedPreferences("pulse_prefs", Context.MODE_PRIVATE)
        setContent {
            var theme by remember { mutableStateOf(prefs.getString("theme", "system") ?: "system") }
            val dark = isDark(theme)
            LaunchedEffect(dark) {
                val clear = android.graphics.Color.TRANSPARENT
                val bars = if (dark) SystemBarStyle.dark(clear) else SystemBarStyle.light(clear, clear)
                enableEdgeToEdge(bars, bars)
            }
            PulseTheme(dark) {
                Box(Modifier.fillMaxSize().background(LocalSoft.current.paper)) {
                    val signedIn = store.auth.isAuthenticated.value
                    LaunchedEffect(signedIn) {
                        if (signedIn) ConnectionService.start(applicationContext) else ConnectionService.stop(applicationContext)
                    }
                    if (signedIn || store.auth.isOfflineGuest.value) {
                        Root(theme) {
                            theme = it
                            prefs.edit().putString("theme", it).apply()
                        }
                    } else {
                        AuthScreen(store)
                    }
                }
            }
        }
    }

    @Composable
    private fun Root(theme: String, onTheme: (String) -> Unit) {
        var tab by remember { mutableIntStateOf(0) }
        var person by remember { mutableStateOf<String?>(null) }
        var nearby by remember { mutableStateOf(false) }
        var room by remember { mutableStateOf<ChatRoom?>(null) }
        val chat = openChat.value
        val open = { user: String ->
            store.open(user)
            person = null
            nearby = false
            room = null
            openChat.value = user
        }

        when {
            chat != null -> ChatScreen(store, pulse.voice, chat, onPerson = { person = chat }, onBack = { openChat.value = null })
            room != null -> {
                BackHandler { room = null }
                Box(Modifier.fillMaxSize().systemBarsPadding().imePadding()) { NearbyChat(store.mesh, room!!) { room = null } }
            }
            nearby -> {
                BackHandler { nearby = false }
                NearbyScreen(store.mesh, nfcStatus.value, { room = it }, { nearby = false })
            }
            else -> {
                BackHandler(tab == 1) { tab = 0 }
                val haze = remember { HazeState() }
                val soft = LocalSoft.current
                Box(Modifier.fillMaxSize()) {
                    Box(Modifier.fillMaxSize().haze(haze, HazeStyle(tint = soft.paper.copy(alpha = 0.62f))).background(soft.paper)) {
                        if (tab == 0) ChatsScreen(store, open, { person = it }, { room = it })
                        else MyProfileScreen(store, theme, version, onTheme) { nearby = true }
                    }
                    CompositionLocalProvider(LocalHaze provides haze) {
                        Row(
                            Modifier.align(Alignment.BottomCenter).navigationBarsPadding().padding(bottom = 10.dp).glass(CircleShape).padding(5.dp),
                            horizontalArrangement = Arrangement.spacedBy(4.dp)
                        ) {
                            TabButton("Чаты", Icons.Outlined.ChatBubbleOutline, tab == 0) { tab = 0 }
                            TabButton("Профиль", Icons.Outlined.Person, tab == 1) { tab = 1 }
                        }
                    }
                }
            }
        }
        person?.let { user -> PersonSheet(store, user, onMessage = { open(user) }, onClose = { person = null }) }
    }

    @Composable
    private fun TabButton(title: String, icon: ImageVector, selected: Boolean, onClick: () -> Unit) {
        val soft = LocalSoft.current
        val color = if (selected) soft.brand else soft.quiet
        Row(
            Modifier.clip(CircleShape).background(if (selected) soft.brand.copy(alpha = 0.12f) else Color.Transparent)
                .clickable(onClick = onClick).height(46.dp).padding(horizontal = 18.dp),
            verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)
        ) {
            Icon(icon, null, Modifier.size(20.dp), tint = color)
            Text(title, color = color, fontSize = 15.sp, fontWeight = FontWeight.Medium)
        }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        intent.getStringExtra("chat")?.let {
            store.open(it)
            openChat.value = it
        }
    }

    override fun onStart() {
        super.onStart()
        store.foreground = true
        store.relay.reconnectIfNeeded()
        store.active?.let { store.markRead(it) }
    }

    override fun onStop() {
        super.onStop()
        store.foreground = false
        store.save(now = true)
    }

    override fun onDestroy() {
        ticker.removeCallbacks(checkUpdates)
        super.onDestroy()
    }

    override fun onResume() {
        super.onResume()
        nfcAdapter?.enableReaderMode(this, this, NfcAdapter.FLAG_READER_NFC_A or NfcAdapter.FLAG_READER_NFC_B, null)
    }

    override fun onPause() {
        super.onPause()
        nfcAdapter?.disableReaderMode(this)
    }

    override fun onTagDiscovered(tag: Tag?) {
        val ndef = Ndef.get(tag) ?: return
        try {
            ndef.connect()
            val msg = ndef.ndefMessage ?: return
            for (record in msg.records) {
                val uri = record.toUri() ?: continue
                if (uri.scheme == "pulsebt") {
                    val id = uri.getQueryParameter("id") ?: continue
                    val name = uri.getQueryParameter("name") ?: "NFC Собеседник"
                    val avatar = uri.getQueryParameter("avatar") ?: "⚡️"
                    runOnUiThread {
                        store.mesh.addNfcPeer(id, name, avatar)
                        nfcStatus.value = "Добавлен по NFC: $name"
                    }
                    break
                }
            }
        } catch (_: Exception) {
        } finally {
            try { ndef.close() } catch (_: Exception) {}
        }
    }
}
