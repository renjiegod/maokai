package io.github.renjiegod.maokai

import android.app.Activity
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.Service
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.IBinder

/** Keep the loopback relay alive while the chosen viewer is in the foreground. */
class ExternalPlaybackService : Service() {
    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val channel = "external_playback"
        getSystemService(NotificationManager::class.java).createNotificationChannel(
            NotificationChannel(channel, "外置播放", NotificationManager.IMPORTANCE_LOW),
        )
        startForeground(
            7302,
            Notification.Builder(this, channel)
                .setSmallIcon(android.R.drawable.ic_media_play)
                .setContentTitle("正在向外置播放器提供视频")
                .setContentText("返回 Maokai 后停止转发")
                .setOngoing(true)
                .build(),
        )
        return START_NOT_STICKY
    }
}

internal fun Activity.closeExternalPlayback() {
    stopService(Intent(this, ExternalPlaybackService::class.java))
}

@Suppress("DEPRECATION")
internal fun Activity.openExternalPlayback(url: String, positionMs: Long): Boolean {
    val uri = Uri.parse(url)
    require(uri.scheme == "http" && uri.host == "127.0.0.1" && uri.port in 1..65535 &&
        uri.userInfo == null && uri.query == null && uri.fragment == null)
    if (PlaybackHold.held || isFinishing || isDestroyed) return false
    val view = Intent(Intent.ACTION_VIEW).apply {
        setDataAndType(uri, "video/*")
        // Optional resume hints understood by different players.
        putExtra("position", positionMs.coerceIn(0, Int.MAX_VALUE.toLong()).toInt())
        putExtra("from_start", false)
    }
    if (packageManager.queryIntentActivities(view, PackageManager.MATCH_DEFAULT_ONLY).isEmpty()) return false
    return try {
        startForegroundService(Intent(this, ExternalPlaybackService::class.java))
        startActivity(Intent.createChooser(view, "选择外置播放器"))
        true
    } catch (_: RuntimeException) {
        closeExternalPlayback()
        false
    }
}
