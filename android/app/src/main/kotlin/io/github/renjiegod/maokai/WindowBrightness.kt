package io.github.renjiegod.maokai

import android.annotation.SuppressLint
import android.app.Activity
import android.content.res.Resources
import android.provider.Settings
import android.view.WindowManager
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel

/**
 * The screen brightness of this window, which the phone player sets with a swipe on the left
 * half of the video. The system brightness stays as it is; the window follows it again once
 * the player closes, and while the app is in picture-in-picture, where the rest of the screen
 * belongs to other apps.
 */
internal class WindowBrightness(private val activity: Activity, messenger: BinaryMessenger) {
    private val channel = MethodChannel(messenger, "maokai/screen_brightness")

    /** What the player set, from 0 to 1, or null while the window follows the system. */
    private var level: Float? = null

    init {
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "system" -> result.success(systemBrightness().toDouble())
                "set" -> {
                    val value = (call.arguments as? Number)?.toFloat()
                    if (value == null || !value.isFinite()) {
                        result.error("invalid_brightness", "亮度参数无效", null)
                    } else {
                        // Some phones turn the backlight off at 0.
                        level = value.coerceIn(MIN_LEVEL, 1f)
                        apply()
                        result.success(null)
                    }
                }
                "restore" -> {
                    level = null
                    apply()
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
    }

    private fun systemBrightness(): Float {
        val setting = runCatching {
            Settings.System.getInt(activity.contentResolver, Settings.System.SCREEN_BRIGHTNESS)
        }.getOrNull() ?: return DEFAULT_LEVEL
        return brightnessFraction(setting, settingMaximum())
    }

    /** The largest brightness setting: 255, or more on phones such as Xiaomi's. */
    @SuppressLint("DiscouragedApi")
    private fun settingMaximum(): Int {
        val system = Resources.getSystem()
        val id = system.getIdentifier("config_screenBrightnessSettingMaximum", "integer", "android")
        return if (id == 0) 255 else runCatching { system.getInteger(id) }.getOrDefault(255)
    }

    /** Applies the player's brightness, or the system's in picture-in-picture. */
    fun apply() {
        val target = level.takeUnless { activity.isInPictureInPictureMode }
            ?: WindowManager.LayoutParams.BRIGHTNESS_OVERRIDE_NONE
        val window = activity.window ?: return
        val attributes = window.attributes
        if (attributes.screenBrightness == target) return
        attributes.screenBrightness = target
        window.attributes = attributes
    }

    fun dispose() {
        channel.setMethodCallHandler(null)
        level = null
        apply()
    }

    private companion object {
        const val MIN_LEVEL = 0.01f
        const val DEFAULT_LEVEL = 0.5f
    }
}

/** A brightness setting from 0 to [maximum] as the fraction a window uses. */
internal fun brightnessFraction(setting: Int, maximum: Int): Float =
    (setting.toFloat() / (if (maximum > 0) maximum else 255)).coerceIn(0f, 1f)
