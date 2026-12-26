package io.github.renjiegod.maokai

import android.app.Activity
import android.app.PictureInPictureParams
import android.content.Context
import android.content.pm.ActivityInfo
import android.graphics.Rect
import android.net.Uri
import android.os.Handler
import android.os.Looper
import android.util.Rational
import android.view.KeyEvent
import android.view.View
import android.view.ViewGroup
import androidx.core.view.WindowCompat
import androidx.core.view.WindowInsetsCompat
import androidx.core.view.WindowInsetsControllerCompat
import androidx.media3.common.AudioAttributes
import androidx.media3.common.C
import androidx.media3.common.MediaItem
import androidx.media3.common.PlaybackException
import androidx.media3.common.Player
import androidx.media3.common.TrackSelectionOverride
import androidx.media3.common.Tracks
import androidx.media3.common.util.StuckPlayerException
import androidx.media3.common.util.UnstableApi
import androidx.media3.datasource.DataSource
import androidx.media3.datasource.DefaultDataSource
import androidx.media3.datasource.HttpDataSource
import androidx.media3.datasource.okhttp.OkHttpDataSource
import androidx.media3.exoplayer.ExoPlayer
import androidx.media3.exoplayer.trackselection.DefaultTrackSelector
import androidx.media3.exoplayer.analytics.AnalyticsListener
import androidx.media3.exoplayer.source.DefaultMediaSourceFactory
import androidx.media3.session.MediaSession
import androidx.media3.ui.AspectRatioFrameLayout
import androidx.media3.ui.PlayerView
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.StandardMessageCodec
import io.flutter.plugin.platform.PlatformView
import io.flutter.plugin.platform.PlatformViewFactory
import java.io.File
import java.io.IOException
import okhttp3.HttpUrl.Companion.toHttpUrlOrNull

