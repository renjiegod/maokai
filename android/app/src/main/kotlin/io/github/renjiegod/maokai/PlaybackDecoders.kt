package io.github.renjiegod.maokai

import android.app.ActivityManager
import android.content.Context
import android.net.ConnectivityManager
import android.os.Handler
import androidx.media3.common.C
import androidx.media3.common.Format
import androidx.media3.common.MimeTypes
import androidx.media3.common.PlaybackException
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
): DecoderRetry? {
    val exo = this as? ExoPlaybackException ?: return null
    if (tried || exo.type != ExoPlaybackException.TYPE_RENDERER) return null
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

internal fun streamingBufferMiB(heapMiB: Int, lowRam: Boolean, metered: Boolean): Int {
    val limit = if (lowRam) 32 else if (metered) 64 else 192
    return (heapMiB / 3).coerceIn(8, limit)
}

@UnstableApi
internal fun streamingLoadControl(context: Context): DefaultLoadControl {
    val memory = context.getSystemService(ActivityManager::class.java)
    val metered = runCatching {
        context.getSystemService(ConnectivityManager::class.java).isActiveNetworkMetered
    }.getOrDefault(true)
    val target = streamingBufferMiB(memory.memoryClass, memory.isLowRamDevice, metered)
    return DefaultLoadControl.Builder()
        .setBufferDurationsMsForStreaming(30_000, if (metered) 50_000 else 90_000, 1_000, 3_000)
        .setTargetBufferBytes(target * 1024 * 1024)
        .setPrioritizeTimeOverSizeThresholds(false)
        .build()
}
