package io.github.renjiegod.maokai

import android.appwidget.AppWidgetManager
import android.content.Context
import android.content.Intent
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File

/**
 * Connects Flutter to the home-screen widgets of the phone build. Flutter writes
 * the snapshot they draw into [snapshotDirectory] and asks them to redraw; taps
 * on a title come back through [handleIntent]. The TV build ships no widget, so
 * there the bridge finds nothing to redraw.
 */
class HomeWidgetBridge(
    private val context: Context,
    messenger: BinaryMessenger,
) : MethodChannel.MethodCallHandler {
    private val channel = MethodChannel(messenger, CHANNEL)
    private var pending: Map<String, String>? = null

    init {
        channel.setMethodCallHandler(this)
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "directory" -> result.success(snapshotDirectory(context).absolutePath)
            "refresh" -> {
                refresh()
                result.success(null)
            }
            "takeLaunch" -> {
                result.success(pending)
                pending = null
            }
            else -> result.notImplemented()
        }
    }

    /** Remembers the title a widget tap asked for and tells Flutter. */
    fun handleIntent(intent: Intent?) {
        if (intent == null || intent.flags and Intent.FLAG_ACTIVITY_LAUNCHED_FROM_HISTORY != 0) return
        val account = intent.getStringExtra(EXTRA_ACCOUNT_KEY) ?: return
        val item = intent.getStringExtra(EXTRA_ITEM_ID) ?: return
        pending = buildMap {
            put("accountKey", account)
            put("itemId", item)
            intent.getStringExtra(EXTRA_ITEM_TYPE)?.let { put("type", it) }
            intent.getStringExtra(EXTRA_ITEM_TITLE)?.let { put("title", it) }
        }
        for (extra in listOf(EXTRA_ACCOUNT_KEY, EXTRA_ITEM_ID, EXTRA_ITEM_TYPE, EXTRA_ITEM_TITLE)) {
            intent.removeExtra(extra)
        }
        channel.invokeMethod("linkAvailable", null)
    }

    private fun refresh() {
        val manager = AppWidgetManager.getInstance(context) ?: return
        for (info in manager.getInstalledProvidersForPackage(context.packageName, null)) {
            val ids = manager.getAppWidgetIds(info.provider)
            if (ids.isEmpty()) continue
            context.sendBroadcast(
                Intent(AppWidgetManager.ACTION_APPWIDGET_UPDATE)
                    .setComponent(info.provider)
                    .putExtra(AppWidgetManager.EXTRA_APPWIDGET_IDS, ids),
            )
        }
    }

    fun dispose() {
        channel.setMethodCallHandler(null)
    }

    companion object {
        const val CHANNEL = "maokai/home_widget"
        const val EXTRA_ACCOUNT_KEY = "io.github.renjiegod.maokai.widget.ACCOUNT_KEY"
        const val EXTRA_ITEM_ID = "io.github.renjiegod.maokai.widget.ITEM_ID"
        const val EXTRA_ITEM_TYPE = "io.github.renjiegod.maokai.widget.ITEM_TYPE"
        const val EXTRA_ITEM_TITLE = "io.github.renjiegod.maokai.widget.ITEM_TITLE"
        const val SNAPSHOT_FILE = "snapshot.json"

        /** Where Flutter writes the snapshot and posters the widget draws. */
        fun snapshotDirectory(context: Context) = File(context.filesDir, "continue_watching")
    }
}
