package com.pulsebt.store

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.job.JobInfo
import android.app.job.JobParameters
import android.app.job.JobScheduler
import android.app.job.JobService
import android.content.BroadcastReceiver
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.pm.PackageInfo
import android.content.pm.PackageInstaller
import android.content.pm.PackageManager
import android.net.ConnectivityManager
import android.net.Uri
import android.os.Build
import android.provider.Settings
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.MainScope
import kotlinx.coroutines.cancel
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.io.File

/** Hands files to Android's own installer. Android itself checks that an update is signed with the key of the installed app. */
object Installer {
    class Phase(val text: String, val part: Float?)

    private lateinit var app: Context
    private val scope: CoroutineScope = MainScope()
    private var job: Job? = null
    private var session = -1
    private var done: () -> Unit = {}
    private var ask: Intent? = null
    var phase by mutableStateOf<Phase?>(null)
        private set
    /** The id of the source that is being installed, "file" for an own file */
    var target by mutableStateOf("")
        private set
    var beta by mutableStateOf(false)
        private set
    var problem by mutableStateOf<String?>(null)
    /** Android holds an app with another key: the package that would have to be removed first */
    var stranger by mutableStateOf<Pair<String, String>?>(null)
    /** Changes whenever the installed apps may have changed */
    private var look by mutableIntStateOf(0)

    fun start(context: Context) { app = context }
    fun look() { look++ }

    private fun info(name: String, flags: Int = 0): PackageInfo? = try { app.packageManager.getPackageInfo(name, flags) } catch (_: Exception) { null }
    fun packageOf(source: Source) = when {
        source.isPulse -> "com.pulsebt.android"
        source.isStore -> app.packageName
        else -> Catalog.settings.getString("package." + source.id, null)
    }

    /** Android only knows "7.0.0", so the beta that was put is remembered here */
    fun installed(source: Source): String? {
        look
        val real = packageOf(source)?.let { info(it)?.versionName } ?: return null
        val put = Catalog.settings.getString("installed." + source.id, null)
        return if (put != null && Release.core(put) == real) put else real
    }

    /** Pulse can be put without the store. Its file then tells which release it is, a beta or the finished one */
    suspend fun recognise(source: Source) {
        val app = packageOf(source)?.let { info(it) } ?: return
        val key = "seen." + source.id
        if (Catalog.settings.getLong(key, 0) == app.lastUpdateTime || target != null) return
        val path = app.applicationInfo?.sourceDir ?: return
        val sum = withContext(Dispatchers.IO) {
            try {
                val hash = java.security.MessageDigest.getInstance("SHA-256")
                File(path).inputStream().use { input ->
                    val piece = ByteArray(65_536)
                    while (true) { val got = input.read(piece); if (got < 0) break; hash.update(piece, 0, got) }
                }
                hash.digest().joinToString("") { "%02x".format(it) }
            } catch (_: java.io.IOException) { null }
        } ?: return
        val release = Catalog.all(source).firstOrNull { it.sha256.equals(sum, true) } ?: return
        Catalog.settings.edit().putString("installed." + source.id, release.version).putLong(key, app.lastUpdateTime).apply()
        look()
    }

    fun open(source: Source) {
        val start = packageOf(source)?.let(app.packageManager::getLaunchIntentForPackage) ?: return
        app.startActivity(start.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
    }

    fun allowed() = app.packageManager.canRequestPackageInstalls()
    fun askAllowed() = app.startActivity(Intent(Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES, Uri.parse("package:" + app.packageName)).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))

