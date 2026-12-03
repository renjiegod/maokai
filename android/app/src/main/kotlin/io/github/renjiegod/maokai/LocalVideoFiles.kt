package io.github.renjiegod.maokai

import android.Manifest
import android.app.Activity
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.ParcelFileDescriptor
import android.provider.OpenableColumns
import android.system.Os
import android.system.OsConstants
import android.view.WindowManager
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.IOException
import java.util.concurrent.Executors

/** Keeps the picker's read-only access and any open descriptors for a share. */
internal class LocalVideoFiles(private val activity: Activity, messenger: BinaryMessenger) {
    private val channel = MethodChannel(messenger, "maokai/local_video_files")
    private val io = Executors.newSingleThreadExecutor()
    // Accessed on the I/O thread only, so a descriptor cannot close during pread.
    private val sessions = mutableMapOf<String, Session>()
    private var nextFile = 0
    private var picker: Picker? = null
    private var mediaPermission: Selection? = null
    private var awakeSession: String? = null

    private class Session(
        var folder: VideoFolder? = null,
        val files: MutableMap<Int, ParcelFileDescriptor> = mutableMapOf(),
        val candidates: List<MediaFolderLocation> = emptyList(),
    )

    private data class Selection(
        val session: String,
        val extensions: Set<String>,
        val result: MethodChannel.Result,
    )

    private data class Picker(val selection: Selection, val folder: Boolean)

    init {
        channel.setMethodCallHandler { call, result ->
            val session = call.argument<String>("session")
            if (session == null) {
                result.error("arguments", "缺少共享会话。", null)
                return@setMethodCallHandler
            }
            val extensions = call.argument<List<String>>("extensions").orEmpty().toSet()
            when (call.method) {
                "pick", "pickFolder" -> pick(
                    Selection(session, extensions, result), folder = call.method == "pickFolder",
                )
                "mediaFolders" -> requestMediaFolders(Selection(session, extensions, result))
                "selectMediaFolder" -> onIo(result) {
                    val selected = sessions[session]?.candidates?.getOrNull(call.argument<Int>("id") ?: -1)
                        ?: throw IOException("Unknown media folder")
                    val folder = IndexedVideoFolder(activity.contentResolver, selected, extensions)
                    sessions[session] = Session(folder)
                    result.success(mapOf("name" to folder.name))
                }
                "listFolder" -> onIo(result) {
                    val folder = sessions[session]?.folder ?: throw IOException("Folder closed")
                    result.success(folder.children(call.argument<String>("key")).map { it.toMap() })
                }
                "openFolderFile" -> onIo(result) {
                    val share = sessions[session]?.takeIf { it.folder != null }
                        ?: throw IOException("Folder closed")
                    val uri = Uri.parse(call.argument<String>("key") ?: throw IOException("Missing file"))
                    val (length, descriptor) = openFile(uri) ?: throw IOException("File unavailable")
                    val id = ++nextFile
                    share.files[id] = descriptor
                    result.success(mapOf("id" to id, "length" to length))
                }
                "read" -> onIo(result) { read(session, call, result) }
                "closeFile" -> onIo(result) {
                    sessions[session]?.files?.remove(call.argument<Int>("id"))?.let(::close)
                    result.success(null)
                }
                "keepAwake" -> {
                    awakeSession = session
                    activity.window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                    result.success(null)
                }
                "close" -> {
                    releaseWakeFlag(session)
                    onIo(result) {
                        sessions.remove(session)?.files?.values?.forEach(::close)
                        result.success(null)
                    }
                }
                else -> result.notImplemented()
            }
        }
    }

    private fun onIo(result: MethodChannel.Result, block: () -> Unit) {
        io.execute {
            try {
                block()
            } catch (_: Exception) {
                result.error("read", "共享的文件或文件夹已不可用。", null)
            }
        }
    }

    private fun read(session: String, call: MethodCall, result: MethodChannel.Result) {
        val descriptor = sessions[session]?.files?.get(call.argument<Int>("id"))
            ?: throw IOException("File closed")
        val offset = call.argument<Number>("offset")?.toLong() ?: -1
        val count = call.argument<Int>("count") ?: 0
        if (offset < 0 || count !in 1..262144) throw IOException("Invalid read range")
        val bytes = ByteArray(count)
        val read = Os.pread(descriptor.fileDescriptor, bytes, 0, count, offset)
        result.success(if (read == count) bytes else bytes.copyOf(read))
    }

