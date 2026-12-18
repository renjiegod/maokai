package io.github.renjiegod.maokai

import android.app.ActivityManager
import android.app.UiModeManager
import android.content.Context
import android.content.pm.PackageManager
import android.content.res.Configuration
import android.media.AudioAttributes
import android.media.AudioFormat
import android.media.AudioManager
import android.media.AudioTrack
import android.media.MediaCodecInfo
import android.media.MediaCodecList
import android.os.Build
import android.os.Process
import android.view.Display
import android.view.WindowManager
import androidx.media3.common.MimeTypes
import androidx.media3.common.util.UnstableApi
import androidx.media3.decoder.ffmpeg.FfmpegLibrary

private data class Decoder(val name: String, val hardware: Boolean, val capabilities: MediaCodecInfo.CodecCapabilities)

internal fun isTelevision(context: Context): Boolean =
    BuildConfig.IS_TV ||
        context.packageManager.hasSystemFeature(PackageManager.FEATURE_LEANBACK) ||
        context.getSystemService(UiModeManager::class.java)?.currentModeType == Configuration.UI_MODE_TYPE_TELEVISION

internal fun isEmulator(hardware: String, manufacturer: String): Boolean =
    hardware.contains("ranchu", ignoreCase = true) || hardware.contains("goldfish", ignoreCase = true) ||
        hardware.contains("vbox86", ignoreCase = true) || manufacturer.contains("Genymotion", ignoreCase = true)

internal fun supportsPlaybackPip(context: Context): Boolean =
    !isTelevision(context) && context.packageManager.hasSystemFeature(PackageManager.FEATURE_PICTURE_IN_PICTURE)

@UnstableApi
@Suppress("DEPRECATION")
internal fun playbackCapabilities(context: Context): Map<String, Any> {
    val codecInfos = runCatching { MediaCodecList(MediaCodecList.REGULAR_CODECS).codecInfos.toList() }
        .getOrDefault(emptyList())
        .filterNot(MediaCodecInfo::isEncoder)
    fun decoders(type: String): List<Decoder> = codecInfos.mapNotNull { codec ->
        val mime = codec.supportedTypes.firstOrNull { it.equals(type, true) } ?: return@mapNotNull null
        val capabilities = runCatching { codec.getCapabilitiesForType(mime) }.getOrNull() ?: return@mapNotNull null
        Decoder(codec.name, isHardwareCodec(codec), capabilities)
    }

    val avc = decoders("video/avc")
    val hevc = decoders("video/hevc").filter(Decoder::hardware)
    val av1 = decoders("video/av01").filter(Decoder::hardware)
    val acceleratedVideo = avc.filter(Decoder::hardware) + hevc + av1
    val profileLevels = hevc.flatMap { it.capabilities.profileLevels.toList() }
    val hevcMain10 = profileLevels.any {
        it.profile == MediaCodecInfo.CodecProfileLevel.HEVCProfileMain10 ||
            it.profile == MediaCodecInfo.CodecProfileLevel.HEVCProfileMain10HDR10 ||
            it.profile == MediaCodecInfo.CodecProfileLevel.HEVCProfileMain10HDR10Plus
    }
    val dimensions = listOf(3840 to 2160, 1920 to 1080, 1280 to 720).firstOrNull { (width, height) ->
        acceleratedVideo.any {
            runCatching { it.capabilities.videoCapabilities?.isSizeSupported(width, height) == true }.getOrDefault(false)
        }
    } ?: (1280 to 720)
    val windowManager = context.getSystemService(WindowManager::class.java)
    val displayHdr = runCatching { windowManager?.defaultDisplay?.hdrCapabilities?.supportedHdrTypes }
        .getOrNull() ?: intArrayOf()
    val activityManager = context.getSystemService(ActivityManager::class.java)
    val memInfo = ActivityManager.MemoryInfo()
    val totalRamMb = runCatching {
        activityManager?.getMemoryInfo(memInfo)
        memInfo.totalMem / (1024L * 1024L)
    }.getOrDefault(0L)

    return mapOf(
        "isTelevision" to isTelevision(context),
        "isEmulator" to isEmulator(Build.HARDWARE, Build.MANUFACTURER),
        "is64Bit" to Process.is64Bit(),
        "totalRamMb" to totalRamMb,
        "isLowRam" to (activityManager?.isLowRamDevice == true),
        "supportsPip" to supportsPlaybackPip(context),
        "hasH264" to avc.isNotEmpty(),
        "hasHevc" to hevc.isNotEmpty(),
        "hasHevcMain10" to hevcMain10,
        "hasAv1" to av1.isNotEmpty(),
        "hasDts" to FfmpegLibrary.supportsFormat(MimeTypes.AUDIO_DTS),
        "hasTrueHd" to FfmpegLibrary.supportsFormat(MimeTypes.AUDIO_TRUEHD),
        "hasAc3" to (FfmpegLibrary.supportsFormat(MimeTypes.AUDIO_AC3) || decoders("audio/ac3").isNotEmpty() || supportsAudioOutput(context, AudioFormat.ENCODING_AC3)),
        "hasEac3" to (FfmpegLibrary.supportsFormat(MimeTypes.AUDIO_E_AC3) || decoders("audio/eac3").isNotEmpty() || supportsAudioOutput(context, AudioFormat.ENCODING_E_AC3)),
        "supportsHdr10" to (Display.HdrCapabilities.HDR_TYPE_HDR10 in displayHdr),
        "maxWidth" to dimensions.first,
        "maxHeight" to dimensions.second,
    )
}

private fun isHardwareCodec(codec: MediaCodecInfo): Boolean {
    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) return codec.isHardwareAccelerated
    val name = codec.name.lowercase()
    return !name.startsWith("omx.google.") && !name.startsWith("c2.android.") &&
        !name.contains(".sw.") && !name.contains("ffmpeg")
}

private fun supportsAudioOutput(context: Context, encoding: Int): Boolean {
    val format = AudioFormat.Builder().setEncoding(encoding)
        .setSampleRate(48000).setChannelMask(AudioFormat.CHANNEL_OUT_5POINT1).build()
    val attributes = AudioAttributes.Builder().setUsage(AudioAttributes.USAGE_MEDIA)
        .setContentType(AudioAttributes.CONTENT_TYPE_MOVIE).build()
    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
        return runCatching {
            AudioManager.getDirectPlaybackSupport(format, attributes) != AudioManager.DIRECT_PLAYBACK_NOT_SUPPORTED
        }.getOrDefault(false)
    }
    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
        @Suppress("DEPRECATION")
        return runCatching { AudioTrack.isDirectPlaybackSupported(format, attributes) }.getOrDefault(false)
    }
    val audio = context.getSystemService(AudioManager::class.java) ?: return false
    return runCatching {
        audio.getDevices(AudioManager.GET_DEVICES_OUTPUTS).any { encoding in it.encodings }
    }.getOrDefault(false)
}