    fun install(source: Source, release: Release) = run(source.id, release.beta, {
        val file = Catalog.download(source, release) { part -> if (target == source.id) phase = Phase("Скачиваем…", part * 0.9f) }
        val name = read(file).packageName
        val expected = packageOf(source)
        if ((source.isPulse || source.isStore) && name != expected) throw Problem("В этом релизе не ${source.title}")
        if (!source.isPulse && !source.isStore && (name == app.packageName || name == packageOf(Source.PULSE))) throw Problem("Это приложение выдаёт себя за ${if (name == app.packageName) "Pulse Store" else "Pulse"}")
        done = { Catalog.settings.edit().putString("package." + source.id, name).putString("installed." + source.id, release.version).apply() }
        // The store closes while it is being replaced, so this has to be known before
        if (source.isStore) done()
        file
    })

    fun installFile(uri: Uri) = run("file", false, { Catalog.own(app, uri).also { read(it) } })

    private fun read(file: File): PackageInfo =
        app.packageManager.getPackageArchiveInfo(file.path, 0) ?: run { file.delete(); throw Problem("Это не приложение для Android") }

    private fun run(name: String, isBeta: Boolean, make: suspend () -> File) {
        if (phase != null) return
        if (!allowed()) return askAllowed()
        target = name
        beta = isBeta
        problem = null
        done = {}
        phase = Phase("Готовимся…", 0f)
        job = scope.launch {
            try {
                val file = make()
                val apk = read(file)
                if (differs(file, apk.packageName)) {
                    stranger = apk.packageName to (app.packageManager.getApplicationLabel(info(apk.packageName)!!.applicationInfo).toString())
                    return@launch stop()
                }
                phase = Phase("Передаём Android…", 0.95f)
                withContext(Dispatchers.IO) { offer(file, apk.packageName) }
            } catch (e: Exception) {
                if (e is kotlinx.coroutines.CancellationException) throw e
                stop()
                problem = e.message ?: "Не получилось установить"
            }
        }
    }

    private fun keys(info: PackageInfo?): Set<Int>? {
        if (Build.VERSION.SDK_INT < 28) return null
        val signing = info?.signingInfo ?: return null
        val all = if (signing.hasMultipleSigners()) signing.apkContentsSigners else signing.signingCertificateHistory
        return all?.map { it.hashCode() }?.toSet()?.takeIf { it.isNotEmpty() }
    }

    /** Said in plain words before Android refuses with a code */
    private fun differs(file: File, name: String): Boolean {
        if (Build.VERSION.SDK_INT < 28) return false
        val new = keys(app.packageManager.getPackageArchiveInfo(file.path, PackageManager.GET_SIGNING_CERTIFICATES)) ?: return false
        val old = keys(info(name, PackageManager.GET_SIGNING_CERTIFICATES)) ?: return false
        return new.intersect(old).isEmpty()
    }

    private fun offer(file: File, name: String) {
        val installer = app.packageManager.packageInstaller
        val params = PackageInstaller.SessionParams(PackageInstaller.SessionParams.MODE_FULL_INSTALL).apply { setAppPackageName(name); setSize(file.length()) }
        val id = installer.createSession(params)
        session = id
        installer.openSession(id).use { s ->
            s.openWrite("app", 0, file.length()).use { out -> file.inputStream().use { it.copyTo(out) }; s.fsync(out) }
            // Android writes its answer into the intent, so it has to stay changeable
            val flags = PendingIntent.FLAG_UPDATE_CURRENT or if (Build.VERSION.SDK_INT >= 31) PendingIntent.FLAG_MUTABLE else 0
            s.commit(PendingIntent.getBroadcast(app, id, Intent(app, InstallReceiver::class.java), flags).intentSender)
        }
    }