    private fun pick(selection: Selection, folder: Boolean) {
        if (picker != null) {
            selection.result.error("picker", "选择器已打开。", null)
            return
        }
        val intent = if (folder) Intent(Intent.ACTION_OPEN_DOCUMENT_TREE) else
            Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
                addCategory(Intent.CATEGORY_OPENABLE)
                type = "video/*"
                putExtra(Intent.EXTRA_ALLOW_MULTIPLE, true)
            }
        intent.addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
        if (folder) {
            val handler = intent.resolveActivity(activity.packageManager)
            if (handler == null || handler.packageName.endsWith(".frameworkpackagestubs")) {
                selection.result.error("no_folder_picker", "这台设备没有系统文件夹选择器。", null)
                return
            }
        }
        picker = Picker(selection, folder)
        try {
            activity.startActivityForResult(intent, PICK_VIDEOS)
        } catch (_: Exception) {
            picker = null
            selection.result.error(
                if (folder) "no_folder_picker" else "picker", "无法打开系统选择器。", null,
            )
        }
    }

    fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?): Boolean {
        if (requestCode != PICK_VIDEOS) return false
        val current = picker ?: return true
        picker = null
        val selection = current.selection
        if (resultCode != Activity.RESULT_OK || data == null) {
            selection.result.success(null)
            return true
        }
        onIo(selection.result) {
            if (current.folder) {
                val tree = data.data ?: throw IOException("Missing folder")
                val folder = DocumentVideoFolder(activity.contentResolver, tree, selection.extensions)
                sessions[selection.session] = Session(folder)
                selection.result.success(mapOf("name" to folder.name))
            } else {
                val uris = buildSet {
                    data.data?.let(::add)
                    data.clipData?.let { clip ->
                        for (i in 0 until clip.itemCount) clip.getItemAt(i).uri?.let(::add)
                    }
                }
                val session = Session()
                val metadata = uris.mapNotNull { uri ->
                    val name = documentName(uri) ?: return@mapNotNull null
                    if (name.substringAfterLast('.', "").lowercase() !in selection.extensions) return@mapNotNull null
                    val (length, descriptor) = openFile(uri) ?: return@mapNotNull null
                    val id = ++nextFile
                    session.files[id] = descriptor
                    mapOf("id" to id, "name" to name, "length" to length)
                }
                sessions[selection.session] = session
                selection.result.success(metadata)
            }
        }
        return true
    }

    private val mediaPermissionName: String
        get() = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) Manifest.permission.READ_MEDIA_VIDEO
            else Manifest.permission.READ_EXTERNAL_STORAGE

    private fun requestMediaFolders(selection: Selection) {
        if (activity.checkSelfPermission(mediaPermissionName) == PackageManager.PERMISSION_GRANTED) {
            listMediaFolders(selection)
        } else if (mediaPermission == null) {
            mediaPermission = selection
            activity.requestPermissions(arrayOf(mediaPermissionName), READ_MEDIA_FOLDERS)
        } else {
            selection.result.error("permission", "视频访问授权正在进行。", null)
        }
    }

    fun onRequestPermissionsResult(requestCode: Int, grantResults: IntArray): Boolean {
        if (requestCode != READ_MEDIA_FOLDERS) return false
        val selection = mediaPermission ?: return true
        mediaPermission = null
        if (grantResults.firstOrNull() == PackageManager.PERMISSION_GRANTED) {
            listMediaFolders(selection)
        } else {
            selection.result.error("permission", "允许读取本机视频后才能选择要分享的文件夹。", null)
        }
        return true
    }

    private fun listMediaFolders(selection: Selection) = onIo(selection.result) {
        val candidates = IndexedVideoFolder.choices(activity.contentResolver, selection.extensions)
        sessions[selection.session] = Session(candidates = candidates)
        selection.result.success(candidates.mapIndexed { id, folder ->
            mapOf("id" to id, "path" to folder.label)
        })
    }

    private fun documentName(uri: Uri): String? = try {
        activity.contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)
            ?.use { cursor -> if (cursor.moveToFirst()) cursor.getString(0) else null }
    } catch (_: Exception) {
        null
    }

    private fun openFile(uri: Uri): Pair<Long, ParcelFileDescriptor>? {
        var descriptor: ParcelFileDescriptor? = null
        try {
            descriptor = activity.contentResolver.openFileDescriptor(uri, "r") ?: return null
            val stat = Os.fstat(descriptor.fileDescriptor)
            if (!OsConstants.S_ISREG(stat.st_mode) || stat.st_size <= 0 ||
                Os.pread(descriptor.fileDescriptor, ByteArray(1), 0, 1, 0) != 1
            ) {
                return null
            }
            return Pair(stat.st_size, descriptor).also { descriptor = null }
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
        picker?.selection?.result?.success(null)
        picker = null
        mediaPermission?.result?.success(null)
        mediaPermission = null
        releaseWakeFlag(awakeSession)
        io.execute {
            sessions.values.forEach { session -> session.files.values.forEach(::close) }
            sessions.clear()
        }
        io.shutdown()
    }

    private companion object {
        const val PICK_VIDEOS = 6514
        const val READ_MEDIA_FOLDERS = 6515
    }
}
