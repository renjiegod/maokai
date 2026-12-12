package io.github.renjiegod.maokai

import android.content.Context
import android.net.wifi.WifiManager
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.io.File

/** Keeps Wi-Fi multicast open while DLNA discovery or the renderer runs. */
internal class DlnaBridge(context: Context, messenger: BinaryMessenger) {
    private val channel = MethodChannel(messenger, "maokai/dlna")
    private val lock: WifiManager.MulticastLock? =
        (context.applicationContext.getSystemService(Context.WIFI_SERVICE) as? WifiManager)
            ?.createMulticastLock("maokai-dlna")
            ?.apply { setReferenceCounted(false) }

    init {
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "transcoderPath" -> {
                    val helper = File(context.applicationInfo.nativeLibraryDir, "libmaokai_transcoder.so")
                    result.success(helper.takeIf { it.isFile }?.absolutePath)
                }
                "acquireMulticastLock" -> {
                    val current = lock
                    if (current == null) {
                        result.error("wifi_unavailable", "设备没有 Wi-Fi 服务", null)
                    } else {
                        if (!current.isHeld) current.acquire()
                        result.success(null)
                    }
                }
                "releaseMulticastLock" -> {
                    lock?.takeIf { it.isHeld }?.release()
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
    }

    fun dispose() {
        channel.setMethodCallHandler(null)
        lock?.takeIf { it.isHeld }?.release()
    }
}
