package io.github.renjiegod.maokai

import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.IOException
import java.util.Locale
import java.util.concurrent.ConcurrentHashMap
import okhttp3.Call
import okhttp3.Callback
import okhttp3.HttpUrl.Companion.toHttpUrlOrNull
import okhttp3.Request
import okhttp3.RequestBody.Companion.toRequestBody
import okhttp3.Response
import okhttp3.ResponseBody
import okio.Buffer

internal class NetworkBridge(
    messenger: BinaryMessenger,
    private val clients: RouteClientPool,
) : MethodChannel.MethodCallHandler {
    private val channel = MethodChannel(messenger, "maokai/network")
    private val requests = ConcurrentHashMap<String, Call>()

    init {
        channel.setMethodCallHandler(this)
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "request" -> request(call, result)
            "cancel" -> {
                call.argument<String>("requestId")?.let { requests.remove(it)?.cancel() }
                result.success(null)
            }
            else -> result.notImplemented()
        }
    }

    private fun request(call: MethodCall, result: MethodChannel.Result) {
        try {
            val requestId = call.argument<String>("requestId") ?: throw IllegalArgumentException()
            val route = RouteConfig.parse(call.argument<Any>("route"))
            val url = call.argument<String>("url")?.toHttpUrlOrNull() ?: throw IllegalArgumentException()
            val method = call.argument<String>("method")?.uppercase(Locale.ROOT) ?: throw IllegalArgumentException()
            val bytes = call.argument<ByteArray>("body")
            val body = when (method) {
                "GET", "HEAD" -> null
                "POST", "PUT", "PATCH", "PROPPATCH", "REPORT" -> (bytes ?: byteArrayOf()).toRequestBody()
                else -> bytes?.toRequestBody()
            }
            val builder = Request.Builder()
                .url(url)
                .method(method, body)
                .tag(RequestRedirects::class.java, RequestRedirects(call.argument<Boolean>("followRedirects") == true))
            call.argument<Map<String, String>>("headers").orEmpty().forEach { (name, value) ->
                builder.header(name, value)
            }
            val request = clients.client(route).newCall(builder.build())
            if (requests.putIfAbsent(requestId, request) != null) {
                result.error("invalid_request", "请求已经存在", null)
                return
            }
            request.enqueue(object : Callback {
                override fun onFailure(call: Call, error: IOException) {
                    requests.remove(requestId, call)
                    fail(result, call, route, error, "send_request")
                }

                override fun onResponse(call: Call, response: Response) {
                    try {
                        val payload = response.use {
                            mapOf(
                                "statusCode" to it.code,
                                "headers" to it.headers.toMultimap(),
                                "body" to readBody(it.body),
                                "url" to it.request.url.toString(),
                            )
                        }
                        if (call.isCanceled()) {
                            result.error("cancelled", "请求已取消", null)
                        } else {
                            result.success(payload)
                        }
                    } catch (error: IOException) {
                        fail(result, call, route, error, "read_response", response.code)
                    } finally {
                        requests.remove(requestId, call)
                    }
                }
            })
        } catch (error: IllegalArgumentException) {
            result.error("invalid_request", "请求参数无效，请检查服务器和代理地址", error.diagnosticDetails("prepare_request"))
        }
    }

    private fun fail(
        result: MethodChannel.Result,
        call: Call,
        route: RouteConfig,
        error: IOException,
        stage: String,
        status: Int? = null,
    ) {
        if (call.isCanceled()) {
            result.error("cancelled", "请求已取消", null)
            return
        }
        val failure = networkProblem(error, route)
        val details = error.diagnosticDetails(stage).toMutableMap()
        if (status != null) details["httpStatus"] = status
        result.error(failure.code, failure.message, details)
    }

    private fun readBody(body: ResponseBody?): ByteArray {
        if (body == null) return byteArrayOf()
        val maxBytes = 24L * 1024 * 1024
        if (body.contentLength() > maxBytes) {
            throw RouteFailure("response_too_large", "服务器返回的数据超出请求大小限制")
        }
        val buffer = Buffer()
        val source = body.source()
        while (source.read(buffer, minOf(8192L, maxBytes - buffer.size + 1L)) != -1L) {
            if (buffer.size > maxBytes) {
                throw RouteFailure("response_too_large", "服务器返回的数据超出请求大小限制")
            }
        }
        return buffer.readByteArray()
    }

    fun dispose() {
        channel.setMethodCallHandler(null)
        requests.values.forEach { it.cancel() }
        requests.clear()
    }
}
