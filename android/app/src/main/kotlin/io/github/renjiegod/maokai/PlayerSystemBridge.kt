package io.github.renjiegod.maokai

import android.app.Activity
import io.flutter.plugin.common.BinaryMessenger

/**
 * What players need from Android besides the player itself: audio focus and headphone
 * unplugging for the mpv kernel. Each part has its own channel.
 */
internal class PlayerSystemBridge(activity: Activity, messenger: BinaryMessenger) {
    private val audioFocus = MpvAudioFocus(activity, messenger)

    /** Called from MainActivity.onStop unless the app went to picture-in-picture. */
    fun pauseInBackground() {
        audioFocus.pauseInBackground()
    }

    fun dispose() {
        audioFocus.dispose()
    }
}
