package io.github.renjiegod.maokai

import android.content.Intent
import android.content.res.Configuration
import android.view.KeyEvent
import androidx.media3.common.util.UnstableApi
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine

@UnstableApi
class MainActivity : FlutterActivity() {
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

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val messenger = flutterEngine.dartExecutor.binaryMessenger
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
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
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
}
