package io.github.renjiegod.maokai

import android.app.Activity
import io.flutter.plugin.common.BinaryMessenger

/**
 * What players need from Android besides the player itself: audio focus and headphone
 * unplugging for the mpv kernel, this window's brightness for the phone player's swipe, and
 * the app lock's hold on media keys. Each part has its own channel.
 */
internal class PlayerSystemBridge(activity: Activity, messenger: BinaryMessenger) {
    private val audioFocus = MpvAudioFocus(activity, messenger)
    private val brightness = WindowBrightness(activity, messenger)
    private val hold = PlaybackHoldChannel(messenger)

    /** Called from MainActivity.onStop unless the app went to picture-in-picture. */
    fun pauseInBackground() {
        audioFocus.pauseInBackground()
    }

    fun onPictureInPictureModeChanged() {
        brightness.apply()
    }

    fun dispose() {
        audioFocus.dispose()
        brightness.dispose()
        hold.dispose()
    }
}
