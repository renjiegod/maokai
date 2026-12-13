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
    }
}
