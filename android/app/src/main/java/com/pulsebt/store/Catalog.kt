package com.pulsebt.store

import android.content.Context
import android.content.SharedPreferences
import android.net.Uri
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateListOf
import androidx.compose.runtime.mutableStateMapOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import org.json.JSONArray
import java.io.File
import java.net.HttpURLConnection
import java.net.URL
import java.security.MessageDigest

class Problem(text: String) : Exception(text)

data class Source(val repo: String) {
    val id get() = repo.lowercase()
    val isPulse get() = this == PULSE
    val isStore get() = this == STORE
    val title get() = if (isPulse) "Pulse" else if (isStore) "Pulse Store" else repo.substringAfter('/')

    companion object {
        val PULSE = Source("pulse-bt/pulse")
        val STORE = Source("pulse-bt/pulse-store")

        fun parse(text: String): Source? {
            var path = text.trim()
            for (start in listOf("https://", "http://", "www.", "github.com/")) if (path.startsWith(start, true)) path = path.drop(start.length)
            val parts = path.split('/').filter { it.isNotEmpty() }.take(2)
            if (parts.size != 2 || parts.any { it == "." || it == ".." || !Regex("[A-Za-z0-9._-]+").matches(it) }) return null
            return Source(parts.joinToString("/"))
        }
    }
}

data class Release(val version: String, val notes: String, val file: String, val size: Long, val sha256: String?, val beta: Boolean) {
    /** "7.0.0-beta.2" is shown as "7.0.0, бета 2" */
    val title get() = title(version)
    val sizeText get() = "%.1f МБ".format(size / 1e6)

    /** What is new, and what the author wrote under "Ещё не проверено" */
    val parts: Pair<List<String>, List<String>> get() {
        val news = mutableListOf<String>()
        val untested = mutableListOf<String>()
        var second = false
        notes.lines().map { it.trim() }.filter { it.isNotEmpty() }.forEach { line ->
            if (line.startsWith("#") || line.trim('*', ':', ' ').lowercase() in listOf("что нового", "ещё не проверено")) {
                second = line.contains("не проверено", true)
                if (second || line.contains("что нового", true)) return@forEach
            }
            (if (second) untested else news).add(line.trimStart('-', '*', '#', ' ').replace("**", "").replace("`", ""))
        }
        return news to untested
    }

    companion object {
        fun core(version: String) = version.substringBefore('-')
        fun title(version: String): String {
            if ('-' !in version) return version
            val number = version.substringAfter('-').filter { it.isDigit() }
            return core(version) + ", бета" + if (number.isEmpty()) "" else " $number"
        }

        private fun numbers(text: String) = Regex("\\d+").findAll(text).map { it.value.toLongOrNull() ?: 0 }.toList()
        private fun compare(a: List<Long>, b: List<Long>): Int {
            for (i in 0 until maxOf(a.size, b.size)) a.getOrElse(i) { 0 }.compareTo(b.getOrElse(i) { 0 }).let { if (it != 0) return it }
            return 0
        }

        /** 7.0.0-beta.1 < 7.0.0-beta.2 < 7.0.0 */
        val order = Comparator<String> { a, b ->
            val cores = compare(numbers(core(a)), numbers(core(b)))
            if (cores != 0) cores
            else if ('-' in a != '-' in b) (if ('-' in a) -1 else 1)
            else compare(numbers(a.substringAfter('-', "")), numbers(b.substringAfter('-', "")))
        }
        fun isNewer(a: String, than: String) = order.compare(a, than) > 0

        fun parse(text: String): List<Release> = try {
            val items = JSONArray(text)
            (0 until items.length()).mapNotNull { i ->
                val item = items.getJSONObject(i)
                val assets = item.getJSONArray("assets")
                val apk = (0 until assets.length()).map { assets.getJSONObject(it) }.firstOrNull { it.getString("name").endsWith(".apk", true) }
                val url = apk?.optString("browser_download_url") ?: ""
                if (item.optBoolean("draft") || apk == null || !url.startsWith("https://")) return@mapNotNull null
                Release(
                    item.getString("tag_name").removePrefix("store-").removePrefix("v"), if (item.isNull("body")) "" else item.optString("body"), url, apk.optLong("size"),
                    if (apk.isNull("digest")) null else apk.optString("digest").takeIf { it.startsWith("sha256:") }?.drop(7), item.optBoolean("prerelease")
                )
            }.sortedWith { a, b -> order.compare(b.version, a.version) }
        } catch (_: Exception) {
            emptyList()
        }
    }
}

