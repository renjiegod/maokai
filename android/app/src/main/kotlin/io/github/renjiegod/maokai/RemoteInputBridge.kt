package io.github.renjiegod.maokai

import android.app.Activity
import android.content.ComponentCallbacks2
import android.media.AudioManager
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.view.KeyEvent
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

internal fun remoteAndroidKeyCode(name: String): Int? = when (name) {
    "up" -> KeyEvent.KEYCODE_DPAD_UP
    "down" -> KeyEvent.KEYCODE_DPAD_DOWN
    "left" -> KeyEvent.KEYCODE_DPAD_LEFT
    "right" -> KeyEvent.KEYCODE_DPAD_RIGHT
    "select", "enter", "ok" -> KeyEvent.KEYCODE_DPAD_CENTER
    "back" -> KeyEvent.KEYCODE_BACK
    "menu" -> KeyEvent.KEYCODE_MENU
    "playPause" -> KeyEvent.KEYCODE_MEDIA_PLAY_PAUSE
    "play" -> KeyEvent.KEYCODE_MEDIA_PLAY
    "pause" -> KeyEvent.KEYCODE_MEDIA_PAUSE
    "next" -> KeyEvent.KEYCODE_MEDIA_NEXT
    "previous" -> KeyEvent.KEYCODE_MEDIA_PREVIOUS
    "fastForward" -> KeyEvent.KEYCODE_MEDIA_FAST_FORWARD
    "rewind" -> KeyEvent.KEYCODE_MEDIA_REWIND
    "channelUp" -> KeyEvent.KEYCODE_CHANNEL_UP
    "channelDown" -> KeyEvent.KEYCODE_CHANNEL_DOWN
    "pageUp" -> KeyEvent.KEYCODE_PAGE_UP
    "pageDown" -> KeyEvent.KEYCODE_PAGE_DOWN
    else -> null
}

internal class RemoteInputBridge(
    private val activity: Activity,
    messenger: BinaryMessenger,
) : MethodChannel.MethodCallHandler {
    private val inputChannel = MethodChannel(messenger, "maokai/remote_input")
    private val memoryChannel = MethodChannel(messenger, "maokai/memory")
    private val main = Handler(Looper.getMainLooper())

    init {
        inputChannel.setMethodCallHandler(this)
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "dispatchKey" -> {
                val key = call.argument<String>("key")
                if (key == null) {
                    result.error("invalid_key", "缺少按键名称", null)
                    return
                }
                when (key) {
                    "volumeUp" -> {
                        adjustSystemVolume(AudioManager.ADJUST_RAISE)
                        result.success(true)
                    }
                    "volumeDown" -> {
                        adjustSystemVolume(AudioManager.ADJUST_LOWER)
                        result.success(true)
                    }
                    "mute" -> {
                        adjustSystemVolume(AudioManager.ADJUST_TOGGLE_MUTE)
                        result.success(true)
                    }
                    else -> {
                        val code = remoteAndroidKeyCode(key)
                        if (code == null) {
                            result.success(false)
                            return
                        }
                        main.post {
                            if (activity.isFinishing || activity.isDestroyed) return@post
                            val now = SystemClock.uptimeMillis()
                            activity.dispatchKeyEvent(KeyEvent(now, now, KeyEvent.ACTION_DOWN, code, 0))
                            activity.dispatchKeyEvent(KeyEvent(now, now + 16, KeyEvent.ACTION_UP, code, 0))
                        }
                        result.success(true)
                    }
                }
            }
            else -> result.notImplemented()
        }
    }

    private fun adjustSystemVolume(direction: Int) {
        val audio = activity.getSystemService(AudioManager::class.java) ?: return
        runCatching {
            audio.adjustStreamVolume(AudioManager.STREAM_MUSIC, direction, AudioManager.FLAG_SHOW_UI)
        }
    }

    @Suppress("DEPRECATION")
    fun notifyTrimMemory(level: Int) {
        val severity = when {
            level >= ComponentCallbacks2.TRIM_MEMORY_COMPLETE -> "critical"
            level >= ComponentCallbacks2.TRIM_MEMORY_RUNNING_CRITICAL -> "critical"
            level >= ComponentCallbacks2.TRIM_MEMORY_RUNNING_LOW -> "low"
            level >= ComponentCallbacks2.TRIM_MEMORY_UI_HIDDEN -> "background"
            else -> return
        }
        main.post {
            runCatching {
                memoryChannel.invokeMethod("trim", mapOf("level" to level, "severity" to severity))
            }
        }
    }

    fun dispose() {
        inputChannel.setMethodCallHandler(null)
    }
}
