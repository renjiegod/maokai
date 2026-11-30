package io.github.renjiegod.maokai

import android.os.Handler
import android.os.Looper
import com.hierynomus.msdtyp.AccessMask
import com.hierynomus.mserref.NtStatus
import com.hierynomus.msfscc.FileAttributes
import com.hierynomus.mssmb2.SMB2CreateDisposition
import com.hierynomus.mssmb2.SMB2CreateOptions
import com.hierynomus.mssmb2.SMB2Dialect
import com.hierynomus.mssmb2.SMB2ShareAccess
import com.hierynomus.mssmb2.SMBApiException
import com.hierynomus.smbj.SMBClient
import com.hierynomus.smbj.SmbConfig
import com.hierynomus.smbj.auth.AuthenticationContext
import com.hierynomus.smbj.share.DiskShare
import com.hierynomus.smbj.share.File
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.BufferedInputStream
import java.io.BufferedOutputStream
import java.io.EOFException
import java.io.IOException
import java.io.InputStream
import java.io.OutputStream
import java.net.ConnectException
import java.net.InetAddress
import java.net.NoRouteToHostException
import java.net.ServerSocket
import java.net.Socket
import java.net.SocketTimeoutException
import java.net.UnknownHostException
import java.security.SecureRandom
import java.util.EnumSet
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicLong

/** Where and as whom to open an SMB share. */
internal data class SmbTarget(
    val host: String,
    val port: Int,
    val share: String,
    val domain: String,
    val username: String,
    val password: String,
    val guest: Boolean,
) {
    override fun toString() = "SmbTarget($host:$port/$share)"

    companion object {
        fun parse(call: MethodCall): SmbTarget {
            val host = call.argument<String>("host").orEmpty().trim()
            val share = call.argument<String>("share").orEmpty().trim().trim('/', '\\')
            val port = call.argument<Number>("port")?.toInt() ?: 445
            if (host.isEmpty() || share.isEmpty() || port !in 1..65535) throw SmbFailure("invalid")
            return SmbTarget(
                host = host,
                port = port,
                share = share,
                domain = call.argument<String>("domain").orEmpty(),
                username = call.argument<String>("username").orEmpty(),
                password = call.argument<String>("password").orEmpty(),
                guest = call.argument<Boolean>("guest") == true,
            )
        }
    }
}

internal class SmbFailure(val code: String, cause: Throwable? = null) : Exception(code, cause)

/** `/a/b` from Dart becomes `a\b` in the share. */
internal fun smbPath(path: String?): String =
    path.orEmpty().split('/', '\\').filter { it.isNotEmpty() && it != "." && it != ".." }.joinToString("\\")

/** The error code Dart turns into a message. */
internal fun smbFailureCode(error: Throwable): String {
    var cause: Throwable? = error
    while (cause != null) {
        when (cause) {
            is SmbFailure -> return cause.code
            is SMBApiException -> return when (cause.status) {
                NtStatus.STATUS_LOGON_FAILURE,
                NtStatus.STATUS_ACCOUNT_DISABLED,
                NtStatus.STATUS_PASSWORD_EXPIRED -> "auth"
                NtStatus.STATUS_ACCESS_DENIED -> "denied"
                NtStatus.STATUS_BAD_NETWORK_NAME -> "share"
                NtStatus.STATUS_OBJECT_NAME_NOT_FOUND,
                NtStatus.STATUS_OBJECT_PATH_NOT_FOUND,
                NtStatus.STATUS_NO_SUCH_FILE,
                NtStatus.STATUS_NOT_A_DIRECTORY,
                NtStatus.STATUS_OBJECT_NAME_INVALID -> "not_found"
                NtStatus.STATUS_NOT_SUPPORTED -> "protocol"
                else -> "failed"
            }
            is SocketTimeoutException -> return "timeout"
            is UnknownHostException, is ConnectException, is NoRouteToHostException -> return "network"
            // SMB1-only servers hang up on an SMB2 negotiation.
            is EOFException -> return "protocol"
        }
        cause = cause.cause
    }
    return if (error is IOException) "network" else "failed"
}