/** Used only on the main thread; downloads go to the background by themselves. */
object Catalog {
    lateinit var settings: SharedPreferences
        private set
    private lateinit var folder: File
    val sources = mutableStateListOf<Source>()
    private val releases = mutableStateMapOf<String, List<Release>>()
    val failed = mutableStateMapOf<String, Boolean>()
    var betas by mutableStateOf(false)
        private set
    private val running = mutableMapOf<String, CompletableDeferred<File>>()

    fun start(context: Context) {
        settings = context.getSharedPreferences("store", Context.MODE_PRIVATE)
        folder = File(context.cacheDir, "apk")
        betas = on("betas", false)
        sources.clear()
        sources.add(Source.PULSE)
        sources.addAll(settings.getString("sources", "")!!.split('\n').filter { it.isNotEmpty() }.map(::Source))
        (sources + Source.STORE).forEach { s -> settings.getString("releases." + s.id, null)?.let { releases[s.id] = Release.parse(it) } }
    }

    fun on(key: String, usual: Boolean) = settings.getBoolean(key, usual)
    fun set(key: String, value: Boolean) {
        settings.edit().putBoolean(key, value).apply()
        if (key == "betas") betas = value
    }

    fun all(source: Source) = releases[source.id].orEmpty()
    fun latest(source: Source) = releases[source.id]?.firstOrNull { !it.beta }
    /** Only while betas are switched on and nothing finished is newer */
    fun beta(source: Source): Release? {
        val beta = releases[source.id]?.firstOrNull { it.beta }?.takeIf { betas } ?: return null
        val ready = latest(source) ?: return beta
        return beta.takeIf { Release.isNewer(it.version, ready.version) }
    }
    fun older(source: Source): List<Release> {
        val now = listOf(latest(source), beta(source))
        return releases[source.id].orEmpty().filter { (betas || !it.beta) && it !in now }
    }

    suspend fun refresh() = (sources + Source.STORE).forEach { try { load(it) } catch (_: Exception) {} }

    /** GitHub answers only so many questions an hour from one address; many phones can share it */
    @Volatile var limited = false
        private set

    suspend fun load(source: Source) {
        try {
            val text = try { ask(source) } catch (e: java.io.IOException) { kotlinx.coroutines.delay(2_000); ask(source) }
            limited = false
            releases[source.id] = Release.parse(text)
            failed.remove(source.id)
            settings.edit().putString("releases." + source.id, text).apply()
        } catch (e: kotlinx.coroutines.CancellationException) {
            throw e
        } catch (e: Exception) {
            android.util.Log.w("PulseStore", "${source.repo}: ${e.javaClass.simpleName} ${e.message}")
            failed[source.id] = true
            throw if (e is Problem) e else Problem("Нет связи с GitHub")
        }
    }

    private suspend fun ask(source: Source): String = withContext(Dispatchers.IO) {
        val call = URL("https://api.github.com/repos/${source.repo}/releases?per_page=20").openConnection() as HttpURLConnection
        call.connectTimeout = 15_000
        call.readTimeout = 15_000
        call.setRequestProperty("Accept", "application/vnd.github+json")
        call.setRequestProperty("User-Agent", "Pulse-Store")
        try {
            if (call.responseCode == 404) throw Problem("Такого репозитория нет")
            if (call.responseCode == 403 || call.responseCode == 429) {
                limited = true
                throw Problem("GitHub просит подождать, попробуй через час")
            }
            if (call.responseCode != 200) throw Problem("GitHub не ответил (${call.responseCode}), попробуй позже")
            call.inputStream.bufferedReader().readText()
        } finally {
            call.disconnect()
        }
    }