    fun answer(intent: Intent) {
        val id = intent.getIntExtra(PackageInstaller.EXTRA_SESSION_ID, -1)
        if (id != session) return
        when (intent.getIntExtra(PackageInstaller.EXTRA_STATUS, -99)) {
            PackageInstaller.STATUS_PENDING_USER_ACTION -> {
                @Suppress("DEPRECATION")
                ask = intent.getParcelableExtra<Intent>(Intent.EXTRA_INTENT)?.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                phase = Phase("Подтверди установку", null)
                askAgain()
            }
            PackageInstaller.STATUS_SUCCESS -> { done(); stop(); look() }
            PackageInstaller.STATUS_FAILURE_ABORTED -> stop()
            PackageInstaller.STATUS_FAILURE_CONFLICT -> { stop(); problem = "Android не ставит эту версию поверх той, что стоит" }
            PackageInstaller.STATUS_FAILURE_STORAGE -> { stop(); problem = "На телефоне не хватает места" }
            PackageInstaller.STATUS_FAILURE_INCOMPATIBLE -> { stop(); problem = "Приложение не подходит этому телефону" }
            PackageInstaller.STATUS_FAILURE_BLOCKED -> { stop(); problem = "Телефон запретил установку. Проверь Play Защиту" }
            else -> { stop(); problem = "Android не установил приложение. Если это старая версия, сначала удали новую" }
        }
    }

    fun askAgain() { ask?.let { try { app.startActivity(it) } catch (_: Exception) {} } }

    fun cancel() {
        job?.cancel()
        if (session >= 0) try { app.packageManager.packageInstaller.abandonSession(session) } catch (_: Exception) {}
        stop()
    }

    private fun stop() {
        session = -1
        ask = null
        phase = null
        target = ""
        beta = false
    }

    fun uninstall(name: String) = app.startActivity(Intent(Intent.ACTION_DELETE, Uri.parse("package:$name")).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
}

class InstallReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) = Installer.answer(intent)
}

/** Twice a day, when Android finds it convenient. Betas are never fetched or announced. */
class CheckJob : JobService() {
    private val scope = MainScope()

    override fun onStartJob(params: JobParameters): Boolean {
        scope.launch {
            try { lookForUpdates(this@CheckJob, true) } catch (_: Exception) {}
            jobFinished(params, false)
        }
        return true
    }

    override fun onStopJob(params: JobParameters): Boolean { scope.cancel(); return true }

    companion object {
        fun plan(context: Context) {
            val jobs = context.getSystemService(JobScheduler::class.java)
            if (jobs.getPendingJob(1) == null) jobs.schedule(
                JobInfo.Builder(1, ComponentName(context, CheckJob::class.java)).setRequiredNetworkType(JobInfo.NETWORK_TYPE_ANY).setPeriodic(12 * 3600_000L).build()
            )
        }

        suspend fun lookForUpdates(context: Context, notify: Boolean) {
            Catalog.refresh()
            Installer.recognise(Source.PULSE)
            for (source in listOf(Source.PULSE, Source.STORE)) {
                val have = Installer.installed(source) ?: continue
                val release = Catalog.latest(source)?.takeIf { Release.isNewer(it.version, have) } ?: continue
                val paid = context.getSystemService(ConnectivityManager::class.java).isActiveNetworkMetered
                if (Catalog.on("autoDownload", true) && !(paid && Catalog.on("wifiOnly", true))) try { Catalog.download(source, release) } catch (_: Problem) {}
                if (!notify || !Catalog.on("notify", false) || Catalog.settings.getString("notified." + source.id, "") == release.version) continue
                Catalog.settings.edit().putString("notified." + source.id, release.version).apply()
                val notes = context.getSystemService(NotificationManager::class.java)
                notes.createNotificationChannel(NotificationChannel("new", "Новые версии", NotificationManager.IMPORTANCE_DEFAULT))
                val open = PendingIntent.getActivity(context, 1, Intent(context, MainActivity::class.java), PendingIntent.FLAG_IMMUTABLE)
                notes.notify(source.id.hashCode(), Notification.Builder(context, "new").setSmallIcon(android.R.drawable.stat_sys_download_done).setAutoCancel(true)
                    .setContentTitle("Вышел ${source.title} ${release.version}").setContentText("Открой Pulse Store, чтобы обновить").setContentIntent(open).build())
            }
        }
    }
}
