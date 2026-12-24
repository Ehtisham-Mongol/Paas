package com.offlineshare.app

import android.app.Notification
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.net.wifi.WifiManager
import android.os.IBinder
import android.os.PowerManager

/** Keeps a connection alive while the screen is off or the app is closed. */
class TransferService : Service() {
    private var wake: PowerManager.WakeLock? = null
    private var wifi: WifiManager.WifiLock? = null

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        intent?.getStringExtra("text")?.let { text = it }
        val started = runCatching {
            startForeground(ID, notification(this), ServiceInfo.FOREGROUND_SERVICE_TYPE_CONNECTED_DEVICE)
        }
        if (started.isFailure) {
            stopSelf()
            return START_NOT_STICKY
        }
        if (wake == null) {
            wake = getSystemService(PowerManager::class.java)
                .newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "paas:connection")
                .apply { setReferenceCounted(false) }
            @Suppress("DEPRECATION")
            wifi = applicationContext.getSystemService(WifiManager::class.java)
                .createWifiLock(WifiManager.WIFI_MODE_FULL_HIGH_PERF, "paas:connection")
                .apply { acquire() }
        }
        wake?.acquire(12 * 60 * 60 * 1000L)
        EngineHost.busy = true
        // Android restarts this without an intent after killing the app. The
        // app then looks for the phone that it was connected to.
        EngineHost.get(this)
        if (intent?.action == DISCONNECT) EngineHost.bridge?.emit(mapOf("e" to "disconnect"))
        return START_STICKY
    }

    override fun onDestroy() {
        wake?.let { if (it.isHeld) it.release() }
        wifi?.let { if (it.isHeld) it.release() }
        EngineHost.busy = false
        super.onDestroy()
    }

    companion object {
        private const val ID = 1
        private const val DISCONNECT = "disconnect"
        private var text = "Looking for the other phone"

        private fun notification(c: Context): Notification {
            Notifier.createChannels(c)
            val open = PendingIntent.getActivity(
                c, 0,
                Intent(c, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP),
                PendingIntent.FLAG_IMMUTABLE,
            )
            val end = PendingIntent.getService(
                c, 0,
                Intent(c, TransferService::class.java).setAction(DISCONNECT),
                PendingIntent.FLAG_IMMUTABLE,
            )
            return Notification.Builder(c, Notifier.CONNECTION)
                .setSmallIcon(R.drawable.ic_stat_paas)
                .setContentTitle(text)
                .setContentIntent(open)
                .setOngoing(true)
                .setShowWhen(false)
                .addAction(Notification.Action.Builder(null, "Disconnect", end).build())
                .build()
        }

        /** Null stops the service. */
        fun set(c: Context, status: String?) {
            val intent = Intent(c, TransferService::class.java)
            if (status == null) {
                c.stopService(intent)
                return
            }
            text = status
            if (EngineHost.busy) {
                c.getSystemService(NotificationManager::class.java).notify(ID, notification(c))
            } else {
                // Android may refuse when the app is in the background.
                runCatching { c.startForegroundService(intent) }
            }
        }
    }
}