/** Whether a failure means the cached connection is gone and worth one reconnect. */
private fun isStale(error: Throwable): Boolean {
    var cause: Throwable? = error
    while (cause != null) {
        if (cause is SMBApiException) {
            return cause.status == NtStatus.STATUS_NETWORK_SESSION_EXPIRED ||
                cause.status == NtStatus.STATUS_USER_SESSION_DELETED ||
                cause.status == NtStatus.STATUS_NETWORK_NAME_DELETED
        }
        if (cause is IOException && cause !is SocketTimeoutException) return true
        cause = cause.cause
    }
    return error.javaClass.name.startsWith("com.hierynomus.") && error !is SmbFailure
}

/** One authenticated share per target, reconnected when the server dropped it. */
internal class SmbShares {
    private val client = SMBClient(
        SmbConfig.builder()
            .withDialects(
                SMB2Dialect.SMB_3_1_1,
                SMB2Dialect.SMB_3_0_2,
                SMB2Dialect.SMB_3_0,
                SMB2Dialect.SMB_2_1,
                SMB2Dialect.SMB_2_0_2,
            )
            .withTimeout(30, TimeUnit.SECONDS)
            .withSoTimeout(45, TimeUnit.SECONDS)
            .withDfsEnabled(false)
            .build(),
    )
    private val shares = HashMap<SmbTarget, DiskShare>()

    fun <T> use(target: SmbTarget, action: (DiskShare) -> T): T {
        var attempt = 0
        while (true) {
            val share = share(target)
            try {
                return action(share)
            } catch (error: Exception) {
                if (attempt++ > 0 || !isStale(error)) throw error
                drop(target)
            }
        }
    }

    @Synchronized
    fun share(target: SmbTarget): DiskShare {
        shares[target]?.let { cached ->
            if (cached.isConnected) return cached
            shares.remove(target)
        }
        val connection = client.connect(target.host, target.port)
        val session = if (target.guest) {
            try {
                connection.authenticate(AuthenticationContext.guest())
            } catch (error: SMBApiException) {
                connection.authenticate(AuthenticationContext.anonymous())
            }
        } else {
            connection.authenticate(
                AuthenticationContext(
                    target.username,
                    target.password.toCharArray(),
                    target.domain.ifEmpty { null },
                ),
            )
        }
        val share = session.connectShare(target.share) as? DiskShare ?: run {
            session.close()
            throw SmbFailure("share")
        }
        shares[target] = share
        return share
    }

    @Synchronized
    fun drop(target: SmbTarget) {
        val share = shares.remove(target) ?: return
        try {
            share.close()
        } catch (_: Exception) {
        }
    }

    @Synchronized
    fun close() {
        shares.keys.toList().forEach(::drop)
        try {
            client.close()
        } catch (_: Exception) {
        }
    }
}

internal fun openForReading(share: DiskShare, path: String): File = share.openFile(
    path,
    EnumSet.of(AccessMask.GENERIC_READ),
    EnumSet.of(FileAttributes.FILE_ATTRIBUTE_NORMAL),
    SMB2ShareAccess.ALL,
    SMB2CreateDisposition.FILE_OPEN,
    EnumSet.of(SMB2CreateOptions.FILE_NON_DIRECTORY_FILE),
)

/**
 * A loopback HTTP server that streams SMB files to ExoPlayer with byte
 * ranges. Each request opens the file, reads the range in chunks the server
 * accepts, and reconnects once if the share dropped mid-file. Writes have no
 * timeout so a paused player keeps its connection.
 */
internal class SmbStreamServer(private val shares: SmbShares, private val pool: ExecutorService) {
    private class Resource(val path: String, val name: String, @Volatile var size: Long? = null)
    private class Published(val target: SmbTarget, val media: Resource, val subtitles: List<Resource>)

