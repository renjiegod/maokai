package io.github.renjiegod.maokai

import android.graphics.Color
import android.graphics.Typeface
import androidx.media3.common.util.UnstableApi
import androidx.media3.ui.CaptionStyleCompat
import androidx.media3.ui.SubtitleView

/**
 * The subtitle look picked in Maokai's 字幕样式 settings, as Media3's [SubtitleView] draws it.
 * Text size and the gap below are shares of the view height; PlayerView keeps the view on the picture.
 *
 * Styling carried by the subtitle itself (SSA colours and positions, bold and italic spans) always
 * applies. Its own font sizes (SSA, TTML, WebVTT CSS) apply only at the standard size: once the user
 * picks another size, every text subtitle follows it. Cues the subtitle places itself, such as SSA
 * lines, keep their position, and image subtitles such as PGS keep both size and position.
 */
@UnstableApi
internal data class SubtitleAppearance(
    /** Percent of Media3's standard text size. */
    val size: Int = 100,
    /** Percent of the view height that subtitles sit above the standard position. */
    val lift: Int = 0,
    val color: Int = Color.WHITE,
    val edge: String = OUTLINE,
    val bold: Boolean = false,
) {
    val textSizeFraction: Float
        get() = SubtitleView.DEFAULT_TEXT_SIZE_FRACTION * size / 100f

    val bottomPaddingFraction: Float
        get() = SubtitleView.DEFAULT_BOTTOM_PADDING_FRACTION + lift / 100f

    val embeddedFontSizes: Boolean
        get() = size == 100

    val edgeType: Int
        get() = when (edge) {
            SHADOW -> CaptionStyleCompat.EDGE_TYPE_DROP_SHADOW
            BOX -> CaptionStyleCompat.EDGE_TYPE_NONE
            else -> CaptionStyleCompat.EDGE_TYPE_OUTLINE
        }

    val backgroundColor: Int
        get() = if (edge == BOX) BOX_COLOR else Color.TRANSPARENT

    fun applyTo(view: SubtitleView) {
        val typeface = if (bold) Typeface.DEFAULT_BOLD else Typeface.DEFAULT
        view.setStyle(CaptionStyleCompat(color, backgroundColor, Color.TRANSPARENT, edgeType, Color.BLACK, typeface))
        view.setFractionalTextSize(textSizeFraction)
        view.setApplyEmbeddedStyles(true)
        view.setApplyEmbeddedFontSizes(embeddedFontSizes)
        view.setBottomPaddingFraction(bottomPaddingFraction)
    }

    companion object {
        const val OUTLINE = "outline"
        const val SHADOW = "shadow"
        const val BOX = "box"

        /** 60% black behind each line, as on the other engines. */
        const val BOX_COLOR = 0x99000000.toInt()

        /** Reads the style Flutter sends; anything missing or unknown keeps the standard look. */
        fun parse(arguments: Any?): SubtitleAppearance {
            val values = arguments as? Map<*, *> ?: return SubtitleAppearance()
            fun percent(key: String, standard: Int, range: IntRange) =
                (values[key] as? Number)?.toInt()?.coerceIn(range) ?: standard
            return SubtitleAppearance(
                size = percent("size", 100, 50..200),
                lift = percent("lift", 0, 0..30),
                // ARGB values above 0x7FFFFFFF arrive as Long.
                color = (values["color"] as? Number)?.toLong()?.toInt() ?: Color.WHITE,
                edge = (values["edge"] as? String)?.takeIf { it == SHADOW || it == BOX } ?: OUTLINE,
                bold = values["bold"] == true,
            )
        }
    }
}
