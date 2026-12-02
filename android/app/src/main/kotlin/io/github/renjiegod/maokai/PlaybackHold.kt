package io.github.renjiegod.maokai

import android.view.KeyEvent
import androidx.media3.common.ForwardingPlayer
import androidx.media3.common.Player
import androidx.media3.common.util.UnstableApi
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel

/**
 * On while the app lock covers the app. The lock screen covers Flutter's own controls, but media
 * keys from a headset or TV remote, Bluetooth devices and other apps controlling the media
 * session reach the ExoPlayer directly. While the hold is on they can pause it but not start it.
 */
internal object PlaybackHold {
    @Volatile
    var held = false
}

/** The channel Flutter turns [PlaybackHold] on and off through. */
internal class PlaybackHoldChannel(messenger: BinaryMessenger) {
    private val channel = MethodChannel(messenger, "maokai/playback_hold")

    init {
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "set" -> {
                    val held = call.arguments as? Boolean
                    if (held == null) {
                        result.error("invalid_playback_hold", "播放锁定参数无效", null)
                    } else {
                        PlaybackHold.held = held
                        result.success(null)
                    }
                }
                else -> result.notImplemented()
            }
        }
    }

    fun dispose() {
        channel.setMethodCallHandler(null)
        PlaybackHold.held = false
    }
}

/** What a media key does to the ExoPlayer. */
internal enum class MediaKeyAction { TOGGLE, PLAY, PAUSE, FORWARD, REWIND, NONE }

/**
 * What the media key [keyCode] does, or null for keys the player leaves to the rest of the app.
 * While [held], keys only pause; the others do nothing but still belong to the player, so they
 * don't fall through to the media session, which would play.
 */
internal fun mediaKeyAction(keyCode: Int, held: Boolean): MediaKeyAction? {
    val action = when (keyCode) {
        KeyEvent.KEYCODE_MEDIA_PLAY_PAUSE -> MediaKeyAction.TOGGLE
        KeyEvent.KEYCODE_MEDIA_PLAY -> MediaKeyAction.PLAY
        KeyEvent.KEYCODE_MEDIA_PAUSE -> MediaKeyAction.PAUSE
        KeyEvent.KEYCODE_MEDIA_FAST_FORWARD -> MediaKeyAction.FORWARD
        KeyEvent.KEYCODE_MEDIA_REWIND -> MediaKeyAction.REWIND
        else -> return null
    }
    return when {
        !held -> action
        action == MediaKeyAction.TOGGLE || action == MediaKeyAction.PAUSE -> MediaKeyAction.PAUSE
        else -> MediaKeyAction.NONE
    }
}

/**
 * The player a media session controls. Headset buttons outside the app, Bluetooth devices and
 * other apps go through the session, so they can't start playback while [PlaybackHold] is on.
 */
@UnstableApi
internal class HeldPlayer(player: Player) : ForwardingPlayer(player) {
    override fun play() {
        if (!PlaybackHold.held) super.play()
    }

    override fun setPlayWhenReady(playWhenReady: Boolean) {
        if (!playWhenReady || !PlaybackHold.held) super.setPlayWhenReady(playWhenReady)
    }
}
