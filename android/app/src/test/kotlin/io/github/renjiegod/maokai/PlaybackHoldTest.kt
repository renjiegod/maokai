package io.github.renjiegod.maokai

import android.view.KeyEvent
import androidx.media3.common.Player
import androidx.media3.common.util.UnstableApi
import java.lang.reflect.Proxy
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

@UnstableApi
class PlaybackHoldTest {
    @After
    fun release() {
        PlaybackHold.held = false
    }

    @Test
    fun mediaKeysOnlyPauseWhileTheLockScreenShows() {
        assertEquals(MediaKeyAction.TOGGLE, mediaKeyAction(KeyEvent.KEYCODE_MEDIA_PLAY_PAUSE, held = false))
        assertEquals(MediaKeyAction.PLAY, mediaKeyAction(KeyEvent.KEYCODE_MEDIA_PLAY, held = false))
        assertEquals(MediaKeyAction.REWIND, mediaKeyAction(KeyEvent.KEYCODE_MEDIA_REWIND, held = false))

        assertEquals(MediaKeyAction.PAUSE, mediaKeyAction(KeyEvent.KEYCODE_MEDIA_PLAY_PAUSE, held = true))
        assertEquals(MediaKeyAction.PAUSE, mediaKeyAction(KeyEvent.KEYCODE_MEDIA_PAUSE, held = true))
        assertEquals(MediaKeyAction.NONE, mediaKeyAction(KeyEvent.KEYCODE_MEDIA_PLAY, held = true))
        assertEquals(MediaKeyAction.NONE, mediaKeyAction(KeyEvent.KEYCODE_MEDIA_FAST_FORWARD, held = true))
        assertEquals(MediaKeyAction.NONE, mediaKeyAction(KeyEvent.KEYCODE_MEDIA_REWIND, held = true))

        // Other keys are left to Flutter and the media session either way.
        assertNull(mediaKeyAction(KeyEvent.KEYCODE_HEADSETHOOK, held = true))
        assertNull(mediaKeyAction(KeyEvent.KEYCODE_DPAD_CENTER, held = false))
    }

    @Test
    fun theMediaSessionCannotStartPlaybackWhileTheLockScreenShows() {
        val calls = mutableListOf<String>()
        val player = Proxy.newProxyInstance(Player::class.java.classLoader, arrayOf(Player::class.java)) { _, method, args ->
            calls += listOfNotNull(method.name, args?.singleOrNull()).joinToString(" ")
            null
        } as Player
        val session = HeldPlayer(player)

        PlaybackHold.held = true
        session.play()
        session.playWhenReady = true
        session.pause()
        session.playWhenReady = false
        PlaybackHold.held = false
        session.play()
        session.playWhenReady = true

        assertEquals(listOf("pause", "setPlayWhenReady false", "play", "setPlayWhenReady true"), calls)
    }
}