    private val token = ByteArray(16).also(SecureRandom()::nextBytes).joinToString("") { "%02x".format(it) }
    private val published = ConcurrentHashMap<String, Published>()
    private val counter = AtomicLong()
    private var server: ServerSocket? = null

    @Synchronized
    fun publish(target: SmbTarget, path: String, name: String, size: Long, subtitles: List<Pair<String, String>>): Map<String, Any> {
        val socket = server ?: ServerSocket(0, 16, InetAddress.getByName("127.0.0.1")).also { opened ->
            server = opened
            pool.execute { accept(opened) }
        }
        val id = counter.incrementAndGet().toString()
        published[id] = Published(
            target,
            Resource(path, name, size),
            subtitles.map { (subtitlePath, subtitleName) -> Resource(subtitlePath, subtitleName) },
        )
        val base = "http://127.0.0.1:${socket.localPort}/$token/$id/media.${extension(name)}"
        return mapOf(
            "session" to id,
            "url" to base,
            "subtitles" to subtitles.mapIndexed { index, (_, subtitleName) -> "$base/$index/subtitle.${extension(subtitleName)}" },
        )
    }

    @Synchronized
    fun release(ids: List<String>) {
        ids.forEach { published.remove(it) }
        if (published.isEmpty()) stop()
    }

    @Synchronized
    fun stop() {
        published.clear()
        try {
            server?.close()
        } catch (_: IOException) {
        }
        server = null
    }

    private fun accept(socket: ServerSocket) {
        while (!socket.isClosed) {
            val client = try {
                socket.accept()
            } catch (_: IOException) {
                return
            }
            pool.execute { serve(client) }
        }
    }

    private fun serve(client: Socket) {
        client.use { socket ->
            socket.tcpNoDelay = true
            // Only the request has a deadline; responses wait for the player.
            socket.soTimeout = 30_000
            val input = BufferedInputStream(socket.getInputStream())
            val output = BufferedOutputStream(socket.getOutputStream(), 64 * 1024)
            try {
                val request = readHead(input) ?: return
                respond(request, output)
                output.flush()
            } catch (_: IOException) {
                // The player closed the connection, e.g. to seek.
            }
        }
    }

    private data class Request(val method: String, val path: String, val range: String?)

    private fun readHead(input: InputStream): Request? {
        val lines = ArrayList<String>()
        val line = StringBuilder()
        while (true) {
            val byte = input.read()
            if (byte < 0) return null
            if (byte == '\n'.code) {
                val text = line.toString().trimEnd('\r')
                line.setLength(0)
                if (text.isEmpty()) break
                lines.add(text)
                if (lines.size > 100) return null
            } else if (line.length < 8192) {
                line.append(byte.toChar())
            }
        }
        val parts = lines.firstOrNull()?.split(' ') ?: return null
        if (parts.size < 2) return null
        val range = lines.drop(1).firstOrNull { it.startsWith("range:", ignoreCase = true) }
            ?.substringAfter(':')?.trim()
        return Request(parts[0].uppercase(), parts[1].substringBefore('?'), range)
    }

    private fun respond(request: Request, output: OutputStream) {
        val segments = request.path.split('/').filter { it.isNotEmpty() }
        val entry = if (segments.size >= 3 && segments[0] == token) published[segments[1]] else null
        val resource = when {
            entry == null -> null
            segments.size == 3 -> entry.media
            segments.size == 5 -> segments[3].toIntOrNull()?.let { entry.subtitles.getOrNull(it) }
            else -> null
        }
        if (entry == null || resource == null) return status(output, 404, "Not Found")
        if (request.method != "GET" && request.method != "HEAD") return status(output, 405, "Method Not Allowed")
        val size = try {
            resource.size ?: shares.use(entry.target) { share ->
                share.getFileInformation(resource.path).standardInformation.endOfFile
            }.also { resource.size = it }
        } catch (error: Exception) {
            return failure(output, error)
        }
        val range = parseRange(request.range, size)
        if (range == null) {
            output.write(
                "HTTP/1.1 416 Range Not Satisfiable\r\nContent-Range: bytes */$size\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
                    .toByteArray(),
            )
            return
        }
        val (start, end, partial) = range
        val head = StringBuilder()
            .append(if (partial) "HTTP/1.1 206 Partial Content\r\n" else "HTTP/1.1 200 OK\r\n")
            .append("Content-Type: ").append(mimeType(resource.name)).append("\r\n")
            .append("Accept-Ranges: bytes\r\n")
            .append("Content-Length: ").append(if (size == 0L) 0 else end - start + 1).append("\r\n")
            .apply { if (partial) append("Content-Range: bytes $start-$end/$size\r\n") }
            .append("Connection: close\r\n\r\n")
        if (request.method == "HEAD" || size == 0L) {
            output.write(head.toString().toByteArray())
            return
        }
        copy(entry.target, resource.path, start, end, output, head.toString().toByteArray())
    }

