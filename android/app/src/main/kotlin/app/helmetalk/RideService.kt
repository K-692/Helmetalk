package app.helmetalk

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.net.wifi.WifiManager
import android.os.Build
import android.os.IBinder
import android.os.PowerManager

/**
 * Keeps the ride running with the screen off or while another app (navigation) is in front:
 * a foreground service (microphone + media) with CPU and Wi-Fi kept awake.
 */
class RideService : Service() {
    private var wake: PowerManager.WakeLock? = null
    private var wifi: WifiManager.WifiLock? = null
    private var multicast: WifiManager.MulticastLock? = null

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val nm = getSystemService(NotificationManager::class.java)
        nm.createNotificationChannel(NotificationChannel("ride", "Ride", NotificationManager.IMPORTANCE_LOW).apply {
            description = "Shown while Helmetalk is on"
        })
        val open = PendingIntent.getActivity(this, 0, Intent(this, MainActivity::class.java)
            .addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP), PendingIntent.FLAG_IMMUTABLE)
        val n = Notification.Builder(this, "ride")
            .setContentTitle("Helmetalk is on")
            .setContentText("Voice and music stay on while you ride")
            .setSmallIcon(android.R.drawable.ic_btn_speak_now)
            .setContentIntent(open)
            .setOngoing(true)
            .build()
        val types = if (Build.VERSION.SDK_INT >= 30)
            ServiceInfo.FOREGROUND_SERVICE_TYPE_MICROPHONE or ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PLAYBACK else 0
        try {
            if (Build.VERSION.SDK_INT >= 29) startForeground(1, n, types) else startForeground(1, n)
        } catch (e: Exception) {
            // No mic permission yet: keep the media part only.
            if (Build.VERSION.SDK_INT >= 29) runCatching { startForeground(1, n, ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PLAYBACK) }
        }
        acquireLocks()
        return START_STICKY
    }

    @Suppress("DEPRECATION")
    private fun acquireLocks() {
        if (wake == null) wake = (getSystemService(Context.POWER_SERVICE) as PowerManager)
            .newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "helmetalk:ride").apply { acquire() }
        val wm = applicationContext.getSystemService(Context.WIFI_SERVICE) as WifiManager
        if (wifi == null) wifi = wm.createWifiLock(
            if (Build.VERSION.SDK_INT >= 29) WifiManager.WIFI_MODE_FULL_LOW_LATENCY else WifiManager.WIFI_MODE_FULL_HIGH_PERF,
            "helmetalk:ride").apply { acquire() }
        if (multicast == null) multicast = wm.createMulticastLock("helmetalk:nsd").apply { setReferenceCounted(false); acquire() }
    }

    override fun onDestroy() {
        runCatching { wake?.release() }; wake = null
        runCatching { wifi?.release() }; wifi = null
        runCatching { multicast?.release() }; multicast = null
        super.onDestroy()
    }
}
