package com.pulsebt.android

import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.media.MediaMetadataRetriever
import android.net.Uri
import android.os.Handler
import android.os.Looper
import android.provider.OpenableColumns
import android.util.Base64
import android.widget.Toast
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateListOf
import androidx.compose.runtime.mutableStateMapOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.core.app.NotificationCompat
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.MainScope
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.util.UUID
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicBoolean

enum class Status { FAILED, SENDING, SENT, DELIVERED, READ }

data class OnlineMessage(
    val id: String,
    val mine: Boolean,
    val author: String,
    val kind: String, // text, photo, voice, video, circle, file, sticker
    val text: String,
    val time: Long,
    val status: Status,
    val ttl: Int = 0,
    val replyId: String? = null,
    val replyText: String? = null,
    val forwardedFrom: String? = null,
    val edited: Boolean = false,
    val reactions: Map<String, String> = emptyMap(),
    val duration: Double = 0.0,
    val wave: List<Int> = emptyList(),
    val info: MediaInfo? = null,
    val preview: String? = null, // base64 JPEG
    val sticker: Int = -1,
    val readyAt: Long = 0, // for files: when mine was uploaded or theirs downloaded
    val lost: Boolean = false // the server no longer keeps the file
) {
    val ready: Boolean get() = info == null || readyAt > 0
    /** Files start the timer only when they are there */
    val expires: Long? get() = if (ttl > 0 && ready) maxOf(time, readyAt) + ttl * 1000L else null
}

data class OnlineRoom(
    val user: String,
    val updated: Long,
    val unread: Int = 0,
    val pinned: Boolean = false,
    val draft: String = ""
)

/** Edits, reactions and read marks that still have to reach the server. */
private class OutboxItem(val id: String, val to: String, val envelope: JSONObject)

/**
 * Online chats: storage, encryption and delivery. State lives on the main thread, slow work runs on [io].
 * The encrypted "E2E2:" JSON is shared with iOS (OnlineChat.swift): k, x, d, r, rt, ids, ttl, dur, w, fwd, f, th, s.
 */
