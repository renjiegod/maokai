package io.github.renjiegod.maokai

import android.app.Activity
import android.content.Intent
import android.net.Uri
import android.os.ParcelFileDescriptor
import android.provider.OpenableColumns
import android.system.Os
import android.system.OsConstants
import android.view.WindowManager
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.io.IOException
import java.util.concurrent.Executors

/** Keeps the document picker's read-only descriptors for one sharing session. */
internal class LocalVideoFiles(private val activity: Activity, messenger: BinaryMessenger) {
    private val channel = MethodChannel(messenger, "maokai/local_video_files")
    private val io = Executors.newSingleThreadExecutor()
    // Accessed on the I/O thread only, so a descriptor cannot close during pread.
    private val sessions = mutableMapOf<String, List<ParcelFileDescriptor>>()
    private var picker: Picker? = null
    private var awakeSession: String? = null

    private data class Picker(
        val session: String,
        val extensions: Set<String>,
        val result: MethodChannel.Result,
    )

    init {
        channel.setMethodCallHandler { call, result ->
            val session = call.argument<String>("session")
            if (session == null) {
                result.error("arguments", "缺少共享会话。", null)
                return@setMethodCallHandler
            }
            when (call.method) {
                "pick" -> pick(session, call.argument<List<String>>("extensions").orEmpty().toSet(), result)
                "read" -> {
                    val id = call.argument<Int>("id") ?: -1
                    val offset = call.argument<Number>("offset")?.toLong() ?: -1
                    val count = call.argument<Int>("count") ?: 0
                    io.execute {
                        val descriptor = sessions[session]?.getOrNull(id)
                        if (descriptor == null || offset < 0 || count !in 1..262144) {
                            result.error("read", "共享视频已不可用。", null)
                        } else {
                            try {
                                val bytes = ByteArray(count)
                                val read = Os.pread(descriptor.fileDescriptor, bytes, 0, count, offset)
                                result.success(if (read == count) bytes else bytes.copyOf(read))
                            } catch (_: Exception) {
                                result.error("read", "无法读取共享视频。", null)
                            }
                        }
                    }
                }
                "keepAwake" -> {
                    awakeSession = session
                    activity.window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                    result.success(null)
                }
                "close" -> {
                    releaseWakeFlag(session)
                    io.execute {
                        sessions.remove(session)?.forEach(::close)
                        result.success(null)
                    }
                }
                else -> result.notImplemented()
            }
        }
    }

    private fun pick(session: String, extensions: Set<String>, result: MethodChannel.Result) {
        if (picker != null) {
            result.error("picker", "视频选择器已打开。", null)
            return
        }
        picker = Picker(session, extensions, result)
        val intent = Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
            addCategory(Intent.CATEGORY_OPENABLE)
            type = "video/*"
            putExtra(Intent.EXTRA_ALLOW_MULTIPLE, true)
            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
        }
        try {
            activity.startActivityForResult(intent, PICK_VIDEOS)
        } catch (_: Exception) {
            picker = null
            result.error("picker", "无法打开系统视频选择器。", null)
        }
    }

    fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?): Boolean {
        if (requestCode != PICK_VIDEOS) return false
        val selection = picker ?: return true
        picker = null
        if (resultCode != Activity.RESULT_OK || data == null) {
            selection.result.success(null)
            return true
        }
        val uris = buildSet {
            data.data?.let(::add)
            data.clipData?.let { clip ->
                for (i in 0 until clip.itemCount) clip.getItemAt(i).uri?.let(::add)
            }
        }
        io.execute {
            val files = mutableListOf<ParcelFileDescriptor>()
            val metadata = uris.mapNotNull { uri ->
                openVideo(uri, selection.extensions)?.let { (name, length, descriptor) ->
                    val id = files.size
                    files.add(descriptor)
                    mapOf("id" to id, "name" to name, "length" to length)
                }
            }
            sessions[selection.session] = files
            selection.result.success(metadata)
        }
        return true
    }

    private fun openVideo(
        uri: Uri,
        extensions: Set<String>,
    ): Triple<String, Long, ParcelFileDescriptor>? {
        val resolver = activity.contentResolver
        var descriptor: ParcelFileDescriptor? = null
        try {
            val name = resolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)
                ?.use { cursor -> if (cursor.moveToFirst()) cursor.getString(0) else null }
                ?: return null
            if (name.substringAfterLast('.', "").lowercase() !in extensions) return null
            descriptor = resolver.openFileDescriptor(uri, "r") ?: return null
            val stat = Os.fstat(descriptor.fileDescriptor)
            if (!OsConstants.S_ISREG(stat.st_mode) || stat.st_size <= 0 ||
                Os.pread(descriptor.fileDescriptor, ByteArray(1), 0, 1, 0) != 1
            ) {
                return null
            }
            return Triple(name, stat.st_size, descriptor).also { descriptor = null }
        } catch (_: Exception) {
            // A provider can revoke access or supply a document that cannot seek.
            return null
        } finally {
            descriptor?.let(::close)
        }
    }

    private fun close(descriptor: ParcelFileDescriptor) {
        try {
            descriptor.close()
        } catch (_: IOException) {
            // The provider may already have closed the descriptor.
        }
    }

    private fun releaseWakeFlag(session: String?) {
        if (session == null || awakeSession != session) return
        activity.window.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        awakeSession = null
    }

    fun dispose() {
        channel.setMethodCallHandler(null)
        picker?.result?.success(null)
        picker = null
        releaseWakeFlag(awakeSession)
        io.execute {
            sessions.values.flatten().forEach(::close)
            sessions.clear()
        }
        io.shutdown()
    }

    private companion object {
        const val PICK_VIDEOS = 6514
    }
}
