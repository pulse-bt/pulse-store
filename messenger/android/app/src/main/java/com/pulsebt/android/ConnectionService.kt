package com.pulsebt.android

import android.annotation.SuppressLint
import android.app.AlarmManager
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.net.ConnectivityManager
import android.net.Network
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.os.PowerManager
import android.os.SystemClock
import android.provider.Settings
import androidx.core.app.NotificationCompat
import androidx.core.app.ServiceCompat
import androidx.core.content.ContextCompat

/** Keeps the connection to the server while Pulse is closed, so messages show up at once. */
class ConnectionService : Service() {
    private val store get() = (application as PulseApplication).store
    private val main = Handler(Looper.getMainLooper())
    private val network = object : ConnectivityManager.NetworkCallback() {
        override fun onAvailable(network: Network) {
            main.post { store.relay.reconnectIfNeeded() }
        }
    }
    private val alarm by lazy {
        PendingIntent.getForegroundService(this, 1, Intent(this, ConnectionService::class.java), PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
    }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onCreate() {
        super.onCreate()
        getSystemService(ConnectivityManager::class.java).registerDefaultNetworkCallback(network)
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        getSystemService(NotificationManager::class.java).createNotificationChannel(
            NotificationChannel("pulse_connection", "Связь в фоне", NotificationManager.IMPORTANCE_MIN)
        )
        val open = PendingIntent.getActivity(this, 0, Intent(this, MainActivity::class.java), PendingIntent.FLAG_IMMUTABLE)
        val note = NotificationCompat.Builder(this, "pulse_connection")
            .setSmallIcon(android.R.drawable.stat_notify_chat)
            .setContentTitle("Pulse на связи")
            .setContentIntent(open)
            .setOngoing(true)
            .setShowWhen(false)
            .build()
        try {
            ServiceCompat.startForeground(this, 7, note, if (Build.VERSION.SDK_INT >= 34) ServiceInfo.FOREGROUND_SERVICE_TYPE_SPECIAL_USE else 0)
        } catch (_: Exception) {
            stopSelf()
            return START_NOT_STICKY
        }
        if (!wanted(this) || !store.auth.isAuthenticated.value) {
            stopSelf()
            return START_NOT_STICKY
        }
        store.relay.reconnectIfNeeded()
        // Timers sleep together with the phone, this alarm does not
        getSystemService(AlarmManager::class.java)
            .setAndAllowWhileIdle(AlarmManager.ELAPSED_REALTIME_WAKEUP, SystemClock.elapsedRealtime() + 15 * 60_000L, alarm)
        return START_STICKY
    }

    override fun onDestroy() {
        getSystemService(AlarmManager::class.java).cancel(alarm)
        getSystemService(ConnectivityManager::class.java).unregisterNetworkCallback(network)
        super.onDestroy()
    }

    companion object {
        private fun prefs(context: Context) = context.getSharedPreferences("pulse_prefs", Context.MODE_PRIVATE)
        fun wanted(context: Context) = prefs(context).getBoolean("stay_connected", true)

        fun setWanted(context: Context, value: Boolean) {
            prefs(context).edit().putBoolean("stay_connected", value).apply()
            if (value) start(context) else stop(context)
        }

        fun start(context: Context) {
            if (!wanted(context)) return
            try {
                ContextCompat.startForegroundService(context, Intent(context, ConnectionService::class.java))
            } catch (_: Exception) { // Android may refuse while the app is in the background
            }
        }

        fun stop(context: Context) {
            context.stopService(Intent(context, ConnectionService::class.java))
        }

        fun unrestricted(context: Context) =
            context.getSystemService(PowerManager::class.java).isIgnoringBatteryOptimizations(context.packageName)

        /** Without this permission Android cuts the connection while the phone sleeps */
        @SuppressLint("BatteryLife")
        fun batteryIntent(context: Context) = Intent(Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS, Uri.parse("package:${context.packageName}"))
        val batteryList get() = Intent(Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS)
    }
}

/** Brings the connection back after a restart of the phone or an update of the app */
class StartReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        if (intent.action != Intent.ACTION_BOOT_COMPLETED && intent.action != Intent.ACTION_MY_PACKAGE_REPLACED) return
        if ((context.applicationContext as PulseApplication).store.auth.isAuthenticated.value) ConnectionService.start(context)
    }
}