class ChatStore(
    private val app: Context,
    private val crypto: CryptoHelper,
    val auth: AuthManager,
    val mesh: BleMeshManager
) {
    companion object {
        /** Notes to self. They never leave the phone. "~" cannot be part of a username. */
        const val SAVED = "~saved"
        private const val NEW_VERSION = "Сообщение из новой версии Pulse. Обнови приложение."
        private val fileKinds = setOf("video", "circle", "file")

        fun title(kind: String, info: MediaInfo?, sticker: Int): String = when (kind) {
            "video" -> "Видео"
            "circle" -> "Кружок"
            "file" -> info?.safeName ?: "Файл"
            else -> Sticker.all.getOrNull(sticker)?.let { "Стикер «${it.name}»" } ?: "Стикер"
        }
    }

    private val main = Handler(Looper.getMainLooper())
    private val io = Executors.newSingleThreadExecutor()
    private val net = Executors.newFixedThreadPool(3)
    private val scope = MainScope()
    private val prefs = app.getSharedPreferences("pulse_prefs", Context.MODE_PRIVATE)
    private val media = File(app.filesDir, "media").apply { mkdirs() }
    private val notifications = app.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager

    val relay = OnlineRelayManager { auth.token }
    val rooms = mutableStateListOf<OnlineRoom>()
    val messages = mutableStateMapOf<String, List<OnlineMessage>>()
    val people = mutableStateMapOf<String, RemoteUser>()
    val typing = mutableStateMapOf<String, Long>()
    val transfers = mutableStateMapOf<String, Float>() // message id: 0..1
    private val alive = mutableMapOf<String, AtomicBoolean>()
    var preparing by mutableStateOf(0)
        private set
    var extraNames by mutableStateOf(prefs.getString("extra_names", "")!!.split(',').filter { it.isNotEmpty() })
        private set
    var myColor by mutableStateOf(prefs.getString("color", "") ?: "")
        private set
    var myPhoto by mutableStateOf(prefs.getString("photo", null))
        private set
    private val muted = mutableStateMapOf<String, Boolean>()
    private val blocked = mutableStateMapOf<String, Boolean>()

    /** The chat on screen, if any */
    var active: String? = null
    var foreground = false

    private val outbox = mutableListOf<OutboxItem>()
    private val busy = mutableSetOf<String>()
    private val processing = mutableSetOf<String>()
    private val handled = mutableSetOf<String>()
    private val loadedAt = mutableMapOf<String, Long>()
    private val waiters = mutableMapOf<String, MutableList<(Boolean, Boolean) -> Unit>>()

    val username: String get() = OnlineRelayManager.clean(mesh.myUsername.value)

    init {
        prefs.getStringSet("muted", null)?.forEach { muted[it] = true }
        prefs.getStringSet("blocked", null)?.forEach { blocked[it] = true }
        notifications.createNotificationChannel(NotificationChannel("pulse_messages", "Сообщения", NotificationManager.IMPORTANCE_HIGH))
        notifications.createNotificationChannel(NotificationChannel("pulse_silent", "Сообщения без звука", NotificationManager.IMPORTANCE_LOW))

        relay.onConnected = {
            auth.publishKey(crypto.publicKeyBase64)
            (rooms.map { it.user } + outbox.map { it.to }).toSet().forEach(::pump)
            resumeTransfers()
        }
        relay.onMessage = ::receive
        relay.onDelivered = { raise(listOf(it), Status.DELIVERED, null) }
        relay.onUndelivered = { id ->
            messages.toMap().forEach { (user, list) ->
                if (list.any { it.id == id && it.mine && it.status == Status.SENT }) change(id, user, true) { it.copy(status = Status.FAILED) }
            }
        }
        relay.onTyping = { if (!isBlocked(it)) typing[it] = System.currentTimeMillis() + 5_000 }
        relay.onSessionEnded = {
            signOut()
            auth.logout("Сессия закончилась, войди снова")
        }
        load()
        if (auth.isAuthenticated.value) relay.connect()

        main.post(object : Runnable {
            override fun run() {
                val now = System.currentTimeMillis()
                typing.filterValues { it < now }.keys.forEach { typing.remove(it) }
                messages.toMap().forEach { (user, list) ->
                    list.filter { m -> m.expires?.let { it <= now } == true }.forEach { remove(it.id, user, null) }
                }
                main.postDelayed(this, 1000)
            }
        })
    }

    // Accounts

    fun signedIn(user: SignedIn) {
        mesh.updateProfile(user.name, user.avatar, user.username, user.bio)
        load()
        relay.connect()
        relay.fetchUser(user.username) { profile, _ ->
            if (profile != null && username == profile.username) saveLook(profile.color ?: "", profile.photo)
        }
    }

    /** The history file stays on the phone and opens again only for the same account. */
    fun signOut() {
        relay.disconnect()
        save(now = true)
        mesh.updateProfile(mesh.myName.value, mesh.myAvatar.value, "", "")
        saveLook("", null)
        saveExtraNames(emptyList())
        reset()
        notifications.cancelAll()
    }

    fun saveProfile(name: String, newUsername: String, bio: String, color: String, photo: String?, done: (String?) -> Unit) {
        auth.syncProfile(newUsername, name, bio, mesh.myAvatar.value, photo, color) { error ->
            if (error == null) {
                val old = file()
                save(now = true)
                mesh.updateProfile(name, mesh.myAvatar.value, newUsername, bio)
                saveLook(color, photo)
                val new = file()
                if (new != old) {
                    io.execute { old.renameTo(new) }
                    relay.connect() // the name is part of the session
                }
            }
            done(error)
        }
    }

    /** The server knows which extra names lead to this account */
    fun loadExtraNames() {
        val me = username
        if (me.isEmpty()) return
        relay.fetchUser(me) { profile, _ -> if (profile != null && me == username) saveExtraNames(profile.extraNames) }
    }

    private fun saveExtraNames(names: List<String>) {
        extraNames = names
        prefs.edit().putString("extra_names", names.joinToString(",")).apply()
    }

    private fun saveLook(color: String, photo: String?) {
        myColor = color
        myPhoto = photo
        prefs.edit().putString("color", color).putString("photo", photo).apply()
    }

    // Storage

    private fun file() = File(app.filesDir, "online_$username.json")
    fun mediaFile(id: String) = File(media, id.filter { it.isLetterOrDigit() || it == '-' || it == '_' })

    fun isHere(msg: OnlineMessage) = msg.info != null && mediaFile(msg.id).exists()

    private fun ensureSaved() {
        if (rooms.none { it.user == SAVED }) rooms.add(OnlineRoom(SAVED, 0))
    }

    private fun reset() {
        alive.values.forEach { it.set(false) }
        alive.clear()
        transfers.clear()
        rooms.clear()
        messages.clear()
        people.clear()
        typing.clear()
        outbox.clear()
        busy.clear()
        processing.clear()
        handled.clear()
        loadedAt.clear()
        waiters.clear()
        active = null
    }

    private fun load() {
        reset()
        if (username.isEmpty()) return
        val root = try { JSONObject(file().readText()) } catch (_: Exception) { return ensureSaved() }
        root.optJSONArray("rooms")?.objects()?.forEach {
            rooms.add(OnlineRoom(it.optString("user"), it.optLong("updated"), it.optInt("unread"), it.optBoolean("pinned"), it.optString("draft")))
        }
        root.optJSONObject("messages")?.let { all -> all.keys().forEach { user -> messages[user] = all.getJSONArray(user).objects().map(::messageFrom) } }
        root.optJSONObject("people")?.let { all -> all.keys().forEach { people[it] = RemoteUser(all.getJSONObject(it)) } }
        root.optJSONArray("outbox")?.objects()?.forEach { outbox.add(OutboxItem(it.optString("id"), it.optString("to"), it.getJSONObject("env"))) }
        messages.values.forEach { list -> list.forEach { handled.add(it.id) } }
        ensureSaved()
    }

    private val saver = Runnable { save(now = true) }

    /** Writes are batched unless [now]. [done] reports, on the main thread, whether the file is on disk. */
    fun save(now: Boolean = false, done: ((Boolean) -> Unit)? = null) {
        main.removeCallbacks(saver)
        if (!now) {
            main.postDelayed(saver, 400)
            return
        }
        if (username.isEmpty()) {
            done?.invoke(false)
            return
        }
        val target = file()
        val roomsNow = rooms.toList()
        val messagesNow = messages.toMap()
        val peopleNow = people.toMap()
        val outboxNow = outbox.toList()
        io.execute {
            val saved = try {
                val root = JSONObject()
                root.put("rooms", JSONArray(roomsNow.map {
                    JSONObject().put("user", it.user).put("updated", it.updated).put("unread", it.unread).put("pinned", it.pinned).put("draft", it.draft)
                }))
                root.put("messages", JSONObject().apply { messagesNow.forEach { (user, list) -> put(user, JSONArray(list.map(::messageJson))) } })
                root.put("people", JSONObject().apply { peopleNow.forEach { (user, p) -> put(user, p.json) } })
                root.put("outbox", JSONArray(outboxNow.map { JSONObject().put("id", it.id).put("to", it.to).put("env", it.envelope) }))
                val temp = File(target.path + ".tmp")
                temp.outputStream().use { out ->
                    out.write(root.toString().toByteArray())
                    out.fd.sync()
                }
                temp.renameTo(target)
            } catch (_: Exception) {
                false
            }
            if (done != null) main.post { done(saved) }
        }
    }

    private fun JSONArray.objects(): List<JSONObject> = List(length()) { getJSONObject(it) }

    private fun messageJson(m: OnlineMessage) = JSONObject()
        .put("id", m.id).put("mine", m.mine).put("author", m.author).put("kind", m.kind).put("text", m.text)
        .put("time", m.time).put("status", m.status.name).put("ttl", m.ttl).put("edited", m.edited)
        .putOpt("replyId", m.replyId).putOpt("replyText", m.replyText).putOpt("fwd", m.forwardedFrom)
        .put("reactions", JSONObject(m.reactions)).put("duration", m.duration).put("wave", JSONArray(m.wave))
        .putOpt("info", m.info?.json()).putOpt("preview", m.preview).put("sticker", m.sticker).put("readyAt", m.readyAt).put("lost", m.lost)

    private fun messageFrom(o: JSONObject) = OnlineMessage(
        id = o.getString("id"), mine = o.optBoolean("mine"), author = o.optString("author"), kind = o.optString("kind", "text"),
        text = o.optString("text"), time = o.optLong("time"),
        status = Status.entries.firstOrNull { it.name == o.optString("status") } ?: Status.SENT,
        ttl = o.optInt("ttl"), replyId = o.str("replyId"), replyText = o.str("replyText"), forwardedFrom = o.str("fwd"),
        edited = o.optBoolean("edited"),
        reactions = o.optJSONObject("reactions")?.let { r -> r.keys().asSequence().associateWith { r.optString(it) } } ?: emptyMap(),
        duration = o.optDouble("duration", 0.0),
        wave = o.optJSONArray("wave")?.let { w -> List(w.length()) { w.optInt(it) } } ?: emptyList(),
        info = o.optJSONObject("info")?.let(MediaInfo::from), preview = o.str("preview"), sticker = o.optInt("sticker", -1),
        readyAt = o.optLong("readyAt"), lost = o.optBoolean("lost")
    )

    // People

    fun name(user: String): String = if (user == SAVED) "Избранное" else people[user]?.name ?: "@$user"
    fun tone(user: String): Tone = Tone.of(user, if (user == SAVED) "#5a66b0" else people[user]?.color)
    val myTone: Tone get() = Tone.of(username, myColor)

    fun isMuted(user: String) = muted[user] == true
    fun isBlocked(user: String) = blocked[user] == true
    fun setMuted(user: String, on: Boolean) = setFlag("muted", muted, user, on)
    fun setBlocked(user: String, on: Boolean) = setFlag("blocked", blocked, user, on)
    private fun setFlag(name: String, map: MutableMap<String, Boolean>, user: String, on: Boolean) {
        if (on) map[user] = true else map.remove(user)
        prefs.edit().putStringSet(name, map.keys.toSet()).apply()
    }

    fun fingerprint(user: String): String? = crypto.fingerprint("online:$user")

    /** Loads the person's profile and key. Callers for one person are served in order. */
    fun withPeer(user: String, refresh: Boolean = false, done: (ready: Boolean, reached: Boolean) -> Unit = { _, _ -> }) {
        if (user == SAVED) return done(false, true)
        val key = "online:$user"
        val fresh = System.currentTimeMillis() - (loadedAt[user] ?: 0) < 300_000
        waiters[user]?.let {
            it.add(done)
            return
        }
        if (!refresh && fresh && crypto.hasKey(key)) return done(true, true)
        val account = username
        waiters[user] = mutableListOf(done)
        relay.fetchUser(user) { profile, reached ->
            if (account != username) return@fetchUser
            if (profile != null) {
                people[user] = profile
                loadedAt[user] = System.currentTimeMillis()
                profile.publicKey?.let { crypto.deriveSharedKey(key, it) }
                save()
            }
            waiters.remove(user)?.forEach { it(crypto.hasKey(key), reached) }
        }
    }

    // Sending

    fun open(user: String) {
        if (rooms.none { it.user == user }) rooms.add(OnlineRoom(user, System.currentTimeMillis()))
        save()
    }

    fun sendText(user: String, text: String, ttl: Int, replyTo: OnlineMessage?) {
        val clean = text.trim()
        if (clean.isNotEmpty()) add(user, outgoing("text", clean, ttl, replyTo))
    }

    fun sendPhoto(user: String, jpeg: ByteArray, ttl: Int) {
        val msg = outgoing("photo", "Фото", ttl, null)
        storeMedia(msg.id, jpeg) { add(user, msg) }
    }

    fun sendVoice(user: String, clip: VoiceClip, ttl: Int, replyTo: OnlineMessage?) {
        val msg = outgoing("voice", "Голосовое сообщение", ttl, replyTo).copy(duration = clip.duration, wave = clip.wave)
        storeMedia(msg.id, clip.data) { add(user, msg) }
    }

    fun forward(msg: OnlineMessage, to: String) {
        val copy = msg.copy(
            id = UUID.randomUUID().toString(), mine = true, author = mesh.myName.value, time = System.currentTimeMillis(),
            status = Status.SENDING, ttl = 0, replyId = null, replyText = null, edited = false, reactions = emptyMap(),
            forwardedFrom = msg.forwardedFrom ?: msg.author
        )
        open(to)
        if (msg.kind == "text" || msg.kind == "sticker") return add(to, copy)
        if (msg.info != null) {
            if (!isHere(msg)) return say("Сначала скачай файл")
            scope.launch {
                val temp = VideoMaker.temp(app)
                val ok = withContext(Dispatchers.IO) { try { mediaFile(msg.id).copyTo(temp); true } catch (_: Exception) { temp.delete(); false } }
                if (ok) store(to, copy.copy(info = msg.info.renewed(), readyAt = 0, lost = false), temp) else say("На телефоне не хватает места")
            }
            return
        }
        io.execute {
            val data = try { mediaFile(msg.id).readBytes() } catch (_: Exception) { return@execute }
            main.post { storeMedia(copy.id, data) { add(to, copy) } }
        }
    }

    fun sendSticker(user: String, index: Int, ttl: Int, replyTo: OnlineMessage?) =
        add(user, outgoing("sticker", title("sticker", null, index), ttl, replyTo).copy(sticker = index))

    fun sendVideo(user: String, uri: Uri, ttl: Int, replyTo: OnlineMessage?) = prepare {
        val small = VideoMaker.compress(app, uri) ?: copy(uri) // some phones cannot compress some videos
        if (small != null) sendClip(user, "video", small, ttl, replyTo)
    }

    fun sendCircle(user: String, file: File, ttl: Int, replyTo: OnlineMessage?) = prepare { sendClip(user, "circle", file, ttl, replyTo) }

    fun sendDocument(user: String, uri: Uri, ttl: Int, replyTo: OnlineMessage?) = prepare {
        val name = withContext(Dispatchers.IO) {
            try {
                app.contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use { if (it.moveToFirst()) it.getString(0) else null }
            } catch (_: Exception) {
                null
            }
        } ?: "Файл"
        val file = copy(uri) ?: return@prepare
        val info = MediaInfo.create(file.length(), name)
        store(user, outgoing("file", info.safeName, ttl, replyTo).copy(info = info), file)
    }

    private fun prepare(work: suspend () -> Unit) {
        val account = username
        preparing++
        scope.launch {
            try { if (account == username) work() } finally { preparing-- }
        }
    }

    private fun say(text: String) = Toast.makeText(app, text, Toast.LENGTH_LONG).show()

    /** Null when it is too big or cannot be read; the user is told why. */
    private suspend fun copy(uri: Uri): File? {
        val temp = VideoMaker.temp(app)
        val problem = withContext(Dispatchers.IO) {
            try {
                var size = 0L
                app.contentResolver.openInputStream(uri)!!.use { input ->
                    temp.outputStream().use { out ->
                        val piece = ByteArray(1 shl 16)
                        while (size <= FileBox.LIMIT) {
                            val got = input.read(piece)
                            if (got < 0) break
                            out.write(piece, 0, got)
                            size += got
                        }
                    }
                }
                if (size > FileBox.LIMIT) "Больше 100 МБ, такое пока не отправить" else if (size == 0L) "Файл пустой" else null
            } catch (_: Exception) {
                "Не удалось открыть файл"
            }
        } ?: return temp
        temp.delete()
        say(problem)
        return null
    }

    private suspend fun sendClip(user: String, kind: String, file: File, ttl: Int, replyTo: OnlineMessage?) {
        val clip = withContext(Dispatchers.IO) { VideoMaker.describe(file) }
        if (clip == null || file.length() > FileBox.LIMIT) {
            file.delete()
            return say(if (clip == null) "Не удалось подготовить видео" else "Больше 100 МБ, такое пока не отправить")
        }
        val info = MediaInfo.create(file.length(), "$kind.mp4", clip.w, clip.h)
        store(user, outgoing(kind, title(kind, info, -1), ttl, replyTo).copy(info = info, preview = clip.preview, duration = clip.duration), file)
    }

    private suspend fun store(user: String, msg: OnlineMessage, temp: File) {
        val account = username
        val target = mediaFile(msg.id)
        val ok = withContext(Dispatchers.IO) {
            try {
                if (!temp.renameTo(target)) temp.copyTo(target, overwrite = true)
                true
            } catch (_: Exception) {
                target.delete()
                false
            } finally {
                temp.delete()
            }
        }
        if (!ok) return say("На телефоне не хватает места")
        if (account != username) {
            target.delete()
            return
        }
        add(user, msg)
        upload(user, msg.id)
    }

    // Files

    private fun find(user: String, id: String) = messages[user]?.firstOrNull { it.id == id }

    private fun upload(user: String, id: String) {
        val msg = find(user, id) ?: return
        if (user == SAVED || !msg.mine || msg.status != Status.SENDING || msg.ready || msg.info == null) return
        transfer(user, msg) { token, on, progress -> FileBox.upload(mediaFile(id), msg.info, token, on, progress) }
    }

    fun download(user: String, id: String) {
        val msg = find(user, id) ?: return
        if (msg.info == null || msg.lost || isHere(msg)) return
        transfer(user, msg) { token, on, progress ->
            FileBox.download(msg.info, mediaFile(id), token, on, progress)
            if (on() && !msg.mine) FileBox.delete(msg.info, token)
        }
    }

    private fun transfer(user: String, msg: OnlineMessage, work: (token: String, on: () -> Boolean, progress: (Float) -> Unit) -> Unit) {
        val id = msg.id
        val token = auth.token ?: return
        if (id in alive) return
        val flag = AtomicBoolean(true)
        val sending = msg.mine && !msg.ready
        alive[id] = flag
        transfers[id] = 0f
        net.execute {
            val error = try {
                work(token, flag::get) { part -> main.post { if (flag.get() && id in transfers) transfers[id] = part } }
                null
            } catch (e: Exception) {
                e
            }
            main.post {
                if (!flag.get()) return@post
                alive.remove(id)
                transfers.remove(id)
                when {
                    error == null -> {
                        change(id, user, null) { it.copy(readyAt = System.currentTimeMillis()) }
                        if (sending) pump(user)
                    }
                    error is FileGone -> change(id, user, null) { it.copy(lost = true) }
                    error is FileRefused || error is java.io.FileNotFoundException -> {
                        if (sending) change(id, user, null) { it.copy(status = Status.FAILED) }
                        say((error as? FileRefused)?.message ?: "Файл не найден на телефоне")
                    }
                    // Without a connection nothing is scheduled: resumeTransfers runs on reconnect
                    relay.isConnected -> main.postDelayed({ if (sending) upload(user, id) else download(user, id) }, 5_000)
                }
            }
        }
    }

    private fun resumeTransfers() {
        messages.toMap().forEach { (user, list) ->
            list.filter { it.info != null }.forEach { if (it.mine) upload(user, it.id) else autoDownload(user, it) }
        }
    }

    private fun autoDownload(user: String, msg: OnlineMessage) {
        if (!msg.ready && !msg.mine && msg.info!!.size <= FileBox.AUTO_LIMIT) download(user, msg.id)
    }

    private fun forget(msg: OnlineMessage) {
        alive.remove(msg.id)?.set(false)
        transfers.remove(msg.id)
        if (msg.kind != "text" && msg.kind != "sticker") io.execute { mediaFile(msg.id).delete() }
    }

    private fun outgoing(kind: String, text: String, ttl: Int, replyTo: OnlineMessage?) = OnlineMessage(
        id = UUID.randomUUID().toString(), mine = true, author = mesh.myName.value, kind = kind, text = text,
        time = System.currentTimeMillis(), status = Status.SENDING, ttl = ttl,
        replyId = replyTo?.id, replyText = replyTo?.text?.take(120)
    )

    private fun storeMedia(id: String, data: ByteArray, then: () -> Unit) {
        val account = username
        io.execute {
            val ok = try { mediaFile(id).writeBytes(data); true } catch (_: Exception) { false }
            main.post { if (ok && account == username) then() }
        }
    }

    private fun add(user: String, new: OnlineMessage) {
        val msg = if (user == SAVED) new.copy(status = Status.READ, readyAt = new.time) else new
        messages[user] = messages[user].orEmpty() + msg
        editRoom(user) { it.copy(updated = msg.time) }
        save()
        if (msg.mine) pump(user)
    }

    fun retry(user: String, msg: OnlineMessage) {
        loadedAt.remove(user)
        // The server may have dropped the old copy of a file, so send a new one
        change(msg.id, user, null) { it.copy(status = Status.SENDING, info = it.info?.renewed(), readyAt = 0) }
        pump(user)
        upload(user, msg.id)
    }

    /**
     * Sends what waits for this person, strictly one by one, so the order never changes.
     * Ids stay the same on a retry, so the server keeps a single copy.
     */
    private fun pump(user: String) {
        if (user in busy || user == SAVED) return
        val msg = messages[user]?.firstOrNull { it.mine && it.status == Status.SENDING && it.ready }
        val item = if (msg == null) outbox.firstOrNull { it.to == user } else null
        val id = msg?.id ?: item?.id ?: return
        val account = username
        busy.add(user)

        fun next() {
            busy.remove(user)
            pump(user)
        }
        fun drop() {
            if (msg != null) change(id, user, null) { it.copy(status = Status.FAILED) }
            outbox.removeAll { it.id == id }
            save()
            next()
        }
        fun later() {
            busy.remove(user)
            if (relay.isConnected) main.postDelayed({ if (account == username) pump(user) }, 5_000)
        }

        withPeer(user) { ready, reached ->
            if (!ready) return@withPeer if (reached) drop() else later()
            val proto = people[user]?.proto ?: 1
            io.execute {
                val payload = try {
                    when {
                        msg != null -> payload(msg, user, proto)
                        proto >= 2 -> seal(item!!.envelope, user)
                        else -> null // an old app would show it as gibberish
                    }
                } catch (_: Exception) {
                    null
                }
                main.post {
                    if (account != username) return@post
                    if (payload == null) return@post drop()
                    relay.sendMessage(id, user, payload, msg != null) { result ->
                        if (account != username) return@sendMessage
                        when (result) {
                            SendResult.STORED -> {
                                raise(listOf(id), Status.SENT, user)
                                outbox.removeAll { it.id == id }
                                save()
                                next()
                            }
                            SendResult.REJECTED -> drop()
                            SendResult.OFFLINE -> later()
                        }
                    }
                }
            }
        }
    }

    private fun payload(m: OnlineMessage, user: String, proto: Int): String? {
        val data = if (m.kind == "photo" || m.kind == "voice") mediaFile(m.id).readBytes() else null
        val text = if (m.info != null || m.kind == "sticker") "${m.text}. Обнови Pulse, чтобы открыть" else m.text // versions before 6.2 show the text
        if (proto < 2) { // apps before 6.0 only understand these three formats
            val prefix = when (m.kind) { "photo" -> "E2E_PHOTO:"; "voice" -> "E2E_VOICE:"; else -> "E2E:" }
            return crypto.encryptOnline(data ?: text.toByteArray(), "online:$user")?.let { prefix + b64(it) }
        }
        val env = JSONObject().put("k", m.kind)
        if (data != null) env.put("d", b64(data)) else env.put("x", text)
        if (m.info != null) env.put("f", m.info.json()).putOpt("th", m.preview).put("dur", m.duration)
        if (m.kind == "sticker") env.put("s", m.sticker)
        if (m.kind == "voice") env.put("dur", m.duration).put("w", JSONArray(m.wave))
        if (m.ttl > 0) env.put("ttl", m.ttl)
        env.putOpt("r", m.replyId).putOpt("rt", m.replyText).putOpt("fwd", m.forwardedFrom)
        return seal(env, user)
    }

    private fun seal(env: JSONObject, user: String): String? =
        crypto.encryptOnline(env.toString().toByteArray(), "online:$user")?.let { "E2E2:" + b64(it) }

    private fun b64(data: ByteArray) = Base64.encodeToString(data, Base64.NO_WRAP)

    private fun control(user: String, env: JSONObject) {
        if (user == SAVED) return
        outbox.add(OutboxItem(UUID.randomUUID().toString(), user, env))
        save()
        pump(user)
    }

    // Receiving

    private fun receive(id: String, from: String, body: String) {
        if (id in handled || isBlocked(from)) return relay.acknowledge(id)
        if (!processing.add(id)) return
        val account = username
        val kind = body.substringBefore(':', "")
        val cipher = try { Base64.decode(body.substringAfter(':'), Base64.DEFAULT) } catch (_: Exception) { null }
        if (!kind.startsWith("E2E") || cipher == null) {
            return accept(id, from, JSONObject().put("k", "text").put("x", "⚠️ Без шифрования: $body"), 0.0)
        }

        fun attempt(last: Boolean) {
            withPeer(from, refresh = last) { ready, reached ->
                if (last && !reached) {
                    processing.remove(id) // offline: not confirmed, so the server sends it again
                    return@withPeer
                }
                io.execute {
                    var length = 0.0
                    val plain = if (ready) crypto.decryptOnline(cipher, "online:$from") else null
                    val env = plain?.let { open(kind, it) }
                    val ok = env == null || try {
                        env.str("d")?.let { data ->
                            val file = mediaFile(id)
                            file.writeBytes(Base64.decode(data, Base64.DEFAULT))
                            if (env.optString("k") == "voice" && !env.has("dur")) length = voiceLength(file)
                            env.remove("d")
                        }
                        true
                    } catch (_: java.io.IOException) {
                        false // no space: leave it on the server
                    } catch (_: Exception) {
                        true
                    }
                    main.post {
                        if (account != username) return@post
                        when {
                            !ok -> processing.remove(id)
                            env != null -> accept(id, from, env, length)
                            // The person may have a new key (new phone or reinstall): load it once more
                            !last && plain == null -> attempt(true)
                            plain == null -> accept(id, from, JSONObject().put("k", "text").put("x", "🔒 Не удалось расшифровать сообщение"), 0.0)
                            else -> accept(id, from, JSONObject().put("k", "text").put("x", NEW_VERSION), 0.0)
                        }
                    }
                }
            }
        }
        attempt(false)
    }

    private fun open(kind: String, plain: ByteArray): JSONObject? = when (kind) {
        "E2E" -> JSONObject().put("k", "text").put("x", String(plain))
        "E2E_VOICE" -> JSONObject().put("k", "voice").put("d", b64(plain))
        "E2E_PHOTO" -> JSONObject().put("k", "photo").put("d", b64(plain))
        "E2E2" -> try { JSONObject(String(plain)) } catch (_: Exception) { null }
        else -> null
    }

    private fun voiceLength(file: File): Double {
        val meta = MediaMetadataRetriever()
        return try {
            meta.setDataSource(file.path)
            (meta.extractMetadata(MediaMetadataRetriever.METADATA_KEY_DURATION)?.toLongOrNull() ?: 0) / 1000.0
        } catch (_: Exception) {
            0.0
        } finally {
            meta.release()
        }
    }

    private fun accept(id: String, from: String, env: JSONObject, length: Double) {
        val ref = env.str("r")
        when (val kind = env.optString("k")) {
            "read" -> raise(env.optJSONArray("ids")?.let { a -> List(a.length()) { a.optString(it) } } ?: emptyList(), Status.READ, from)
            "edit" -> env.str("x")?.let { text -> change(ref, from, false) { it.copy(text = text, edited = true) } }
            "del" -> ref?.let { remove(it, from, false) }
            "react" -> change(ref, from, null) { it.copy(reactions = merged(it.reactions, from, env.str("x"))) }
            else -> {
                typing.remove(from)
                val info = if (kind in fileKinds) env.optJSONObject("f")?.let(MediaInfo::from)?.takeIf { it.isValid } else null
                val sticker = if (kind == "sticker") env.optInt("s", -1) else -1
                val known = kind == "text" || kind == "photo" || kind == "voice" || info != null || sticker in Sticker.all.indices
                open(from)
                val msg = OnlineMessage(
                    id = id, mine = false, author = name(from), kind = if (known) kind else "text",
                    text = when (kind) {
                        "photo" -> "Фото"
                        "voice" -> "Голосовое сообщение"
                        "text" -> env.optString("x")
                        else -> if (known) title(kind, info, sticker) else env.str("x") ?: NEW_VERSION
                    },
                    time = System.currentTimeMillis(), status = Status.DELIVERED, ttl = maxOf(0, env.optInt("ttl")),
                    replyId = ref, replyText = env.str("rt"), forwardedFrom = env.str("fwd"),
                    duration = env.optDouble("dur", length),
                    wave = env.optJSONArray("w")?.let { w -> List(minOf(w.length(), 32)) { w.optInt(it).coerceIn(0, 100) } } ?: emptyList(),
                    info = info, preview = if (info != null) env.str("th") else null, sticker = sticker
                )
                add(from, msg)
                if (info != null) autoDownload(from, msg)
                if (foreground && active == from) {
                    control(from, JSONObject().put("k", "read").put("ids", JSONArray().put(id)))
                } else {
                    editRoom(from) { it.copy(unread = it.unread + 1) }
                    if (!isMuted(from)) notify(from, msg.text)
                }
            }
        }
        handled.add(id)
        // Confirm only after the message is safely on disk
        save(now = true) { saved ->
            processing.remove(id)
            if (saved) relay.acknowledge(id) else handled.remove(id)
        }
    }

    private fun notify(user: String, text: String) {
        val intent = Intent(app, MainActivity::class.java).putExtra("chat", user).setAction("chat:$user")
        val tap = PendingIntent.getActivity(app, 0, intent, PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
        val note = NotificationCompat.Builder(app, if (mesh.soundEnabled.value) "pulse_messages" else "pulse_silent")
            .setSmallIcon(android.R.drawable.stat_notify_chat)
            .setColor(tone(user).argb)
            .setContentTitle(name(user))
            .setContentText(text)
            .setContentIntent(tap)
            .setAutoCancel(true)
            .build()
        try {
            notifications.notify(user, 1, note)
        } catch (_: SecurityException) {
        }
    }

    // Chat actions

    fun markRead(user: String) {
        notifications.cancel(user, 1)
        val count = rooms.firstOrNull { it.user == user }?.unread ?: 0
        if (count == 0) return
        editRoom(user) { it.copy(unread = 0) }
        val ids = messages[user].orEmpty().filter { !it.mine }.takeLast(count).map { it.id }
        control(user, JSONObject().put("k", "read").put("ids", JSONArray(ids)))
    }

    fun edit(user: String, msg: OnlineMessage, text: String) {
        val clean = text.trim()
        if (clean.isEmpty() || clean == msg.text) return
        change(msg.id, user, true) { it.copy(text = clean, edited = true) }
        control(user, JSONObject().put("k", "edit").put("x", clean).put("r", msg.id))
    }

    fun delete(user: String, msg: OnlineMessage, forBoth: Boolean) {
        remove(msg.id, user, null)
        if (!forBoth || !msg.mine) return
        control(user, JSONObject().put("k", "del").put("r", msg.id))
        val token = auth.token
        if (msg.info != null && token != null) net.execute { FileBox.delete(msg.info, token) }
    }

    fun react(user: String, msg: OnlineMessage, emoji: String) {
        val next = if (msg.reactions["me"] == emoji) "" else emoji
        change(msg.id, user, null) { it.copy(reactions = merged(it.reactions, "me", next)) }
        control(user, JSONObject().put("k", "react").put("x", next).put("r", msg.id))
    }

    fun togglePin(user: String) {
        editRoom(user) { it.copy(pinned = !it.pinned) }
        save()
    }

    fun setDraft(user: String, text: String) {
        editRoom(user) { it.copy(draft = if (text.isBlank()) "" else text) }
        save()
    }

    fun clear(user: String) {
        messages[user]?.forEach(::forget)
        messages.remove(user)
        editRoom(user) { it.copy(unread = 0) }
        save()
    }

    fun deleteRoom(user: String) {
        clear(user)
        rooms.removeAll { it.user == user }
        ensureSaved()
        notifications.cancel(user, 1)
        save()
    }

    private fun merged(old: Map<String, String>, who: String, emoji: String?) =
        if (emoji.isNullOrEmpty()) old - who else old + (who to emoji.take(12))

    private fun editRoom(user: String, change: (OnlineRoom) -> OnlineRoom) {
        val i = rooms.indexOfFirst { it.user == user }
        if (i >= 0) rooms[i] = change(rooms[i])
    }

    private fun change(id: String?, user: String, mine: Boolean?, edit: (OnlineMessage) -> OnlineMessage) {
        val list = messages[user] ?: return
        messages[user] = list.map { if (it.id == id && (mine == null || it.mine == mine)) edit(it) else it }
        save()
    }

    private fun remove(id: String, user: String, mine: Boolean?) {
        val list = messages[user] ?: return
        val gone = list.firstOrNull { it.id == id && (mine == null || it.mine == mine) } ?: return
        messages[user] = list - gone
        forget(gone)
        save()
    }

    /** Moves outgoing messages forward only: sending, sent, delivered, read. */
    private fun raise(ids: List<String>, status: Status, user: String?) {
        if (ids.isEmpty()) return
        val wanted = ids.toSet()
        for ((key, list) in messages.toMap()) {
            if (user != null && user != key || list.none { it.id in wanted }) continue
            messages[key] = list.map { if (it.mine && it.id in wanted && it.status < status) it.copy(status = status) else it }
        }
        save()
    }
}
