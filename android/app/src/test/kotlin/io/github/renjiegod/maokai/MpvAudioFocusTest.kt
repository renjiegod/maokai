package io.github.renjiegod.maokai

import android.media.AudioManager
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class MpvAudioFocusTest {
    @Test
    fun namesTheAnswersFlutterActsOn() {
        assertEquals("granted", audioFocusGrant(AudioManager.AUDIOFOCUS_REQUEST_GRANTED))
        assertEquals("delayed", audioFocusGrant(AudioManager.AUDIOFOCUS_REQUEST_DELAYED))
        assertEquals("denied", audioFocusGrant(AudioManager.AUDIOFOCUS_REQUEST_FAILED))
    }

    @Test
    fun reportsLossesDuckingAndGains() {
        assertEquals("gain", audioFocusEvent(AudioManager.AUDIOFOCUS_GAIN))
        assertEquals("loss", audioFocusEvent(AudioManager.AUDIOFOCUS_LOSS))
        assertEquals("transientLoss", audioFocusEvent(AudioManager.AUDIOFOCUS_LOSS_TRANSIENT))
        assertEquals("duck", audioFocusEvent(AudioManager.AUDIOFOCUS_LOSS_TRANSIENT_CAN_DUCK))
        assertNull(audioFocusEvent(AudioManager.AUDIOFOCUS_GAIN_TRANSIENT))
    }
}