    /** Sends bytes [start]..[end] of the file, reopening it once if the share drops. */
    private fun copy(target: SmbTarget, path: String, start: Long, end: Long, output: OutputStream, head: ByteArray) {
        var position = start
        var file: File? = null
        var buffer = ByteArray(0)
        var retried = false
        var headSent = false
        try {
            while (position <= end) {
                var current = file
                if (current == null) {
                    current = try {
                        shares.use(target) { share -> openForReading(share, path) }
                    } catch (error: Exception) {
                        if (headSent) throw IOException("SMB reopen failed", error)
                        failure(output, error)
                        return
                    }
                    file = current
                    val chunk = chunkSize(current)
                    if (buffer.size != chunk) buffer = ByteArray(chunk)
                }
                val wanted = minOf(buffer.size.toLong(), end - position + 1).toInt()
                val read = try {
                    current.read(buffer, position, 0, wanted)
                } catch (error: Exception) {
                    if (retried || !isStale(error)) {
                        if (headSent) throw IOException("SMB read failed", error)
                        failure(output, error)
                        return
                    }
                    retried = true
                    closeQuietly(current)
                    file = null
                    shares.drop(target)
                    continue
                }
                if (read <= 0) break
                if (!headSent) {
                    output.write(head)
                    headSent = true
                }
                output.write(buffer, 0, read)
                position += read
                retried = false
            }
        } finally {
            file?.let(::closeQuietly)
        }
    }

    private fun chunkSize(file: File): Int {
        val negotiated = try {
            file.diskShare.treeConnect.session.connection.negotiatedProtocol.maxReadSize
        } catch (_: Exception) {
            0
        }
        return if (negotiated <= 0) 64 * 1024 else minOf(negotiated, 1024 * 1024)
    }

    private fun closeQuietly(file: File) {
        try {
            file.close()
        } catch (_: Exception) {
        }
    }

    private fun failure(output: OutputStream, error: Throwable) = when (smbFailureCode(error)) {
        "not_found", "share" -> status(output, 404, "Not Found")
        "auth", "denied" -> status(output, 403, "Forbidden")
        "timeout" -> status(output, 504, "Gateway Timeout")
        else -> status(output, 502, "Bad Gateway")
    }

    private fun status(output: OutputStream, code: Int, reason: String) {
        output.write("HTTP/1.1 $code $reason\r\nContent-Length: 0\r\nConnection: close\r\n\r\n".toByteArray())
    }

    /**
     * The bytes to send and whether they answer a range request: the whole
     * file without a valid `Range` header, or null when it starts past the end.
     */
    private fun parseRange(header: String?, size: Long): Triple<Long, Long, Boolean>? {
        val whole = Triple(0L, (size - 1).coerceAtLeast(0), false)
        val value = header?.trim()?.lowercase() ?: return whole
        if (!value.startsWith("bytes=")) return whole
        val spec = value.removePrefix("bytes=").substringBefore(',').trim()
        val match = Regex("^(\\d*)-(\\d*)$").matchEntire(spec) ?: return whole
        val (from, to) = match.destructured
        if (from.isEmpty()) {
            val suffix = to.toLongOrNull() ?: return whole
            if (suffix == 0L || size == 0L) return null
            return Triple(maxOf(0L, size - suffix), size - 1, true)
        }
        val start = from.toLongOrNull() ?: return whole
        val requestedEnd = if (to.isEmpty()) null else to.toLongOrNull() ?: return whole
        if (requestedEnd != null && requestedEnd < start) return whole
        if (start >= size) return null
        return Triple(start, minOf(requestedEnd ?: (size - 1), size - 1), true)
    }

