package io.github.renjiegod.maokai

import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class PlaybackCapabilitiesTest {
    @Test
    fun recognizesVirtualHardwareAndGenymotion() {
        for (hardware in listOf("ranchu", "goldfish", "vbox86")) {
            assertTrue(hardware, isEmulator(hardware, "Google"))
        }
        assertTrue(isEmulator("x86_64", "Genymotion"))
    }

    @Test
    fun keepsHardwareDecodingForDevicesWithGenericManufacturerNames() {
        assertFalse(isEmulator("amlogic", "unknown"))
        assertFalse(isEmulator("qcom", "Google"))
    }
}
