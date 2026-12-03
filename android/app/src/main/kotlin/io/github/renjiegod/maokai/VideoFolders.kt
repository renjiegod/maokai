package io.github.renjiegod.maokai

import android.content.ContentResolver
import android.content.ContentUris
import android.net.Uri
import android.os.Build
import android.provider.DocumentsContract
import android.provider.DocumentsContract.Document
import android.provider.MediaStore
import android.provider.MediaStore.Video.Media

internal data class VideoFolderEntry(
    val key: String,
    val name: String,
    val directory: Boolean,
    val length: Long? = null,
) {
    fun toMap() = mapOf("key" to key, "name" to name, "directory" to directory, "length" to length)
}

internal interface VideoFolder {
    val name: String
    fun children(parent: String?): List<VideoFolderEntry>
}

internal class DocumentVideoFolder(
    private val resolver: ContentResolver,
    private val tree: Uri,
    private val extensions: Set<String>,
) : VideoFolder {
    private val root = DocumentsContract.getTreeDocumentId(tree)
    override val name: String = resolver.query(
        DocumentsContract.buildDocumentUriUsingTree(tree, root),
        arrayOf(Document.COLUMN_DISPLAY_NAME), null, null, null,
    )?.use { cursor -> if (cursor.moveToFirst()) cursor.getString(0) else null } ?: "视频文件夹"

    override fun children(parent: String?): List<VideoFolderEntry> {
        val uri = DocumentsContract.buildChildDocumentsUriUsingTree(tree, parent ?: root)
        val columns = arrayOf(
            Document.COLUMN_DOCUMENT_ID,
            Document.COLUMN_DISPLAY_NAME,
            Document.COLUMN_MIME_TYPE,
            Document.COLUMN_SIZE,
            Document.COLUMN_FLAGS,
        )
        return resolver.query(uri, columns, null, null, null)?.use { cursor ->
            buildList {
                while (cursor.moveToNext()) {
                    val id = cursor.getString(0) ?: continue
                    val name = cursor.getString(1) ?: continue
                    val directory = cursor.getString(2) == Document.MIME_TYPE_DIR
                    val virtual = cursor.getInt(4) and Document.FLAG_VIRTUAL_DOCUMENT != 0
                    if (!directory && (virtual || name.substringAfterLast('.', "").lowercase() !in extensions)) {
                        continue
                    }
                    val key = if (directory) id else
                        DocumentsContract.buildDocumentUriUsingTree(tree, id).toString()
                    val length = if (!cursor.isNull(3)) cursor.getLong(3).takeIf { it >= 0 } else null
                    add(VideoFolderEntry(key, name, directory, length))
                }
            }
        }?.sortedWith(compareBy(VideoFolderEntry::name, VideoFolderEntry::key))
            ?: throw IllegalStateException("Cannot query selected document folder")
    }
}

internal data class MediaFolderLocation(val volume: String, val path: String) {
    val name get() = path.substringAfterLast('/')
    val label get() = if (volume == MediaStore.VOLUME_EXTERNAL_PRIMARY || volume.isEmpty()) path
        else "$volume / $path"
}

private data class IndexedVideo(
    val folder: MediaFolderLocation,
    val entry: VideoFolderEntry,
)

/** Some TV builds provide no usable system picker. Their indexed videos can
 * still be exposed by storage volume and directory using read-video access. */
internal class IndexedVideoFolder(
    private val resolver: ContentResolver,
    private val root: MediaFolderLocation,
    private val extensions: Set<String>,
) : VideoFolder {
    override val name get() = root.name

    override fun children(parent: String?): List<VideoFolderEntry> {
        val folder = parent ?: root.path
        val prefix = "$folder/"
        val subfolders = linkedMapOf<String, VideoFolderEntry>()
        val files = mutableListOf<VideoFolderEntry>()
        for (video in indexedVideos(resolver, extensions, root.volume)) {
            val path = video.folder.path
            if (path == folder) {
                files.add(video.entry)
            } else if (path.startsWith(prefix)) {
                val name = path.removePrefix(prefix).substringBefore('/')
                subfolders.putIfAbsent(name, VideoFolderEntry("$prefix$name", name, true))
            }
        }
        return (subfolders.values + files).sortedWith(compareBy(VideoFolderEntry::name, VideoFolderEntry::key))
    }

    companion object {
        fun choices(resolver: ContentResolver, extensions: Set<String>): List<MediaFolderLocation> =
            buildSet {
                for (video in indexedVideos(resolver, extensions)) {
                    var path = video.folder.path
                    while (path.isNotEmpty()) {
                        add(video.folder.copy(path = path))
                        path = path.substringBeforeLast('/', "")
                    }
                }
            }.sortedWith(compareBy({ it.volume }, { it.path.lowercase() }))
    }
}

@Suppress("DEPRECATION")
private fun indexedVideos(
    resolver: ContentResolver,
    extensions: Set<String>,
    volume: String? = null,
): List<IndexedVideo> {
    val modern = Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q
    val uri = if (modern) Media.getContentUri(volume ?: MediaStore.VOLUME_EXTERNAL)
        else Media.EXTERNAL_CONTENT_URI
    val columns = if (modern) {
        arrayOf(Media._ID, Media.DISPLAY_NAME, Media.SIZE, Media.RELATIVE_PATH, Media.VOLUME_NAME)
    } else {
        arrayOf(Media._ID, Media.DISPLAY_NAME, Media.SIZE, Media.DATA)
    }
    return resolver.query(uri, columns, null, null, null)?.use { cursor ->
        buildList {
            while (cursor.moveToNext()) {
                val name = cursor.getString(1) ?: continue
                if (name.substringAfterLast('.', "").lowercase() !in extensions) continue
                val location = cursor.getString(3) ?: continue
                val path = if (modern) location.trim('/') else location.substringBeforeLast('/', "")
                if (path.isEmpty()) continue
                val storage = if (modern) cursor.getString(4) ?: continue else ""
                val contentUri = ContentUris.withAppendedId(
                    if (modern) Media.getContentUri(storage) else uri,
                    cursor.getLong(0),
                )
                val length = if (!cursor.isNull(2)) cursor.getLong(2).takeIf { it >= 0 } else null
                add(IndexedVideo(
                    MediaFolderLocation(storage, path),
                    VideoFolderEntry(contentUri.toString(), name, false, length),
                ))
            }
        }
    } ?: emptyList()
}
