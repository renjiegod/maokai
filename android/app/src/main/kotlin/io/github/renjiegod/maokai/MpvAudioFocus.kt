package io.github.renjiegod.maokai

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.media.AudioAttributes
import android.media.AudioFocusRequest
import android.media.AudioManager
import android.os.Handler
import android.os.Looper
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

/**
 * Audio focus and headphone unplugging for the mpv kernel, which plays through libmpv's own
 * AudioTrack. ExoPlayer handles both itself (see [PlayerBridge]). Flutter decides what a change
 * means for playback; this class only talks to AudioManager and reports what happens.
 *
 * Several players may hold focus at once while one page replaces another, so Android keeps it
 * until the last owner lets go.
 */
internal class MpvAudioFocus(context: Context, messenger: BinaryMessenger) :
    MethodChannel.MethodCallHandler, EventChannel.StreamHandler {
    private val app = context.applicationContext
    private val audio = app.getSystemService(AudioManager::class.java)
    private val commands = MethodChannel(messenger, "maokai/audio_focus")
    private val events = EventChannel(messenger, "maokai/audio_focus/events")
    private val main = Handler(Looper.getMainLooper())
    private val owners = mutableSetOf<String>()
    private var sink: EventChannel.EventSink? = null
    private var listening = false

    // Media usage and movie content, like ExoPlayer. Android lowers the volume under
    // notifications by itself; a delayed grant means a call holds the audio until it ends.
    private val request = AudioFocusRequest.Builder(AudioManager.AUDIOFOCUS_GAIN)
        .setAudioAttributes(
            AudioAttributes.Builder()
                .setUsage(AudioAttributes.USAGE_MEDIA)
                .setContentType(AudioAttributes.CONTENT_TYPE_MOVIE)
                .build(),
        )
        .setAcceptsDelayedFocusGain(true)
        .setWillPauseWhenDucked(false)
        .setOnAudioFocusChangeListener({ change -> onFocusChange(change) }, main)
        .build()

    private val noisy = object : BroadcastReceiver() {
        override fun onReceive(context: Context, intent: Intent) {
            if (intent.action == AudioManager.ACTION_AUDIO_BECOMING_NOISY && owners.isNotEmpty()) emit("noisy")
        }
    }

    init {
        commands.setMethodCallHandler(this)
        events.setStreamHandler(this)
    }

    override fun onListen(arguments: Any?, eventSink: EventChannel.EventSink) {
        sink = eventSink
    }

    override fun onCancel(arguments: Any?) {
        sink = null
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        val owner = call.argument<String>("owner")
        if (owner == null) {
            result.error("invalid_audio_focus_request", "音频焦点参数无效", null)
            return
        }
        when (call.method) {
            "request" -> result.success(request(owner))
            "abandon" -> {
                release(owner)
                result.success(null)
            }
            else -> result.notImplemented()
        }
    }

    private fun request(owner: String): String {
        val grant = audioFocusGrant(audio.requestAudioFocus(request))
        if (grant == "denied") {
            release(owner)
        } else {
            owners += owner
            listen(true)
        }
        return grant
    }

    private fun release(owner: String) {
        if (!owners.remove(owner) || owners.isNotEmpty()) return
        audio.abandonAudioFocusRequest(request)
        listen(false)
    }

    private fun releaseAll() {
        if (owners.isEmpty()) return
        owners.clear()
        audio.abandonAudioFocusRequest(request)
        listen(false)
    }

    private fun onFocusChange(change: Int) {
        val event = audioFocusEvent(change) ?: return
        if (owners.isEmpty()) return
        emit(event)
        // Another app plays now; Android sends nothing more until focus is requested again.
        if (change == AudioManager.AUDIOFOCUS_LOSS) releaseAll()
    }

    /** Headphones that come unplugged also count while the app is in the background. */
    private fun listen(enabled: Boolean) {
        if (enabled == listening) return
        listening = enabled
        if (enabled) {
            app.registerReceiver(noisy, IntentFilter(AudioManager.ACTION_AUDIO_BECOMING_NOISY))
        } else {
            app.unregisterReceiver(noisy)
        }
    }

    private fun emit(event: String) {
        sink?.success(event)
    }

    /** The app left the screen: mpv pauses, as ExoPlayer does in MainActivity.onStop. */
    fun pauseInBackground() {
        if (owners.isNotEmpty()) emit("background")
    }

    fun dispose() {
        commands.setMethodCallHandler(null)
        events.setStreamHandler(null)
        sink = null
        releaseAll()
    }
}

/** How Flutter names an answer from AudioManager.requestAudioFocus. */
internal fun audioFocusGrant(result: Int): String = when (result) {
    AudioManager.AUDIOFOCUS_REQUEST_GRANTED -> "granted"
    AudioManager.AUDIOFOCUS_REQUEST_DELAYED -> "delayed"
    else -> "denied"
}

/** How Flutter names an audio focus change; null for changes a player ignores. */
internal fun audioFocusEvent(change: Int): String? = when (change) {
    AudioManager.AUDIOFOCUS_GAIN -> "gain"
    AudioManager.AUDIOFOCUS_LOSS -> "loss"
    AudioManager.AUDIOFOCUS_LOSS_TRANSIENT -> "transientLoss"
    AudioManager.AUDIOFOCUS_LOSS_TRANSIENT_CAN_DUCK -> "duck"
    else -> null
}
