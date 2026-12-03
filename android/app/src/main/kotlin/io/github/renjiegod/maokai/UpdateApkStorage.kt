package io.github.renjiegod.maokai

import android.Manifest
import android.app.Activity
import android.content.ActivityNotFoundException
import android.content.ContentResolver
import android.content.ContentValues
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.provider.DocumentsContract
import android.provider.MediaStore
import android.provider.OpenableColumns
import androidx.annotation.RequiresApi
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.nio.file.Files
import java.util.concurrent.Executors

/** Publishes a verified update APK to a location a file manager can open. */
@Suppress("DEPRECATION")
internal class UpdateApkStorage(private val activity: Activity) {
    private val resolver = activity.contentResolver
    private val io = Executors.newSingleThreadExecutor()
    // The pending picker or permission request is owned by the UI thread.
    private var waiting: Save? = null

    private data class Save(val apk: File, val name: String, val result: MethodChannel.Result)

    fun save(apk: File, name: String, result: MethodChannel.Result) = activity.runOnUiThread {
        if (io.isShutdown || activity.isFinishing || activity.isDestroyed) {
            result.success(null)
            return@runOnUiThread
        }
        if (waiting != null) {
            result.error("update_save_busy", "正在选择安装包的保存位置。", null)
            return@runOnUiThread
        }
        val save = Save(apk, name, result)
        waiting = save
        val intent = Intent(Intent.ACTION_CREATE_DOCUMENT).apply {
            addCategory(Intent.CATEGORY_OPENABLE)
            type = APK_TYPE
            putExtra(Intent.EXTRA_TITLE, name)
            putExtra(Intent.EXTRA_LOCAL_ONLY, true)
        }
        val handler = intent.resolveActivity(activity.packageManager)
        if (handler != null && !handler.packageName.endsWith(".frameworkpackagestubs")) {
            try {
                activity.startActivityForResult(intent, PICK_UPDATE_APK)
                return@runOnUiThread
            } catch (_: ActivityNotFoundException) {
                // A TV can advertise a picker that it cannot open.
            } catch (_: SecurityException) {
                // Use the shared downloads directory if it is inaccessible.
            }
        }
        if (Build.VERSION.SDK_INT <= 28 &&
            activity.checkSelfPermission(Manifest.permission.WRITE_EXTERNAL_STORAGE) != PackageManager.PERMISSION_GRANTED
        ) {
            try {
                activity.requestPermissions(arrayOf(Manifest.permission.WRITE_EXTERNAL_STORAGE), WRITE_UPDATE_APK)
            } catch (_: RuntimeException) {
                storageDenied(save)
            }
        } else {
            write(save) { writeDownloads(save) }
        }
    }

    fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?): Boolean {
        if (requestCode != PICK_UPDATE_APK) return false
        val save = waiting ?: return true
        val uri = data?.data
        if (resultCode != Activity.RESULT_OK || uri == null) {
            waiting = null
            save.result.success(null)
        } else {
            write(save) { writeDocument(save, uri) }
        }
        return true
    }

    fun onRequestPermissionsResult(requestCode: Int, grantResults: IntArray): Boolean {
        if (requestCode != WRITE_UPDATE_APK) return false
        val save = waiting ?: return true
        if (grantResults.firstOrNull() == PackageManager.PERMISSION_GRANTED) {
            write(save) { writeDownloads(save) }
        } else {
            storageDenied(save)
        }
        return true
    }

    private fun storageDenied(save: Save) {
        waiting = null
        save.result.error("update_save_permission", "请允许 Maokai 写入存储后再保存 APK。", null)
    }

    private fun write(save: Save, destination: () -> String) {
        waiting = null
        io.execute {
            val location = try {
                destination()
            } catch (_: Exception) {
                save.result.error("update_save", "无法保存 APK。请检查保存位置和可用空间后重试。", null)
                return@execute
            }
            save.result.success(location)
        }
    }

    private fun writeDocument(save: Save, uri: Uri): String {
        require(uri.scheme == ContentResolver.SCHEME_CONTENT)
        try {
            copyToUri(save.apk, uri)
        } catch (error: Exception) {
            runCatching { DocumentsContract.deleteDocument(resolver, uri) }
            throw error
        }
        return displayName(uri) ?: save.name
    }

    private fun writeDownloads(save: Save): String =
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) writeMediaStore(save) else writeLegacyDownloads(save)

    @RequiresApi(Build.VERSION_CODES.Q)
    private fun writeMediaStore(save: Save): String {
        val collection = MediaStore.Downloads.getContentUri(MediaStore.VOLUME_EXTERNAL_PRIMARY)
        val values = ContentValues().apply {
            put(MediaStore.MediaColumns.DISPLAY_NAME, save.name)
            put(MediaStore.MediaColumns.MIME_TYPE, APK_TYPE)
            put(MediaStore.MediaColumns.RELATIVE_PATH, "$DOWNLOAD_FOLDER/")
            put(MediaStore.MediaColumns.IS_PENDING, 1)
        }
        val uri = checkNotNull(resolver.insert(collection, values))
        try {
            copyToUri(save.apk, uri)
            val published = ContentValues().apply { put(MediaStore.MediaColumns.IS_PENDING, 0) }
            check(resolver.update(uri, published, null, null) == 1)
        } catch (error: Exception) {
            runCatching { resolver.delete(uri, null, null) }
            throw error
        }
        return "$DOWNLOAD_FOLDER/${displayName(uri) ?: save.name}"
    }

    private fun writeLegacyDownloads(save: Save): String {
        val directory = File(Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_DOWNLOADS), "Maokai")
        check(directory.isDirectory || directory.mkdirs())
        val staged = File.createTempFile(".maokai-", ".part", directory)
        try {
            save.apk.copyTo(staged, overwrite = true)
            var file = File(directory, save.name)
            var index = 1
            while (file.exists()) {
                file = File(directory, "${save.name.removeSuffix(".apk")} (${index++}).apk")
            }
            Files.move(staged.toPath(), file.toPath())
            return "$DOWNLOAD_FOLDER/${file.name}"
        } finally {
            staged.delete()
        }
    }

    private fun copyToUri(apk: File, uri: Uri) {
        apk.inputStream().use { input ->
            checkNotNull(resolver.openOutputStream(uri)).use { output -> input.copyTo(output) }
        }
    }

    private fun displayName(uri: Uri): String? = try {
        resolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)
            ?.use { cursor -> if (cursor.moveToFirst()) cursor.getString(0) else null }
    } catch (_: Exception) {
        null
    }

    fun dispose() {
        waiting?.result?.success(null)
        waiting = null
        io.shutdown()
    }

    private companion object {
        const val PICK_UPDATE_APK = 6516
        const val WRITE_UPDATE_APK = 6517
        const val APK_TYPE = "application/vnd.android.package-archive"
        val DOWNLOAD_FOLDER = "${Environment.DIRECTORY_DOWNLOADS}/Maokai"
    }
}
