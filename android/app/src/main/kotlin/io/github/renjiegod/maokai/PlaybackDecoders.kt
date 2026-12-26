package io.github.renjiegod.maokai

import android.app.ActivityManager
import android.content.Context
import android.net.ConnectivityManager
import android.os.Handler
import android.os.Process
import androidx.media3.common.C
import androidx.media3.common.Format
import androidx.media3.common.MimeTypes
import androidx.media3.common.PlaybackException
import androidx.media3.common.util.StuckPlayerException
import androidx.media3.common.util.UnstableApi
import androidx.media3.decoder.ffmpeg.FfmpegLibrary
import androidx.media3.exoplayer.DefaultLoadControl
import androidx.media3.exoplayer.DefaultRenderersFactory
import androidx.media3.exoplayer.ExoPlaybackException
import androidx.media3.exoplayer.Renderer
import androidx.media3.exoplayer.mediacodec.MediaCodecInfo
import androidx.media3.exoplayer.mediacodec.MediaCodecSelector
import androidx.media3.exoplayer.mediacodec.MediaCodecUtil
import androidx.media3.exoplayer.video.MediaCodecVideoRenderer
import androidx.media3.exoplayer.video.VideoRendererEventListener

internal enum class DecoderRetry { NORMAL_OUTPUT, FFMPEG_AUDIO, OTHER_VIDEO }

internal fun stuckReason(stuckType: Int): String = when (stuckType) {
    StuckPlayerException.STUCK_BUFFERING_NOT_LOADING -> "stuck_buffering_not_loading"
    StuckPlayerException.STUCK_BUFFERING_NO_PROGRESS -> "stuck_buffering_no_progress"
    StuckPlayerException.STUCK_PLAYING_NO_PROGRESS -> "stuck_playing_no_progress"
    StuckPlayerException.STUCK_PLAYING_NOT_ENDING -> "stuck_playing_not_ending"
    StuckPlayerException.STUCK_SUPPRESSED -> "stuck_suppressed"
    else -> "stuck_unknown"
}

internal fun stuckRetry(
    stuckType: Int,
    tunneling: Boolean,
    tried: Boolean,
    canDecodeAudio: Boolean,
): DecoderRetry? {
    if (tried || stuckType !in setOf(
            StuckPlayerException.STUCK_PLAYING_NO_PROGRESS,
            StuckPlayerException.STUCK_PLAYING_NOT_ENDING,
        )) return null
    return when {
        tunneling -> DecoderRetry.NORMAL_OUTPUT
        canDecodeAudio -> DecoderRetry.FFMPEG_AUDIO
        else -> null
    }
}

internal fun decoderRetry(
    code: Int,
    component: String?,
    tunneling: Boolean,
    tried: Boolean,
    canDecodeAudio: Boolean,
    hasOtherVideo: Boolean,
): DecoderRetry? {
    if (tried || code !in setOf(
            PlaybackException.ERROR_CODE_DECODING_FAILED,
            PlaybackException.ERROR_CODE_DECODER_INIT_FAILED,
            PlaybackException.ERROR_CODE_AUDIO_TRACK_INIT_FAILED,
            PlaybackException.ERROR_CODE_AUDIO_TRACK_WRITE_FAILED,
        )) return null
    return when {
        tunneling -> DecoderRetry.NORMAL_OUTPUT
        component == "audio" && canDecodeAudio -> DecoderRetry.FFMPEG_AUDIO
        component == "video" && hasOtherVideo -> DecoderRetry.OTHER_VIDEO
        else -> null
    }
}

@UnstableApi
internal fun PlaybackException.component(): String? {
    val exo = this as? ExoPlaybackException ?: return null
    val mime = exo.rendererFormat?.sampleMimeType
    return when {
        MimeTypes.isAudio(mime) -> "audio"
        MimeTypes.isVideo(mime) -> "video"
        exo.rendererName?.contains("Audio") == true -> "audio"
        exo.rendererName?.contains("Video") == true -> "video"
        else -> null
    }
}

@UnstableApi
internal fun PlaybackException.recovery(
    context: Context,
    tried: Boolean,
    tunneling: Boolean,
    preferFfmpeg: Boolean,
    failedVideoDecoder: String?,
    audioMime: String? = null,
    audioDecoder: String? = null,
): DecoderRetry? {
    if (tried) return null
    if (errorCode == PlaybackException.ERROR_CODE_TIMEOUT) {
        val stuck = generateSequence(this as Throwable) { it.cause }
            .take(12)
            .filterIsInstance<StuckPlayerException>()
            .firstOrNull() ?: return null
        val canDecodeAudio = !preferFfmpeg &&
            audioDecoder != "FfmpegAudioRenderer" &&
            audioMime != null &&
            FfmpegLibrary.supportsFormat(audioMime)
        return stuckRetry(stuck.stuckType, tunneling, tried, canDecodeAudio)
    }
    val exo = this as? ExoPlaybackException ?: return null
    if (exo.type != ExoPlaybackException.TYPE_RENDERER) return null
    val format = exo.rendererFormat
    val mime = format?.sampleMimeType
    val component = component()
    val audio = component == "audio" && !preferFfmpeg &&
        exo.rendererName != "FfmpegAudioRenderer" && mime != null &&
        format.cryptoType == C.CRYPTO_TYPE_NONE && FfmpegLibrary.supportsFormat(mime)
    val video = component == "video" && failedVideoDecoder != null &&
        errorCode == PlaybackException.ERROR_CODE_DECODING_FAILED &&
        mime != null && format.cryptoType == C.CRYPTO_TYPE_NONE && runCatching {
            MediaCodecUtil.getDecoderInfosSoftMatch(MediaCodecSelector.DEFAULT, format, false, false)
                .any { it.hardwareAccelerated && it.name != failedVideoDecoder && it.isFormatSupported(context, format) }
        }.getOrDefault(false)
    return decoderRetry(errorCode, component, tunneling, tried, audio, video)
}

