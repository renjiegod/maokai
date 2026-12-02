package io.github.renjiegod.maokai

import org.junit.Assert.assertEquals
import org.junit.Test

class WindowBrightnessTest {
    @Test
    fun readsTheSystemSettingAsAFractionOfItsRange() {
        assertEquals(0.2f, brightnessFraction(51, 255), 1e-6f)
        // Some phones, such as Xiaomi's, count up to 2047.
        assertEquals(0.5f, brightnessFraction(1024, 2048), 1e-6f)
        assertEquals(1f, brightnessFraction(2047, 255), 0f)
        assertEquals(0f, brightnessFraction(-1, 255), 0f)
        // An unknown range counts as 255.
        assertEquals(0.2f, brightnessFraction(51, 0), 1e-6f)
    }
}
