package io.github.renjiegod.maokai

import android.Manifest
import android.app.Activity
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.IBinder
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

/**
 * Keeps Maokai running while downloads continue in the background. Dart does
 * the downloading; this service only holds the process in the foreground
 * with the notification 正在下载 N 项.
 */
class DownloadService : Service() {
    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        instance = this
        // A service started for the foreground must enter it, even to stop.
        val notification = notification(this)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            startForeground(NOTIFICATION_ID, notification, ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC)
        } else {
            startForeground(NOTIFICATION_ID, notification)
        }
        if (count <= 0) finish()
        return START_NOT_STICKY
    }

    // Android 15 allows data sync services six hours a day; the downloads
    // continue while the app stays open.
    override fun onTimeout(startId: Int, fgsType: Int) = finish()

    override fun onDestroy() {
        if (instance === this) instance = null
        started = false
        super.onDestroy()
    }

    private fun refresh() {
        if (count <= 0) {
            finish()
        } else {
            getSystemService(NotificationManager::class.java).notify(NOTIFICATION_ID, notification(this))
        }
    }

    private fun finish() {
        stopForeground(STOP_FOREGROUND_REMOVE)
        stopSelf()
        if (instance === this) instance = null
        started = false
    }

    companion object {
        private const val CHANNEL_ID = "downloads"
        private const val NOTIFICATION_ID = 7301
        private var instance: DownloadService? = null
        private var started = false
        private var count = 0
        private var percent = 0

        /** Shows [downloads] titles in progress; zero stops the service. */
        fun update(context: Context, downloads: Int, progress: Int) {
            count = downloads
            percent = progress
            val running = instance
            if (running != null) {
                // Updating needs no new start, which Android refuses in the background.
                running.refresh()
                return
            }
            if (downloads <= 0 || started) return
            val app = context.applicationContext
            try {
                app.startForegroundService(Intent(app, DownloadService::class.java))
                started = true
            } catch (_: IllegalStateException) {
                // Not allowed from the background; downloads go on while the app is open.
            } catch (_: SecurityException) {
                // Same as above.
            }
        }

        private fun notification(context: Context): Notification {
            val manager = context.getSystemService(NotificationManager::class.java)
            if (manager.getNotificationChannel(CHANNEL_ID) == null) {
                manager.createNotificationChannel(
                    NotificationChannel(CHANNEL_ID, "下载", NotificationManager.IMPORTANCE_LOW).apply {
                        description = "在后台下载影片时显示进度"
                        setShowBadge(false)
                    },
                )
            }
            val open = context.packageManager.getLaunchIntentForPackage(context.packageName)?.let {
                PendingIntent.getActivity(
                    context,
                    0,
                    it.addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP),
                    PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
                )
            }
            return Notification.Builder(context, CHANNEL_ID)
                .setSmallIcon(android.R.drawable.stat_sys_download)
                .setContentTitle("正在下载 $count 项")
                .setContentText(if (percent > 0) "已完成 $percent%" else "下载会在后台继续")
                .setProgress(100, percent, percent <= 0)
                .setOngoing(true)
                .setOnlyAlertOnce(true)
                .setShowWhen(false)
                .setContentIntent(open)
                .build()
        }
    }
}

/** Starts and stops [DownloadService] for the Dart downloads ("maokai/downloads"). */
internal class DownloadBridge(
    private val activity: Activity,
    messenger: BinaryMessenger,
) : MethodChannel.MethodCallHandler {
    private val channel = MethodChannel(messenger, "maokai/downloads")
    private var askedForNotifications = false

    init {
        channel.setMethodCallHandler(this)
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        if (call.method != "update") {
            result.notImplemented()
            return
        }
        val count = call.argument<Number>("count")?.toInt() ?: 0
        val percent = call.argument<Number>("percent")?.toInt()?.coerceIn(0, 100) ?: 0
        if (count > 0) askForNotifications()
        DownloadService.update(activity, count, percent)
        result.success(null)
    }

    /** Android 13 and later ask before showing the progress; downloads work without it. */
    private fun askForNotifications() {
        if (askedForNotifications || Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU) return
        askedForNotifications = true
        if (activity.checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED) {
            activity.requestPermissions(arrayOf(Manifest.permission.POST_NOTIFICATIONS), 7301)
        }
    }

    fun dispose() {
        channel.setMethodCallHandler(null)
        // The downloads stop with the Dart engine; so does the notification.
        DownloadService.update(activity, 0, 0)
    }
}