@UnstableApi
internal class PlayerBridge(
    private val activity: Activity,
    messenger: BinaryMessenger,
    private val clients: RouteClientPool,
) : MethodChannel.MethodCallHandler, EventChannel.StreamHandler {
    private val commands = MethodChannel(messenger, "maokai/player")
    private val events = EventChannel(messenger, "maokai/player/events")
    private val main = Handler(Looper.getMainLooper())
    private val sessions = LinkedHashMap<String, Session>()
    private var sink: EventChannel.EventSink? = null
    private var activeId: String? = null

    private data class FullscreenState(val orientation: Int, val systemBarsBehavior: Int)
    private var windowBeforeFullscreen: FullscreenState? = null

    private val positions = object : Runnable {
        override fun run() {
            if (sink == null) return
            sessions.values.forEach { it.publish() }
            main.postDelayed(this, 350)
        }
    }

    val viewFactory = object : PlatformViewFactory(StandardMessageCodec.INSTANCE) {
        override fun create(context: Context, viewId: Int, args: Any?): PlatformView {
            val id = (args as? Map<*, *>)?.get("playerId") as? String
                ?: throw IllegalArgumentException("Missing playerId")
            val session = sessions.getOrPut(id) { Session(id) }
            val playerView = PlayerView(context).apply {
                useController = false
                isFocusable = false
                isFocusableInTouchMode = false
                descendantFocusability = ViewGroup.FOCUS_BLOCK_DESCENDANTS
                importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO_HIDE_DESCENDANTS
            }
            session.attach(playerView)
            return object : PlatformView {
                override fun getView(): View = playerView

                override fun dispose() {
                    session.detach(playerView)
                    if (session.player == null && session.view == null) {
                        sessions.remove(id, session)
                    }
                }
            }
        }
    }

    init {
        commands.setMethodCallHandler(this)
        events.setStreamHandler(this)
    }

    override fun onListen(arguments: Any?, eventSink: EventChannel.EventSink) {
        sink = eventSink
        sessions.values.forEach {
            it.lastSnapshot = null
            it.publish()
        }
        main.removeCallbacks(positions)
        main.post(positions)
    }

    override fun onCancel(arguments: Any?) {
        sink = null
        main.removeCallbacks(positions)
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        try {
            if (call.method == "externalPlayers") {
                result.success(activity.externalPlayers())
                return
            }
            if (call.method == "openExternal") {
                result.success(activity.openExternalPlayback(
                    call.argument<String>("target") ?: throw IllegalArgumentException(),
                    call.argument<String>("url") ?: throw IllegalArgumentException(),
                    call.argument<Number>("positionMs")?.toLong() ?: 0,
                ))
                return
            }
            if (call.method == "closeExternal") {
                activity.closeExternalPlayback()
                result.success(null)
                return
            }
            if (call.method == "capabilities") {
                result.success(playbackCapabilities(activity))
                return
            }
            if (call.method == "setFullscreen") {
                setFullscreen(call.arguments as? Boolean ?: throw IllegalArgumentException())
                result.success(null)
                return
            }
            val id = call.argument<String>("playerId") ?: throw IllegalArgumentException()
            val generation = call.argument<Number>("generation")?.toLong()
            if (call.method == "open") {
                val session = sessions.getOrPut(id) { Session(id) }
                session.open(call, generation ?: throw IllegalArgumentException())
                if (activeId != id) sessions[activeId]?.player?.pause()
                activeId = id
                result.success(null)
                return
            }
            if (call.method == "subtitleStyle") {
                // Without a session yet, the next open carries the style.
                sessions[id]?.setSubtitleAppearance(SubtitleAppearance.parse(call.argument<Any>("style")))
                result.success(null)
                return
            }
            val session = sessions[id]
            if (session == null || (generation != null && generation != session.generation)) {
                if (call.method == "close") {
                    result.success(null)
                } else {
                    result.error("player_unavailable", "当前播放会话已结束", null)
                }
                return
            }
            if (call.method == "close") {
                session.release()
                if (session.view == null) sessions.remove(id)
                if (activeId == id) activeId = null
                result.success(null)
                return
            }
            if (call.method == "fit") {
                session.setFit(call.argument<String>("mode"))
                result.success(null)
                return
            }
            val player = session.player ?: throw IllegalStateException()
            val response: Any? = when (call.method) {
                "play" -> player.play()
                "pause" -> player.pause()
                "seek" -> {
                    if (player.isCurrentMediaItemSeekable) {
                        val target = call.argument<Number>("positionMs")?.toLong()
                            ?: throw IllegalArgumentException()
                        player.seekTo(target.coerceIn(0, player.duration.takeIf { it > 0 } ?: Long.MAX_VALUE))
                        true
                    } else {
                        false
                    }
                }
                "speed" -> {
                    val speed = call.argument<Number>("speed")?.toFloat() ?: throw IllegalArgumentException()
                    require(speed.isFinite() && speed in 0.25f..4f)
                    player.setPlaybackSpeed(speed)
                }
                "volume" -> {
                    val volume = call.argument<Number>("volume")?.toFloat() ?: throw IllegalArgumentException()
                    require(volume.isFinite())
                    player.volume = volume.coerceIn(0f, 1f)
                }
                "audioTrack" -> session.selectTrack(C.TRACK_TYPE_AUDIO, call.argument<String>("id"))
                "subtitleTrack" -> session.selectTrack(C.TRACK_TYPE_TEXT, call.argument<String>("id"))
                "pictureInPicture" -> enterPictureInPicture(session, player)
                else -> {
                    result.notImplemented()
                    return
                }
            }
            session.publish()
            result.success(if (response is Unit) null else response)
        } catch (error: IllegalArgumentException) {
            result.error("invalid_player_request", "播放参数无效", error.diagnosticDetails(call.method))
        } catch (error: IllegalStateException) {
            result.error("player_unavailable", "播放器当前无法处理该操作", error.diagnosticDetails(call.method))
        }
    }

    private fun insetsController() =
        WindowCompat.getInsetsController(activity.window, activity.window.decorView)

    private fun setFullscreen(enabled: Boolean) {
        val previous = windowBeforeFullscreen
        if (enabled == (previous != null)) return
        val insets = insetsController()
        if (enabled) {
            val restore = FullscreenState(activity.requestedOrientation, insets.systemBarsBehavior)
            activity.requestedOrientation = ActivityInfo.SCREEN_ORIENTATION_SENSOR_LANDSCAPE
            windowBeforeFullscreen = restore
            restoreFullscreen()
        } else if (previous != null) {
            activity.requestedOrientation = previous.orientation
            windowBeforeFullscreen = null
            insets.systemBarsBehavior = previous.systemBarsBehavior
            insets.show(WindowInsetsCompat.Type.systemBars())
        }
    }

    fun restoreFullscreen() {
        if (windowBeforeFullscreen == null || activity.isInPictureInPictureMode) return
        // Hiding insets also works when Android enforces edge-to-edge.
        val insets = insetsController()
        insets.systemBarsBehavior = WindowInsetsControllerCompat.BEHAVIOR_SHOW_TRANSIENT_BARS_BY_SWIPE
        insets.hide(WindowInsetsCompat.Type.systemBars())
    }

    fun pauseInBackground() {
        sessions.values.forEach { it.player?.pause() }
    }

    fun publishPictureInPictureChange() {
        sessions.values.forEach { it.publish() }
    }

    private fun enterPictureInPicture(session: Session, player: ExoPlayer): Boolean {
        if (!supportsPlaybackPip(activity) || player.playbackState == Player.STATE_IDLE) return false
        val video = player.videoSize
        val videoAspectRatio = video.width * video.pixelWidthHeightRatio / video.height.coerceAtLeast(1)
        val aspectRatio = videoAspectRatio.takeIf { it.isFinite() && it > 0 }
            ?.coerceIn(0.42f, 2.38f) ?: (16f / 9f)
        val params = PictureInPictureParams.Builder()
            .setAspectRatio(Rational((aspectRatio * 10000).toInt(), 10000))
        val bounds = Rect()
        if (session.view?.getGlobalVisibleRect(bounds) == true && !bounds.isEmpty) {
            params.setSourceRectHint(bounds)
        }
        return activity.enterPictureInPictureMode(params.build())
    }

    fun handleMediaKey(event: KeyEvent): Boolean {
        val player = sessions[activeId]?.player ?: return false
        // Behind the app lock screen these keys only pause.
        val action = mediaKeyAction(event.keyCode, PlaybackHold.held) ?: return false
        if (event.action == KeyEvent.ACTION_DOWN && event.repeatCount == 0) {
            when (action) {
                MediaKeyAction.TOGGLE -> if (player.playWhenReady) player.pause() else player.play()
                MediaKeyAction.PLAY -> player.play()
                MediaKeyAction.PAUSE -> player.pause()
                MediaKeyAction.FORWARD -> if (player.isCurrentMediaItemSeekable) player.seekForward()
                MediaKeyAction.REWIND -> if (player.isCurrentMediaItemSeekable) player.seekBack()
                MediaKeyAction.NONE -> Unit
            }
        }
        return true
    }

    fun dispose() {
        activity.closeExternalPlayback()
        setFullscreen(false)
        commands.setMethodCallHandler(null)
        events.setStreamHandler(null)
        sink = null
        main.removeCallbacks(positions)
        sessions.values.forEach { it.release() }
        sessions.clear()
    }

    private inner class Session(private val id: String) {
        var player: ExoPlayer? = null
            private set
        var generation = 0L
            private set
        var view: PlayerView? = null
            private set
        var lastSnapshot: Map<String, Any?>? = null

        private var firstFrame = false
        private var error: NetworkProblem? = null
        private var errorDetails: Map<String, Any>? = null
        private var droppedFrames = 0L
        private var preferredAudioId: String? = null
        private var preferredSubtitleId: String? = null
        private var audioCodec: String? = null
        private var audioMimeType: String? = null
        private var videoCodec: String? = null
        private var videoWidth: Int? = null
        private var videoHeight: Int? = null
        private var videoDecoder: String? = null
        private var audioDecoder: String? = null
        private var recovery: DecoderRetry? = null
        private var retryPending = false
        private var mediaSession: MediaSession? = null
        private var resizeMode = AspectRatioFrameLayout.RESIZE_MODE_FIT
        private var subtitleAppearance = SubtitleAppearance()

        fun setSubtitleAppearance(appearance: SubtitleAppearance) {
            subtitleAppearance = appearance
            view?.subtitleView?.let(appearance::applyTo)
        }

        fun setFit(mode: String?) {
            resizeMode = when (mode) {
                "contain", null -> AspectRatioFrameLayout.RESIZE_MODE_FIT
                "cover" -> AspectRatioFrameLayout.RESIZE_MODE_ZOOM
                "fill" -> AspectRatioFrameLayout.RESIZE_MODE_FILL
                else -> throw IllegalArgumentException()
            }
            view?.resizeMode = resizeMode
        }

        fun open(call: MethodCall, attempt: Long, retry: DecoderRetry? = null) {
            val previous = player.takeIf { retry != null }
            val mode = call.argument<String>("exoMode")
            val preferFfmpeg = mode == "ffmpeg" || retry == DecoderRetry.FFMPEG_AUDIO
            val tunnel = mode == "tunneling" && retry == null && isTelevision(activity)
            val exclude = videoDecoder.takeIf { retry == DecoderRetry.OTHER_VIDEO }
            val previousTracks = previous?.trackSelectionParameters
            val previousSpeed = previous?.playbackParameters
            val previousVolume = previous?.volume
            val url = call.argument<String>("url")
            // Downloaded titles open from app storage without an Emby route.
            val route = if (isLocalFile(url)) null else RouteConfig.parse(call.argument<Any>("route"))
            val uri = parseMediaUri(url)
            val headers = call.argument<Map<String, String>>("headers").orEmpty()
            val position = previous?.currentPosition?.coerceAtLeast(0)
                ?: call.argument<Number>("positionMs")?.toLong()?.coerceAtLeast(0) ?: 0
            val startPlaying = previous?.playWhenReady ?: call.argument<Boolean>("playWhenReady") ?: true
            val subtitles = call.argument<List<Map<String, Any?>>>("subtitles").orEmpty()
                .map(::subtitleConfiguration)
            val item = MediaItem.Builder()
                .setUri(uri)
                .setMimeType(call.argument<String>("mimeType"))
                .setSubtitleConfigurations(subtitles)
                .build()
            val factory: DataSource.Factory = if (route == null) {
                DefaultDataSource.Factory(activity)
            } else {
                OkHttpDataSource.Factory(clients.client(route)).setDefaultRequestProperties(headers)
            }
            val selector = DefaultTrackSelector(activity)
            val builder = ExoPlayer.Builder(activity, PlaybackRenderers(activity, preferFfmpeg, exclude))
                .setTrackSelector(selector)
            if (route != null) builder.setLoadControl(streamingLoadControl(activity))
            release()
            recovery = retry
            generation = attempt
            lastSnapshot = null
            firstFrame = false
            error = null
            errorDetails = null
            droppedFrames = 0
            videoCodec = null
            audioCodec = null
            audioMimeType = null
            videoWidth = null
            videoHeight = null
            videoDecoder = null
            audioDecoder = null
            if (previous == null) {
                preferredAudioId = call.argument<String>("audioTrackId")
                preferredSubtitleId = call.argument<String>("subtitleTrackId")
                setSubtitleAppearance(SubtitleAppearance.parse(call.argument<Any>("subtitleStyle")))
            }

            val current = builder
                // Wrapped so that subtitles saved in app storage load from file: URIs.
                .setMediaSourceFactory(DefaultMediaSourceFactory(DefaultDataSource.Factory(activity, factory)))
                .setAudioAttributes(
                    AudioAttributes.Builder().setUsage(C.USAGE_MEDIA).setContentType(C.AUDIO_CONTENT_TYPE_MOVIE).build(),
                    true,
                )
                .setHandleAudioBecomingNoisy(true)
                .build()
            player = current
            if (supportsPlaybackPip(activity)) {
                mediaSession = MediaSession.Builder(activity, HeldPlayer(current)).setId("maokai-$id-$attempt").build()
            }
            val selection = current.trackSelectionParameters.buildUpon()
            call.argument<String>("audioLanguage")?.let { selection.setPreferredAudioLanguage(it) }
            call.argument<String>("subtitleLanguage")?.let { selection.setPreferredTextLanguage(it) }
            if (call.argument<Boolean>("subtitleEnabled") == false) {
                selection.setTrackTypeDisabled(C.TRACK_TYPE_TEXT, true)
                preferredSubtitleId = null
            }
            current.trackSelectionParameters = previousTracks ?: selection.build()
            selector.setParameters(selector.buildUponParameters().setTunnelingEnabled(tunnel))
            previousSpeed?.let { current.playbackParameters = it }
            previousVolume?.let { current.volume = it }
            current.addListener(object : Player.Listener {
                override fun onEvents(player: Player, events: Player.Events) {
                    if (this@Session.player !== player) return
                    if (events.contains(Player.EVENT_TRACKS_CHANGED)) applyInitialTrackSelections()
                    publish()
                }

                override fun onRenderedFirstFrame() {
                    if (player !== current) return
                    firstFrame = true
                    publish()
                }

                override fun onPlayerError(failure: PlaybackException) {
                    if (player !== current) return
                    val next = failure.recovery(
                        activity, retry != null, current.isTunnelingEnabled, preferFfmpeg,
                        videoDecoder, audioMimeType, audioDecoder,
                    )
                    if (next != null && !retryPending) {
                        // Never release the player inside its own listener dispatch.
                        retryPending = true
                        val fallback = lastSnapshot.orEmpty()
                        main.post {
                            if (player !== current) return@post
                            try {
                                open(call, attempt, next)
                            } catch (error: RuntimeException) {
                                release()
                                sink?.success(fallback + mapOf(
                                    "playerId" to id, "generation" to attempt, "state" to "error",
                                    "errorCode" to "decode", "errorDetails" to error.diagnosticDetails("decoder_retry"),
                                ))
                            }
                        }
                        return
                    }
                    val causes = generateSequence(failure as Throwable) { it.cause }.take(12).toList()
                    val status = causes.filterIsInstance<HttpDataSource.InvalidResponseCodeException>()
                        .firstOrNull()?.responseCode
                    val stuck = causes.filterIsInstance<StuckPlayerException>().firstOrNull()
                    error = describePlaybackError(failure, route, causes, status)
                    errorDetails = buildMap {
                        putAll(failure.diagnosticDetails("media3"))
                        put("engineCode", failure.errorCodeName)
                        put("engineCodeNumber", failure.errorCode)
                        failure.component()?.let { put("component", it) }
                        if (stuck != null) put("reason", stuckReason(stuck.stuckType))
                        val httpStatus = status ?: 407.takeIf { error?.code == "proxy_auth" }
                        if (httpStatus != null) put("httpStatus", httpStatus)
                    }
                    publish()
                }
            })
            current.addAnalyticsListener(object : AnalyticsListener {
                override fun onAudioDecoderInitialized(
                    eventTime: AnalyticsListener.EventTime, decoderName: String,
                    initializedTimestampMs: Long, initializationDurationMs: Long,
                ) {
                    if (player === current) audioDecoder = decoderName
                }

                override fun onVideoDecoderInitialized(
                    eventTime: AnalyticsListener.EventTime, decoderName: String,
                    initializedTimestampMs: Long, initializationDurationMs: Long,
                ) {
                    if (player === current) videoDecoder = decoderName
                }

                override fun onAudioDecoderReleased(eventTime: AnalyticsListener.EventTime, decoderName: String) {
                    if (player === current && audioDecoder == decoderName) audioDecoder = null
                }

                override fun onDroppedVideoFrames(
                    eventTime: AnalyticsListener.EventTime,
                    droppedFrames: Int,
                    elapsedMs: Long,
                ) {
                    if (player !== current) return
                    this@Session.droppedFrames += droppedFrames
                }

                override fun onVideoInputFormatChanged(
                    eventTime: AnalyticsListener.EventTime,
                    format: androidx.media3.common.Format,
                    decoderReuseEvaluation: androidx.media3.exoplayer.DecoderReuseEvaluation?,
                ) {
                    if (player !== current) return
                    videoCodec = format.codecs ?: format.sampleMimeType
                    if (format.width > 0 && format.height > 0) {
                        videoWidth = format.width
                        videoHeight = format.height
                    }
                }

                override fun onAudioInputFormatChanged(
                    eventTime: AnalyticsListener.EventTime,
                    format: androidx.media3.common.Format,
                    decoderReuseEvaluation: androidx.media3.exoplayer.DecoderReuseEvaluation?,
                ) {
                    if (player !== current) return
                    audioCodec = format.codecs ?: format.sampleMimeType
                    audioMimeType = format.sampleMimeType
                }
            })
            view?.player = current
            current.setMediaItem(item, position)
            current.playWhenReady = startPlaying
            current.prepare()
            publish()
        }

        fun attach(playerView: PlayerView) {
            view?.player = null
            view = playerView
            playerView.player = player
            playerView.resizeMode = resizeMode
            // Replaces the system caption style that PlayerView starts with.
            playerView.subtitleView?.let(subtitleAppearance::applyTo)
            updateScreenAwake()
        }

        fun detach(playerView: PlayerView) {
            playerView.player = null
            playerView.keepScreenOn = false
            if (view === playerView) view = null
        }

        fun release() {
            retryPending = false
            view?.player = null
            view?.keepScreenOn = false
            val current = player
            player = null
            mediaSession?.release()
            mediaSession = null
            current?.release()
        }

        fun selectTrack(type: Int, id: String?): Boolean {
            val current = player ?: return false
            if (type == C.TRACK_TYPE_TEXT) preferredSubtitleId = null else preferredAudioId = null
            val selection = current.trackSelectionParameters.buildUpon().clearOverridesOfType(type)
            if (id == null) {
                current.trackSelectionParameters = selection.setTrackTypeDisabled(type, type == C.TRACK_TYPE_TEXT).build()
                return true
            }
            val track = trackGroups(type).firstOrNull { it.id == id && it.group.isTrackSupported(it.index) }
                ?: return false
            current.trackSelectionParameters = selection.setTrackTypeDisabled(type, false)
                .setOverrideForType(TrackSelectionOverride(track.group.mediaTrackGroup, track.index)).build()
            return true
        }

        private fun applyInitialTrackSelections() {
            val audio = preferredAudioId
            if (audio != null) {
                trackGroups(C.TRACK_TYPE_AUDIO).firstOrNull { it.id == audio || it.formatId == audio }
                    ?.let { selectTrack(C.TRACK_TYPE_AUDIO, it.id) }
            }
            val subtitle = preferredSubtitleId
            if (subtitle != null) {
                trackGroups(C.TRACK_TYPE_TEXT).firstOrNull { it.id == subtitle || it.formatId == subtitle }
                    ?.let { selectTrack(C.TRACK_TYPE_TEXT, it.id) }
            }
        }

        private fun trackGroups(type: Int): List<NativeTrack> {
            val groups = player?.currentTracks?.groups ?: return emptyList()
            val tracks = mutableListOf<NativeTrack>()
            groups.forEachIndexed { groupIndex, group ->
                if (type == group.type) {
                    for (trackIndex in 0 until group.length) {
                        val format = group.getTrackFormat(trackIndex)
                        tracks.add(NativeTrack("g$groupIndex-t$trackIndex", group, trackIndex, format.id))
                    }
                }
            }
            return tracks
        }

        private fun updateScreenAwake() {
            val current = player ?: return
            view?.keepScreenOn = current.playWhenReady &&
                (current.playbackState == Player.STATE_BUFFERING || current.playbackState == Player.STATE_READY)
        }

        fun publish() {
            if (retryPending) return
            val current = player ?: return
            val state = when {
                error != null -> "error"
                current.playbackState == Player.STATE_ENDED -> "ended"
                current.playbackState == Player.STATE_BUFFERING -> "buffering"
                current.playbackState == Player.STATE_IDLE -> "idle"
                current.isPlaying -> "playing"
                else -> "paused"
            }
            updateScreenAwake()
            val size = current.videoSize
            val currentWidth = size.width.takeIf { it > 0 } ?: videoWidth
            val currentHeight = size.height.takeIf { it > 0 } ?: videoHeight
            val value = mapOf(
                "playerId" to id,
                "generation" to generation,
                "positionMs" to current.currentPosition.coerceAtLeast(0),
                "durationMs" to current.duration.coerceAtLeast(0),
                "bufferedPositionMs" to current.bufferedPosition.coerceAtLeast(0),
                "state" to state,
                "firstFrame" to firstFrame,
                "inPictureInPicture" to activity.isInPictureInPictureMode,
                "seekable" to current.isCurrentMediaItemSeekable,
                "speed" to current.playbackParameters.speed.toDouble(),
                "audioTracks" to trackGroups(C.TRACK_TYPE_AUDIO).map(NativeTrack::toMap),
                "subtitleTracks" to trackGroups(C.TRACK_TYPE_TEXT).map(NativeTrack::toMap),
                "errorCode" to error?.code,
                "message" to error?.message,
                "errorDetails" to errorDetails,
                "proxyError" to error?.code?.startsWith("proxy_"),
                "droppedFrames" to droppedFrames,
                "videoWidth" to currentWidth,
                "videoHeight" to currentHeight,
                "videoCodec" to videoCodec,
                "audioCodec" to audioCodec,
                "videoDecoder" to videoDecoder,
                "audioDecoder" to audioDecoder,
                "tunneling" to current.isTunnelingEnabled,
                "decoderRetry" to recovery?.name,
            )
            if (value != lastSnapshot) {
                lastSnapshot = value
                sink?.success(value)
            }
        }
    }

    private data class NativeTrack(val id: String, val group: Tracks.Group, val index: Int, val formatId: String?) {
        fun toMap(): Map<String, Any?> {
            val format = group.getTrackFormat(index)
            return mapOf(
                "id" to id,
                "formatId" to formatId,
                "label" to format.label,
                "language" to format.language,
                "selected" to group.isTrackSelected(index),
                "supported" to group.isTrackSupported(index),
                "format" to (format.sampleMimeType ?: format.codecs),
                "forced" to (format.selectionFlags and C.SELECTION_FLAG_FORCED != 0),
            )
        }
    }

    private fun isLocalFile(value: String?) = value?.startsWith("file:///") == true

    private fun parseMediaUri(value: String?): Uri {
        if (isLocalFile(value)) {
            return Uri.parse(value).also { require(!it.path.isNullOrEmpty()) }
        }
        val resource = value?.toHttpUrlOrNull() ?: throw IllegalArgumentException()
        require(resource.encodedUsername.isEmpty() && resource.encodedPassword.isEmpty())
        return Uri.parse(resource.toString())
    }

    // Subtitles come from Emby or, once downloaded online, from the app's own storage.
    private fun parseSubtitleUri(value: String?): Uri {
        if (value == null || !value.startsWith("file:")) return parseMediaUri(value)
        val file = File(Uri.parse(value).path ?: throw IllegalArgumentException()).canonicalFile
        // App storage: internal, plus app-specific external storage where downloads live.
        val roots = listOfNotNull(activity.filesDir.parentFile) +
            activity.getExternalFilesDirs(null).filterNotNull().mapNotNull { it.parentFile }
        require(roots.any { file.path.startsWith(it.canonicalPath + File.separator) })
        return Uri.fromFile(file)
    }

    private fun subtitleConfiguration(subtitle: Map<String, Any?>): MediaItem.SubtitleConfiguration {
        val uri = parseSubtitleUri(subtitle["url"] as? String)
        val mimeType = subtitle["mimeType"] as? String ?: throw IllegalArgumentException()
        val builder = MediaItem.SubtitleConfiguration.Builder(uri).setMimeType(mimeType)
        (subtitle["id"] as? String)?.let(builder::setId)
        (subtitle["language"] as? String)?.let(builder::setLanguage)
        (subtitle["label"] as? String)?.let(builder::setLabel)
        if (subtitle["forced"] == true) builder.setSelectionFlags(C.SELECTION_FLAG_FORCED)
        return builder.build()
    }

    private fun describePlaybackError(
        error: PlaybackException,
        route: RouteConfig?,
        causes: List<Throwable>,
        status: Int?,
    ): NetworkProblem {
        if (status != null) {
            return when (status) {
                401 -> NetworkProblem("http_401", "Emby 登录已过期，请重新登录")
                403 -> NetworkProblem("http_403", "Emby 拒绝了当前播放请求")
                404 -> NetworkProblem("http_404", "Emby 上的媒体地址已失效")
                407 -> NetworkProblem("proxy_auth", "代理要求认证，请检查用户名和密码")
                else -> NetworkProblem("http_error", "媒体请求失败（HTTP $status）")
            }
        }
        return when (error.errorCode) {
            PlaybackException.ERROR_CODE_DECODING_FORMAT_UNSUPPORTED,
            PlaybackException.ERROR_CODE_DECODING_FORMAT_EXCEEDS_CAPABILITIES,
            PlaybackException.ERROR_CODE_PARSING_CONTAINER_UNSUPPORTED,
            PlaybackException.ERROR_CODE_PARSING_MANIFEST_UNSUPPORTED ->
                NetworkProblem("unsupported_format", "此设备无法播放该媒体格式")
            PlaybackException.ERROR_CODE_DECODER_INIT_FAILED,
            PlaybackException.ERROR_CODE_DECODING_FAILED,
            PlaybackException.ERROR_CODE_AUDIO_TRACK_INIT_FAILED,
            PlaybackException.ERROR_CODE_AUDIO_TRACK_WRITE_FAILED ->
                NetworkProblem("decode", "设备无法解码或输出当前媒体")
            PlaybackException.ERROR_CODE_IO_NETWORK_CONNECTION_FAILED,
            PlaybackException.ERROR_CODE_IO_NETWORK_CONNECTION_TIMEOUT,
            PlaybackException.ERROR_CODE_IO_UNSPECIFIED -> networkProblem(error, route)
            PlaybackException.ERROR_CODE_TIMEOUT ->
                if (causes.any { it is StuckPlayerException }) {
                    NetworkProblem("playback_stalled", "播放进度长时间没有变化")
                } else {
                    NetworkProblem("playback", "播放失败（" + error.errorCodeName + "）")
                }
            else -> {
                if (causes.any { it is RouteFailure || it is javax.net.ssl.SSLException }) {
                    networkProblem(error, route)
                } else {
                    NetworkProblem("playback", "播放失败（" + error.errorCodeName + "）")
                }
            }
        }
    }
}
