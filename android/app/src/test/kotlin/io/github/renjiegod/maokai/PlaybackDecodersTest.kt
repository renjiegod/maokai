package io.github.renjiegod.maokai

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class PlaybackDecodersTest {
    @Test
    fun retriesOnlyTheFailedComponentOnce() {
        assertEquals(DecoderRetry.FFMPEG_AUDIO, decoderRetry(4003, "audio", false, false, true, false))
        assertEquals(DecoderRetry.OTHER_VIDEO, decoderRetry(4003, "video", false, false, false, true))
        assertEquals(DecoderRetry.NORMAL_OUTPUT, decoderRetry(4003, "audio", true, false, true, false))
        assertNull(decoderRetry(4003, "audio", false, true, true, false))
        assertNull(decoderRetry(4003, "video", false, false, true, false))
        assertNull(decoderRetry(4003, null, false, false, true, true))
        assertNull(decoderRetry(2004, "audio", true, false, true, true))
    }

    @Test
    fun boundsBufferByMemoryAndNetwork() {
        assertEquals(32, streamingBufferMiB(512, true, false))
        assertEquals(64, streamingBufferMiB(512, false, true))
        assertEquals(192, streamingBufferMiB(1024, false, false))
        assertEquals(42, streamingBufferMiB(128, false, false))
        // 32-bit armeabi-v7a / 3 GB RAM TV (e.g. Dangbei X7 Ultra) caps buffer tightly.
        assertEquals(28, streamingBufferMiB(256, false, false, is64Bit = false, totalRamMiB = 3072L))
        assertEquals(28, streamingBufferMiB(512, false, false, is64Bit = true, totalRamMiB = 3072L))
        assertEquals(20, streamingBufferMiB(256, true, false, is64Bit = false, totalRamMiB = 2048L))
    }

    @Test
    fun mapsRemoteInputKeyNames() {
        assertEquals(android.view.KeyEvent.KEYCODE_DPAD_UP, remoteAndroidKeyCode("up"))
        assertEquals(android.view.KeyEvent.KEYCODE_DPAD_CENTER, remoteAndroidKeyCode("select"))
        assertEquals(android.view.KeyEvent.KEYCODE_BACK, remoteAndroidKeyCode("back"))
        assertEquals(android.view.KeyEvent.KEYCODE_MENU, remoteAndroidKeyCode("menu"))
        assertNull(remoteAndroidKeyCode("unknown"))
    }
}
