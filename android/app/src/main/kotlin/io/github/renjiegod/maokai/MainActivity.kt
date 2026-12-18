package io.github.renjiegod.maokai

import android.app.ActivityManager
import android.app.ApplicationExitInfo
import android.content.ComponentCallbacks2
import android.content.Intent
import android.content.res.Configuration
import android.os.Build
import android.view.KeyEvent
import androidx.media3.common.util.UnstableApi
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.StandardMethodCodec

@UnstableApi
class MainActivity : FlutterActivity() {
    private var diagnostics: MethodChannel? = null
    private var clients: RouteClientPool? = null
    private var network: NetworkBridge? = null
    private var player: PlayerBridge? = null
    private var updates: UpdateBridge? = null
    private var dlna: DlnaBridge? = null
    private var localVideos: LocalVideoFiles? = null
    private var downloads: DownloadBridge? = null
    private var smb: SmbBridge? = null
    private var homeWidgets: HomeWidgetBridge? = null
    private var playerSystem: PlayerSystemBridge? = null
    private var remoteInput: RemoteInputBridge? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val messenger = flutterEngine.dartExecutor.binaryMessenger
        if (BuildConfig.IS_TV) {
            diagnostics = MethodChannel(
                messenger, "maokai/diagnostics", StandardMethodCodec.INSTANCE, messenger.makeBackgroundTaskQueue(),
            ).also { channel ->
                channel.setMethodCallHandler { call, result ->
                    if (call.method == "previousExit") {
                        result.success(try { previousExit() } catch (_: RuntimeException) { null })
                    } else {
                        result.notImplemented()
                    }
                }
            }
        }
        val pool = RouteClientPool()
        clients = pool
        network = NetworkBridge(messenger, pool)
        updates = UpdateBridge(this, messenger)
        dlna = DlnaBridge(this, messenger)
        localVideos = LocalVideoFiles(this, messenger)
        downloads = DownloadBridge(this, messenger)
        smb = SmbBridge(messenger)
        homeWidgets = HomeWidgetBridge(this, messenger).also { it.handleIntent(intent) }
        val bridge = PlayerBridge(this, messenger, pool)
        player = bridge
        flutterEngine.platformViewsController.registry.registerViewFactory("maokai/player", bridge.viewFactory)
        playerSystem = PlayerSystemBridge(this, messenger)
        remoteInput = RemoteInputBridge(this, messenger)
    }

    // System kills do not run Dart exception handlers. Only inspect our own
    // foreground process, skipping normal stops, upgrades and background eviction.
    private fun previousExit(): Map<String, Any>? {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.R) return null
        val manager = getSystemService(ActivityManager::class.java) ?: return null
        for (exit in manager.getHistoricalProcessExitReasons(packageName, 0, 8)) {
            if (exit.processName != packageName ||
                exit.importance != ActivityManager.RunningAppProcessInfo.IMPORTANCE_FOREGROUND
            ) continue
            val reason = when (exit.reason) {
                ApplicationExitInfo.REASON_LOW_MEMORY -> "low_memory"
                ApplicationExitInfo.REASON_CRASH -> "crash"
                ApplicationExitInfo.REASON_CRASH_NATIVE -> "native_crash"
                ApplicationExitInfo.REASON_ANR -> "anr"
                ApplicationExitInfo.REASON_SIGNALED -> "signal"
                else -> continue
            }
            return mapOf("timestamp" to exit.timestamp, "reason" to reason, "status" to exit.status)
        }
        return null
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        diagnostics?.setMethodCallHandler(null)
        diagnostics = null
        updates?.dispose()
        updates = null
        dlna?.dispose()
        dlna = null
        localVideos?.dispose()
        localVideos = null
        downloads?.dispose()
        downloads = null
        smb?.dispose()
        smb = null
        homeWidgets?.dispose()
        homeWidgets = null
        player?.dispose()
        player = null
        playerSystem?.dispose()
        playerSystem = null
        remoteInput?.dispose()
        remoteInput = null
        network?.dispose()
        network = null
        clients?.clear()
        clients = null
        super.cleanUpFlutterEngine(flutterEngine)
    }

    override fun onWindowFocusChanged(hasFocus: Boolean) {
        super.onWindowFocusChanged(hasFocus)
        if (hasFocus) player?.restoreFullscreen()
    }

    override fun onStop() {
        if (!isInPictureInPictureMode) {
            player?.pauseInBackground()
            playerSystem?.pauseInBackground()
        }
        super.onStop()
    }

    override fun onPictureInPictureModeChanged(inPip: Boolean, newConfig: Configuration) {
        super.onPictureInPictureModeChanged(inPip, newConfig)
        player?.publishPictureInPictureChange()
        playerSystem?.onPictureInPictureModeChanged()
    }

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        if (updates?.onActivityResult(requestCode, resultCode, data) == true ||
            localVideos?.onActivityResult(requestCode, resultCode, data) == true) return
        super.onActivityResult(requestCode, resultCode, data)
    }

    override fun onRequestPermissionsResult(
        requestCode: Int, permissions: Array<out String>, grantResults: IntArray,
    ) {
        if (updates?.onRequestPermissionsResult(requestCode, grantResults) == true ||
            localVideos?.onRequestPermissionsResult(requestCode, grantResults) == true) return
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        homeWidgets?.handleIntent(intent)
    }

    override fun dispatchKeyEvent(event: KeyEvent): Boolean =
        player?.handleMediaKey(event) == true || super.dispatchKeyEvent(event)

    @Suppress("DEPRECATION")
    override fun onTrimMemory(level: Int) {
        super.onTrimMemory(level)
        remoteInput?.notifyTrimMemory(level)
    }

    @Suppress("DEPRECATION")
    override fun onLowMemory() {
        super.onLowMemory()
        remoteInput?.notifyTrimMemory(ComponentCallbacks2.TRIM_MEMORY_COMPLETE)
    }
}
