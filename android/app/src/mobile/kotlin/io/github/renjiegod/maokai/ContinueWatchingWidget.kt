package io.github.renjiegod.maokai

import android.app.PendingIntent
import android.appwidget.AppWidgetManager
import android.appwidget.AppWidgetProvider
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.view.View
import android.widget.RemoteViews
import org.json.JSONObject
import java.io.File
import java.util.concurrent.Executors

/**
 * The "继续观看" home-screen widget of the phone build. It draws only the
 * snapshot Flutter writes when the home page loads its continue-watching row and
 * never reaches the server. A snapshot it cannot read leaves the last drawing in
 * place; no snapshot at all shows the empty state. While the app lock is on, the
 * snapshot only says so, and the widget shows "Maokai" and that the lock is on.
 */
class ContinueWatchingWidget : AppWidgetProvider() {
    override fun onUpdate(context: Context, manager: AppWidgetManager, ids: IntArray) {
        val pending = goAsync()
        val app = context.applicationContext
        worker.execute {
            try {
                render(app, manager, ids)
            } finally {
                pending.finish()
            }
        }
    }

    private class Entry(
        val id: String,
        val type: String,
        val title: String,
        val subtitle: String?,
        val progress: Double,
        val poster: File?,
    )

    private class Snapshot(
        val accountKey: String,
        val serverName: String,
        val entries: List<Entry>,
        val locked: Boolean = false,
    )

    private class Slot(val card: Int, val poster: Int, val title: Int, val subtitle: Int, val progress: Int)

    private fun render(context: Context, manager: AppWidgetManager, ids: IntArray) {
        val snapshot = try {
            readSnapshot(context)
        } catch (error: Exception) {
            // Keep what the widget already shows.
            return
        }
        for (id in ids) manager.updateAppWidget(id, views(context, id, snapshot))
    }

    private fun readSnapshot(context: Context): Snapshot? {
        val directory = HomeWidgetBridge.snapshotDirectory(context)
        val file = File(directory, HomeWidgetBridge.SNAPSHOT_FILE)
        if (!file.isFile) return null
        val json = JSONObject(file.readText())
        if (json.optBoolean("locked")) return Snapshot("", "", emptyList(), locked = true)
        val items = json.getJSONArray("items")
        val entries = (0 until minOf(items.length(), SLOTS.size)).map { index ->
            val item = items.getJSONObject(index)
            val poster = item.optString("poster").takeIf { it.isNotEmpty() && File(it).name == it }
            Entry(
                id = item.getString("id"),
                type = item.optString("type"),
                title = item.getString("title"),
                subtitle = item.optString("subtitle").takeIf { it.isNotEmpty() },
                progress = item.optDouble("progress", 0.0),
                poster = poster?.let { File(directory, it) },
            )
        }
        return Snapshot(json.getString("accountKey"), json.optString("serverName"), entries)
    }

    private fun views(context: Context, widgetId: Int, snapshot: Snapshot?): RemoteViews {
        val views = RemoteViews(context.packageName, R.layout.continue_watching_widget)
        val openApp = openApp(context, widgetId)
        views.setOnClickPendingIntent(R.id.widget_header, openApp)
        val locked = snapshot?.locked == true
        // Launchers may reuse the views drawn before, so the title is always set.
        views.setTextViewText(
            R.id.widget_title,
            context.getString(if (locked) R.string.app_name else R.string.widget_title),
        )
        val server = snapshot?.serverName.orEmpty()
        views.setTextViewText(R.id.widget_server, server)
        views.setViewVisibility(R.id.widget_server, if (server.isEmpty()) View.GONE else View.VISIBLE)
        val entries = snapshot?.entries.orEmpty()
        if (snapshot == null || entries.isEmpty()) {
            views.setViewVisibility(R.id.widget_items, View.GONE)
            views.setViewVisibility(R.id.widget_empty, View.VISIBLE)
            val message = when {
                snapshot == null -> R.string.widget_empty_signed_out
                locked -> R.string.widget_locked
                else -> R.string.widget_empty
            }
            views.setTextViewText(R.id.widget_empty, context.getString(message))
            views.setOnClickPendingIntent(R.id.widget_empty, openApp)
            if (locked) forgetEntries(views)
            return views
        }
        views.setViewVisibility(R.id.widget_items, View.VISIBLE)
        views.setViewVisibility(R.id.widget_empty, View.GONE)
        for ((index, slot) in SLOTS.withIndex()) {
            val entry = entries.getOrNull(index)
            if (entry == null) {
                // Invisible rather than gone, so the remaining cards keep their width.
                views.setViewVisibility(slot.card, View.INVISIBLE)
                continue
            }
            views.setViewVisibility(slot.card, View.VISIBLE)
            views.setTextViewText(slot.title, entry.title)
            views.setTextViewText(slot.subtitle, entry.subtitle.orEmpty())
            views.setViewVisibility(slot.subtitle, if (entry.subtitle == null) View.GONE else View.VISIBLE)
            views.setProgressBar(slot.progress, PROGRESS_MAX, (entry.progress * PROGRESS_MAX).toInt().coerceIn(0, PROGRESS_MAX), false)
            val poster = entry.poster?.let(::decodePoster)
            if (poster != null) {
                views.setImageViewBitmap(slot.poster, poster)
            } else {
                views.setImageViewResource(slot.poster, R.drawable.widget_poster_placeholder)
            }
            views.setContentDescription(slot.card, listOfNotNull(entry.title, entry.subtitle).joinToString("，"))
            views.setOnClickPendingIntent(slot.card, openItem(context, widgetId, index, snapshot.accountKey, entry))
        }
        return views
    }