    private fun extension(name: String): String {
        val extension = name.substringAfterLast('.', "").lowercase()
        return if (Regex("^[a-z0-9]{1,8}$").matches(extension)) extension else "bin"
    }

    private fun mimeType(name: String) = when (name.substringAfterLast('.', "").lowercase()) {
        "mkv" -> "video/x-matroska"
        "mp4", "m4v" -> "video/mp4"
        "webm" -> "video/webm"
        "avi" -> "video/x-msvideo"
        "mov" -> "video/quicktime"
        "ts", "m2ts", "mts" -> "video/mp2t"
        "srt" -> "application/x-subrip"
        "ass", "ssa" -> "text/x-ssa"
        "vtt" -> "text/vtt"
        else -> "application/octet-stream"
    }
}

/** Lists SMB shares and publishes their files to the player over `maokai/smb`. */
internal class SmbBridge(messenger: BinaryMessenger) : MethodChannel.MethodCallHandler {
    private val channel = MethodChannel(messenger, "maokai/smb")
    private val main = Handler(Looper.getMainLooper())
    private val pool = Executors.newCachedThreadPool { runnable ->
        Thread(runnable, "maokai-smb").apply { isDaemon = true }
    }
    private val shares = SmbShares()
    private val streams = SmbStreamServer(shares, pool)

    init {
        channel.setMethodCallHandler(this)
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "list" -> background(result) { list(call) }
            "publish" -> background(result) { publish(call) }
            "release" -> {
                streams.release(call.argument<List<String>>("sessions").orEmpty())
                result.success(null)
            }
            else -> result.notImplemented()
        }
    }

    private fun list(call: MethodCall): List<Map<String, Any>> {
        val target = SmbTarget.parse(call)
        val entries = shares.use(target) { share -> share.list(smbPath(call.argument("path"))) }
        return entries.filter { it.fileName != "." && it.fileName != ".." }.map { entry ->
            val directory = entry.fileAttributes and FileAttributes.FILE_ATTRIBUTE_DIRECTORY.value != 0L
            mapOf(
                "name" to entry.fileName,
                "directory" to directory,
                "size" to entry.endOfFile,
                "modified" to entry.lastWriteTime.toEpochMillis(),
            )
        }
    }

    private fun publish(call: MethodCall): Map<String, Any> {
        val target = SmbTarget.parse(call)
        val path = smbPath(call.argument("path"))
        val info = shares.use(target) { share -> share.getFileInformation(path) }
        if (info.standardInformation.isDirectory) throw SmbFailure("not_found")
        val subtitles = call.argument<List<Map<String, Any?>>>("subtitles").orEmpty().map { subtitle ->
            smbPath(subtitle["path"] as? String) to (subtitle["name"] as? String).orEmpty()
        }
        return streams.publish(
            target,
            path,
            call.argument<String>("name").orEmpty(),
            info.standardInformation.endOfFile,
            subtitles,
        )
    }

    private fun background(result: MethodChannel.Result, work: () -> Any?) {
        pool.execute {
            try {
                val value = work()
                main.post { result.success(value) }
            } catch (error: Exception) {
                val code = smbFailureCode(error)
                main.post { result.error(code, null, mapOf("nativeException" to error.javaClass.simpleName)) }
            }
        }
    }

    fun dispose() {
        channel.setMethodCallHandler(null)
        streams.stop()
        pool.execute { shares.close() }
        pool.shutdown()
    }
}
