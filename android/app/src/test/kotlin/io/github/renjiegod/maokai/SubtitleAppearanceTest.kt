package io.github.renjiegod.maokai

import androidx.media3.common.util.UnstableApi
import androidx.media3.ui.CaptionStyleCompat
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

@UnstableApi
class SubtitleAppearanceTest {
    @Test
    fun keepsTheStandardLookWithoutAStyle() {
        for (arguments in listOf(null, "outline", emptyMap<String, Any>())) {
            val standard = SubtitleAppearance.parse(arguments)
            assertEquals(SubtitleAppearance(), standard)
            assertEquals(0.0533f, standard.textSizeFraction, 0.0001f)
            assertEquals(0.08f, standard.bottomPaddingFraction, 0.0001f)
            assertEquals(CaptionStyleCompat.EDGE_TYPE_OUTLINE, standard.edgeType)
            assertEquals(0, standard.backgroundColor)
            assertEquals(-1, standard.color)
            assertTrue(standard.embeddedFontSizes)
        }
    }

    @Test
    fun readsTheStyleFlutterSends() {
        val boxed = SubtitleAppearance.parse(
            mapOf(
                "size" to 150,
                "lift" to 10,
                // Flutter sends ARGB colours above 0x7FFFFFFF as Long.
                "color" to 0xFFFFE14DL,
                "edge" to "box",
                "bold" to true,
            ),
        )
        assertEquals(0.0533f * 1.5f, boxed.textSizeFraction, 0.0001f)
        assertEquals(0.18f, boxed.bottomPaddingFraction, 0.0001f)
        assertEquals(0xFFFFE14D.toInt(), boxed.color)
        assertEquals(CaptionStyleCompat.EDGE_TYPE_NONE, boxed.edgeType)
        assertEquals(0x99000000.toInt(), boxed.backgroundColor)
        assertTrue(boxed.bold)

        val shadow = SubtitleAppearance.parse(mapOf("edge" to "shadow", "size" to 50, "color" to 0x7F00FF00))
        assertEquals(CaptionStyleCompat.EDGE_TYPE_DROP_SHADOW, shadow.edgeType)
        assertEquals(0, shadow.backgroundColor)
        assertEquals(0.0533f / 2, shadow.textSizeFraction, 0.0001f)
        assertEquals(0x7F00FF00, shadow.color)
        assertFalse(shadow.bold)
    }

    @Test
    fun embeddedFontSizesYieldOnceTheUserPicksASize() {
        assertTrue(SubtitleAppearance.parse(mapOf("size" to 100, "lift" to 20)).embeddedFontSizes)
        assertFalse(SubtitleAppearance.parse(mapOf("size" to 110)).embeddedFontSizes)
        assertFalse(SubtitleAppearance.parse(mapOf("size" to 90)).embeddedFontSizes)
    }

    @Test
    fun clampsValuesOutsideTheRanges() {
        val odd = SubtitleAppearance.parse(
            mapOf("size" to 900, "lift" to -5, "color" to "yellow", "edge" to "neon", "bold" to "yes"),
        )
        assertEquals(SubtitleAppearance(size = 200), odd)
        assertEquals(30, SubtitleAppearance.parse(mapOf("lift" to 99)).lift)
        assertEquals(50, SubtitleAppearance.parse(mapOf("size" to 1.0)).size)
    }
}