    /** Drops the titles and posters drawn before, which the hidden cards would keep. */
    private fun forgetEntries(views: RemoteViews) {
        for (slot in SLOTS) {
            views.setViewVisibility(slot.card, View.INVISIBLE)
            views.setTextViewText(slot.title, "")
            views.setTextViewText(slot.subtitle, "")
            views.setContentDescription(slot.card, null)
            views.setImageViewResource(slot.poster, R.drawable.widget_poster_placeholder)
        }
    }

    /** Decodes a poster at about the size the widget shows it. */
    private fun decodePoster(file: File): Bitmap? {
        if (!file.isFile) return null
        val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeFile(file.path, bounds)
        if (bounds.outWidth <= 0 || bounds.outHeight <= 0) return null
        var sample = 1
        while (bounds.outWidth / (sample * 2) >= MAX_POSTER_WIDTH) sample *= 2
        return BitmapFactory.decodeFile(file.path, BitmapFactory.Options().apply { inSampleSize = sample })
    }

    private fun launchComponent(context: Context): ComponentName? =
        context.packageManager.getLaunchIntentForPackage(context.packageName)?.component

    private fun openApp(context: Context, widgetId: Int): PendingIntent? {
        val component = launchComponent(context) ?: return null
        val intent = Intent(Intent.ACTION_MAIN)
            .addCategory(Intent.CATEGORY_LAUNCHER)
            .setComponent(component)
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        return PendingIntent.getActivity(
            context,
            widgetId * REQUESTS_PER_WIDGET + SLOTS.size,
            intent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
    }

    private fun openItem(context: Context, widgetId: Int, slot: Int, accountKey: String, entry: Entry): PendingIntent? {
        val component = launchComponent(context) ?: return null
        val intent = Intent(ACTION_OPEN_ITEM)
            .setComponent(component)
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP)
            .putExtra(HomeWidgetBridge.EXTRA_ACCOUNT_KEY, accountKey)
            .putExtra(HomeWidgetBridge.EXTRA_ITEM_ID, entry.id)
            .putExtra(HomeWidgetBridge.EXTRA_ITEM_TYPE, entry.type)
            .putExtra(HomeWidgetBridge.EXTRA_ITEM_TITLE, entry.title)
        return PendingIntent.getActivity(
            context,
            widgetId * REQUESTS_PER_WIDGET + slot,
            intent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
    }

    companion object {
        private const val ACTION_OPEN_ITEM = "io.github.renjiegod.maokai.action.OPEN_WIDGET_ITEM"
        private const val PROGRESS_MAX = 1000
        private const val MAX_POSTER_WIDTH = 240
        private const val REQUESTS_PER_WIDGET = 8
        private val worker = Executors.newSingleThreadExecutor()
        private val SLOTS = listOf(
            Slot(R.id.widget_item_0, R.id.widget_item_0_poster, R.id.widget_item_0_title, R.id.widget_item_0_subtitle, R.id.widget_item_0_progress),
            Slot(R.id.widget_item_1, R.id.widget_item_1_poster, R.id.widget_item_1_title, R.id.widget_item_1_subtitle, R.id.widget_item_1_progress),
            Slot(R.id.widget_item_2, R.id.widget_item_2_poster, R.id.widget_item_2_title, R.id.widget_item_2_subtitle, R.id.widget_item_2_progress),
        )
    }
}
