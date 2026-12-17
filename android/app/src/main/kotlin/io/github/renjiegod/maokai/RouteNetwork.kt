package io.github.renjiegod.maokai

import android.system.ErrnoException
import java.io.IOException
import java.net.ConnectException
import java.net.InetSocketAddress
import java.net.NoRouteToHostException
import java.net.ProtocolException
import java.net.Proxy
import java.net.SocketTimeoutException
import java.net.UnknownHostException
import java.util.concurrent.TimeUnit
import javax.net.ssl.SSLException
import okhttp3.Authenticator
import okhttp3.Credentials
import okhttp3.HttpUrl
import okhttp3.HttpUrl.Companion.toHttpUrlOrNull
import okhttp3.Interceptor
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.Response

internal data class RouteConfig(
    val id: String,
    val baseUrl: HttpUrl,
    val proxyHost: String?,
    val proxyPort: Int?,
    val proxyUsername: String?,
    val proxyPassword: String?,
) {
    val proxyEnabled: Boolean
        get() = proxyHost != null

    companion object {
        fun parse(value: Any?): RouteConfig {
            val values = value as? Map<*, *> ?: throw IllegalArgumentException("Missing route")
            val id = values["id"] as? String ?: throw IllegalArgumentException("Missing route id")
            val baseUrl = (values["baseUrl"] as? String)?.toHttpUrlOrNull()
                ?: throw IllegalArgumentException("Invalid Emby URL")
            require(baseUrl.encodedUsername.isEmpty() && baseUrl.encodedPassword.isEmpty())
            val host = (values["proxyHost"] as? String)?.trim()?.removeSurrounding("[", "]")
            val port = (values["proxyPort"] as? Number)?.toInt()
            val username = (values["proxyUsername"] as? String)?.takeIf { it.isNotEmpty() }
            val password = values["proxyPassword"] as? String
            require(host == null || host.isNotBlank() && port != null && port in 1..65535)
            require(username == null || host != null && !username.contains(':'))
            return RouteConfig(id, baseUrl, host, port, username, password)
        }
    }
}

internal data class RequestRedirects(val enabled: Boolean)

internal class RouteFailure(
    val code: String,
    message: String,
    val httpStatus: Int? = null,
) : IOException(message)

internal data class NetworkProblem(val code: String, val message: String)

internal fun Throwable.diagnosticDetails(stage: String): Map<String, Any> = buildMap {
    put("nativeStage", stage)
    put("nativeException", this@diagnosticDetails.javaClass.name)
    val causes = generateSequence(this@diagnosticDetails.cause) { it.cause }.take(11).toList()
    (this@diagnosticDetails as? RouteFailure ?: causes.filterIsInstance<RouteFailure>().firstOrNull())
        ?.httpStatus?.let { put("httpStatus", it) }
    causes.lastOrNull()?.let { put("nativeCause", it.javaClass.name) }
    (this@diagnosticDetails as? ErrnoException ?: causes.filterIsInstance<ErrnoException>().firstOrNull())
        ?.let { put("osError", it.errno) }
}

internal fun networkProblem(error: Throwable, route: RouteConfig?): NetworkProblem {
    val causes = generateSequence(error) { it.cause }.take(12).toList()
    val failure = causes.filterIsInstance<RouteFailure>().firstOrNull()
    if (failure != null) return NetworkProblem(failure.code, failure.message.orEmpty())

    val message = causes.filterIsInstance<IOException>().joinToString(" ") { it.message.orEmpty() }
    return when {
        route?.proxyEnabled == true && (
            message.contains("Failed to authenticate with proxy", ignoreCase = true) ||
                message.contains("CONNECT: 407", ignoreCase = true)
            ) -> NetworkProblem("proxy_auth", "代理要求认证，请检查用户名和密码")
        route?.proxyEnabled == true && message.contains("response code for CONNECT", ignoreCase = true) ->
            NetworkProblem("proxy_tunnel", "代理无法连接到 Emby 服务器")
        causes.any { it is SSLException } ->
            NetworkProblem("tls", "无法建立安全连接，请检查 Emby 服务器证书")
        causes.any { it is SocketTimeoutException } ->
            NetworkProblem("network_timeout", if (route?.proxyEnabled == true) "代理连接或上游请求超时" else "服务器连接或请求超时")
        causes.any { it is ConnectException || it is NoRouteToHostException || it is UnknownHostException } ->
            if (route?.proxyEnabled == true) {
                NetworkProblem("proxy_unreachable", "代理不可达，请检查电脑、Clash 和局域网")
            } else {
                NetworkProblem("network", "无法连接到 Emby 服务器")
            }
        else -> NetworkProblem("network", "连接中断，请检查网络后重试")
    }
}

internal class RouteClientPool {
    private data class Entry(val config: RouteConfig, val client: OkHttpClient)

    private val clients = LinkedHashMap<String, Entry>(16, 0.75f, true)