    suspend fun add(text: String) {
        val source = Source.parse(text) ?: throw Problem("Нужна ссылка вида github.com/автор/приложение")
        if ((sources + Source.STORE).any { it.id == source.id }) throw Problem("Этот источник уже добавлен")
        try { load(source) } catch (e: Exception) { forget(source); throw e }
        if (releases[source.id].isNullOrEmpty()) {
            forget(source)
            throw Problem("В релизах этого репозитория нет файлов .apk")
        }
        sources.add(source)
        save()
    }

    fun remove(source: Source) {
        if (source.isPulse) return
        sources.remove(source)
        forget(source)
        save()
    }

    private fun forget(source: Source) {
        releases.remove(source.id)
        failed.remove(source.id)
        settings.edit().remove("releases." + source.id).apply()
    }
    private fun save() = settings.edit().putString("sources", sources.filter { !it.isPulse }.joinToString("\n") { it.repo }).apply()

    // Files

    private fun file(source: Source, release: Release) = File(folder, (source.id + "-" + release.version).replace(Regex("[^a-z0-9.-]"), "_") + ".apk")
    fun filesSize() = folder.listFiles().orEmpty().sumOf { it.length() }
    fun clear() { folder.listFiles().orEmpty().forEach { it.delete() } }

    suspend fun download(source: Source, release: Release, progress: (Float) -> Unit = {}): File {
        val target = file(source, release)
        if (target.exists()) return target
        running[target.path]?.let { return it.await() }
        val job = CompletableDeferred<File>()
        running[target.path] = job
        try {
            withContext(Dispatchers.IO) { fetch(release, target, progress) }
            job.complete(target)
            return target
        } catch (e: Throwable) {
            val said = if (e is Problem || e is kotlinx.coroutines.CancellationException) e else Problem("Файл не скачался, попробуй ещё раз")
            job.completeExceptionally(Problem("Файл не скачался, попробуй ещё раз"))
            throw said
        } finally {
            running.remove(target.path)
        }
    }

    private suspend fun fetch(release: Release, target: File, progress: (Float) -> Unit) {
        folder.mkdirs()
        val part = File(target.path + ".part")
        val call = URL(release.file).openConnection() as HttpURLConnection
        call.connectTimeout = 20_000
        call.readTimeout = 30_000
        try {
            if (call.responseCode != 200 || call.url.protocol != "https") throw Problem("Файл не скачался, попробуй ещё раз")
            val sum = MessageDigest.getInstance("SHA-256")
            var done = 0L
            var shown = 0f
            call.inputStream.use { input ->
                part.outputStream().use { out ->
                    val piece = ByteArray(65_536)
                    while (true) {
                        kotlin.coroutines.coroutineContext[kotlinx.coroutines.Job]?.let { if (!it.isActive) throw kotlinx.coroutines.CancellationException() }
                        val got = input.read(piece)
                        if (got < 0) break
                        out.write(piece, 0, got)
                        sum.update(piece, 0, got)
                        done += got
                        val now = (done.toFloat() / maxOf(1, release.size)).coerceAtMost(1f)
                        if (now - shown > 0.01f) { shown = now; withContext(Dispatchers.Main) { progress(now) } }
                    }
                }
            }
            val real = sum.digest().joinToString("") { "%02x".format(it) }
            if (release.sha256 != null && !real.equals(release.sha256, true)) throw Problem("Файл повреждён при скачивании, попробуй ещё раз")
            if (!part.renameTo(target)) throw Problem("Не хватает места")
        } finally {
            part.delete()
            call.disconnect()
        }
    }

    /** A file picked on the phone, copied so it can be read in peace */
    suspend fun own(context: Context, uri: Uri): File = withContext(Dispatchers.IO) {
        folder.mkdirs()
        File(folder, "own.apk").also { copy ->
            (context.contentResolver.openInputStream(uri) ?: throw Problem("Файл не открылся")).use { input -> copy.outputStream().use { input.copyTo(it) } }
        }
    }
}