@UnstableApi
internal class PlaybackRenderers(
    context: Context,
    preferFfmpeg: Boolean,
    private val excludedDecoder: String?,
) : DefaultRenderersFactory(context) {
    init {
        setEnableDecoderFallback(true)
        setExtensionRendererMode(if (preferFfmpeg) EXTENSION_RENDERER_MODE_PREFER else EXTENSION_RENDERER_MODE_ON)
    }

    override fun buildVideoRenderers(
        context: Context,
        extensionRendererMode: Int,
        mediaCodecSelector: MediaCodecSelector,
        enableDecoderFallback: Boolean,
        eventHandler: Handler,
        eventListener: VideoRendererEventListener,
        allowedVideoJoiningTimeMs: Long,
        out: ArrayList<Renderer>,
    ) {
        val builder = MediaCodecVideoRenderer.Builder(context)
            .setCodecAdapterFactory(codecAdapterFactory)
            .setMediaCodecSelector(mediaCodecSelector)
            .setAllowedJoiningTimeMs(allowedVideoJoiningTimeMs)
            .setEnableDecoderFallback(enableDecoderFallback)
            .setEventHandler(eventHandler)
            .setEventListener(eventListener)
            .setMaxDroppedFramesToNotify(MAX_DROPPED_VIDEO_FRAME_COUNT_TO_NOTIFY)
        out.add(object : MediaCodecVideoRenderer(builder) {
            override fun getDecoderInfos(
                selector: MediaCodecSelector,
                format: Format,
                requiresSecureDecoder: Boolean,
            ): List<MediaCodecInfo> {
                // Keep Media3's display, tunneling, secure codec and DV profile checks.
                // In particular, never reinterpret Profile 5 as plain HEVC.
                val candidates = super.getDecoderInfos(selector, format, requiresSecureDecoder)
                if (format.sampleMimeType != MimeTypes.VIDEO_H265 &&
                    format.sampleMimeType != MimeTypes.VIDEO_DOLBY_VISION &&
                    excludedDecoder == null) return candidates
                val supported = candidates.filter { it.isFormatSupported(context, format) }
                if (excludedDecoder != null) {
                    return supported.filter { it.hardwareAccelerated && it.name != excludedDecoder }
                }
                // Allow under-reported performance limits, but never feed a known
                // incompatible profile to the decoder (e.g. Main 10 on Main-only TV).
                return supported.ifEmpty {
                    candidates.filter { it.isFormatFunctionallySupported(context, format) }
                }.sortedByDescending { it.hardwareAccelerated }
            }
        })
    }
}

internal fun isConstrainedRamDevice(is64Bit: Boolean, totalRamMiB: Long, lowRam: Boolean): Boolean =
    lowRam || !is64Bit || (totalRamMiB in 1L..3584L)

internal fun streamingBufferMiB(
    heapMiB: Int,
    lowRam: Boolean,
    metered: Boolean,
    is64Bit: Boolean = true,
    totalRamMiB: Long = 0L,
): Int {
    val constrained32 = !is64Bit || (totalRamMiB in 1L..3584L)
    val limit = when {
        lowRam && constrained32 -> 20
        constrained32 -> 28
        lowRam -> 32
        metered -> 64
        else -> 192
    }
    return (heapMiB / 3).coerceIn(8, limit)
}

@UnstableApi
internal fun streamingLoadControl(context: Context): DefaultLoadControl {
    val memory = context.getSystemService(ActivityManager::class.java)
    val metered = runCatching {
        context.getSystemService(ConnectivityManager::class.java).isActiveNetworkMetered
    }.getOrDefault(true)
    val info = ActivityManager.MemoryInfo()
    val totalRamMiB = runCatching {
        memory.getMemoryInfo(info)
        info.totalMem / (1024L * 1024L)
    }.getOrDefault(0L)
    val is64Bit = Process.is64Bit()
    val constrained = isConstrainedRamDevice(is64Bit, totalRamMiB, memory.isLowRamDevice)
    val target = streamingBufferMiB(
        memory.memoryClass,
        memory.isLowRamDevice,
        metered,
        is64Bit = is64Bit,
        totalRamMiB = totalRamMiB,
    )
    val minBufferMs = if (constrained) 15_000 else 30_000
    val maxBufferMs = when {
        constrained -> 35_000
        metered -> 50_000
        else -> 90_000
    }
    val rebufferMs = if (constrained) 2_500 else 3_000
    return DefaultLoadControl.Builder()
        .setBufferDurationsMsForStreaming(minBufferMs, maxBufferMs, 1_000, rebufferMs)
        .setTargetBufferBytes(target * 1024 * 1024)
        .setPrioritizeTimeOverSizeThresholds(false)
        .build()
}