    @Synchronized
    fun client(route: RouteConfig): OkHttpClient {
        val cached = clients[route.id]
        if (cached?.config == route) return cached.client

        val client = OkHttpClient.Builder()
            .proxy(
                if (route.proxyEnabled) {
                    Proxy(Proxy.Type.HTTP, InetSocketAddress.createUnresolved(route.proxyHost!!, route.proxyPort!!))
                } else {
                    Proxy.NO_PROXY
                },
            )
            .proxyAuthenticator(
                if (route.proxyUsername == null) {
                    Authenticator.NONE
                } else {
                    Authenticator { _, response ->
                        if (response.request.header("Proxy-Authorization") != null) {
                            null
                        } else {
                            response.request.newBuilder().header(
                                "Proxy-Authorization",
                                Credentials.basic(route.proxyUsername, route.proxyPassword.orEmpty(), Charsets.UTF_8),
                            ).build()
                        }
                    }
                },
            )
            .followRedirects(false)
            .followSslRedirects(false)
            .connectTimeout(12, TimeUnit.SECONDS)
            .readTimeout(25, TimeUnit.SECONDS)
            .addInterceptor(RouteRequestInterceptor(route.baseUrl))
            .build()
        clients.put(route.id, Entry(route, client))?.client?.connectionPool?.evictAll()
        if (clients.size > 12) {
            val iterator = clients.values.iterator()
            iterator.next().client.connectionPool.evictAll()
            iterator.remove()
        }
        return client
    }

    @Synchronized
    fun clear() {
        clients.values.forEach { it.client.connectionPool.evictAll() }
        clients.clear()
    }
}

internal class RouteRequestInterceptor(private val origin: HttpUrl) : Interceptor {
    private val basePath = origin.encodedPath.trimEnd('/')

    override fun intercept(chain: Interceptor.Chain): Response {
        var request = sanitize(chain.request())
        if (request.tag(RequestRedirects::class.java)?.enabled == false ||
            request.method !in listOf("GET", "HEAD")
        ) {
            return chain.proceed(request)
        }

        repeat(6) { hop ->
            val response = chain.proceed(request)
            if (response.code in setOf(401, 403) && !isTrustedEmbyResource(request.url)) {
                response.close()
                throw RouteFailure("external_resource_auth", "媒体资源要求独立授权", response.code)
            }
            val location = response.header("Location")
            if (response.code !in setOf(300, 301, 302, 303, 307, 308) || location == null) {
                return response
            }
            val next = request.url.resolve(location)
            response.close()
            if (next == null) throw ProtocolException("Invalid media redirect")
            if (request.url.isHttps && !next.isHttps) {
                throw RouteFailure("tls", "已阻止从 HTTPS 降级到 HTTP 的跳转")
            }
            val redirected = sanitize(request.newBuilder().url(next).build())
            val token = request.header("X-Emby-Token")
            request = if (hop == 0 && !token.isNullOrEmpty() && isUhdVideoRedirect(request.url, next, token)) {
                redirected.newBuilder().header("X-Emby-Token", token).build()
            } else {
                redirected
            }
        }
        throw ProtocolException("Too many media redirects")
    }

    // Mirror lib/emby/uhd.dart. Only a direct Emby stream redirect echoing
    // this session's token may use it, as a header on the single VOD hop.
    private fun isUhdVideoRedirect(from: HttpUrl, to: HttpUrl, token: String): Boolean =
        isTrustedEmbyResource(from) && from.isHttps && from.port == 443 &&
            from.host in uhdOrigins && uhdStream.matches(from.encodedPath) &&
            to.isHttps && to.port == 443 &&
            (to.host == from.host || to.host in uhdVideoHosts || uhdRegionalNode.matches(to.host)) &&
            to.fragment == null && uhdVideo.matches(to.encodedPath) &&
            to.querySize == 1 && to.encodedQuery?.startsWith("api_key=") == true &&
            to.queryParameter("api_key") == token

    private fun sanitize(request: Request): Request {
        val url = request.url
        if (url.encodedUsername.isNotEmpty() || url.encodedPassword.isNotEmpty()) {
            throw ProtocolException("Credentials in media URL")
        }
        if (origin.isHttps && !url.isHttps) {
            throw RouteFailure("tls", "HTTPS 线路不能加载明文资源")
        }
        val builder = request.newBuilder().removeHeader("Proxy-Authorization")
        if (isTrustedEmbyResource(url)) {
            return builder.build()
        }

        // Compare decoded keys but preserve the original bytes of signed fields.
        url.encodedQuery?.let { query ->
            val kept = query.split('&').filterIndexed { i, _ ->
                url.queryParameterName(i).lowercase() !in authQueryParameters
            }
            val safeQuery = kept.takeIf { it.isNotEmpty() }?.joinToString("&")
            builder.url(url.newBuilder().encodedQuery(safeQuery).build())
        }
        for (header in privateHeaders) builder.removeHeader(header)
        return builder.build()
    }

    private fun isTrustedEmbyResource(url: HttpUrl): Boolean =
        url.host == origin.host && url.port == origin.port && url.scheme == origin.scheme &&
            (url.encodedPath == basePath || url.encodedPath.startsWith("$basePath/")) &&
            url.pathSegments.none { '/' in it || '\\' in it }

    private companion object {
        val uhdOrigins = setOf("smart.uhdnow.com", "v1.uhdnow.com", "v1.uhdgo.com")
        val uhdVideoHosts = setOf("v1-vod1.uhdnow.com", "v1-vod2.uhdnow.com")
        val uhdRegionalNode = Regex("""[a-z0-9-]+\.uhdnow\.online""")
        val uhdStream = Regex("/emby/Videos/[A-Za-z0-9_-]+/stream")
        val uhdVideo = Regex("/play/video/[A-Za-z0-9_-]+")
        val authQueryParameters = setOf(
            "api_key", "x-emby-token", "access_token", "x-mediabrowser-token",
            "x-emby-authorization", "x-mediabrowser-authorization",
        )
        val privateHeaders = listOf(
            "Authorization",
            "X-Emby-Authorization",
            "X-Emby-Token",
            "X-MediaBrowser-Token",
            "Cookie",
            "Host",
            "Referer",
            "Origin",
        )
    }
}
