package io.github.renjiegod.maokai

import java.io.IOException
import okhttp3.HttpUrl.Companion.toHttpUrl
import okhttp3.OkHttpClient
import okhttp3.Protocol
import okhttp3.Request
import okhttp3.Response
import okhttp3.ResponseBody.Companion.toResponseBody
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertThrows
import org.junit.Test

class UhdRedirectTest {
    private val base = "https://smart.uhdnow.com/emby/"
    private val video = "https://v1-vod1.uhdnow.com/play/video/abc_123"
    private val destination = "$video?api_key=example"

    private fun trace(
        vararg locations: String,
        origin: String = base,
        path: String = "Videos/42/stream?Static=true",
        status: Int = 206,
    ): List<Request> {
        val requests = mutableListOf<Request>()
        val client = OkHttpClient.Builder()
            .addInterceptor(RouteRequestInterceptor(origin.toHttpUrl()))
            .addInterceptor { chain ->
                val location = locations.getOrNull(requests.size)
                requests += chain.request()
                Response.Builder().request(chain.request()).protocol(Protocol.HTTP_1_1)
                    .code(if (location != null) 302 else status).message("response")
                    .apply { if (location != null) header("Location", location) }
                    .body("".toResponseBody()).build()
            }.build()
        val request = Request.Builder().url(origin + path)
            .header("X-Emby-Token", "example")
            .header("X-Emby-Authorization", "private")
            .header("Authorization", "private")
            .header("Cookie", "private")
            .header("Range", "bytes=123-456")
            .build()
        client.newCall(request).execute().close()
        return requests
    }

    @Test
    fun onlyTheFirstUhdVideoHopReceivesTheEchoedTokenAsAHeader() {
        for (origin in listOf(base, "https://v1.uhdnow.com/emby/", "https://v1.uhdgo.com/emby/")) {
            val regional = video.replace("v1-vod1.uhdnow.com", "cu-optimize.uhdnow.online")
            val sameHost = origin.toHttpUrl().resolve("/play/video/abc_123").toString()
            for (vod in listOf(sameHost, video, video.replace("vod1", "vod2"), regional)) {
                val requests = trace("$vod?api_key=example", "https://cdn.example/file?api_key=example&sig=a%2Bb", origin = origin)
                assertEquals(3, requests.size)
                val redirected = requests[1]
                assertEquals(vod, redirected.url.toString())
                assertEquals("example", redirected.header("X-Emby-Token"))
                assertEquals(setOf("X-Emby-Token", "Range"), redirected.headers.names())
                assertEquals("bytes=123-456", redirected.header("Range"))
                assertEquals("https://cdn.example/file?sig=a%2Bb", requests.last().url.toString())
                assertEquals(setOf("Range"), requests.last().headers.names())
            }
        }
    }

    @Test
    fun rejectsLookalikesMissingProofAndIndirectRedirects() {
        val denied = listOf(
            trace("https://v1.uhdgo.com/play/video/abc_123?api_key=example"),
            trace("https://smart.uhdnow.com/play/video/abc_123?api_key=another"),
            trace("https://smart.uhdnow.com/play/image/abc_123?api_key=example"),
            trace(destination, origin = "https://smart.uhdnow.com.example/emby/"),
            trace(destination, origin = "https://smart.uhdnow.com:444/emby/"),
            trace(destination, origin = "http://smart.uhdnow.com/emby/"),
            trace(destination, path = "Items/42/Images/Primary"),
            trace(destination.replace(".com/", ".com.example/")),
            trace(destination.replace("v1-vod1.uhdnow.com", "fakeuhdnow.online")),
            trace(destination.replace("v1-vod1.uhdnow.com", "cu-optimize.uhdnow.online.other.test")),
            trace(destination.replace("v1-vod1.uhdnow.com", "other.cu-optimize.uhdnow.online")),
            trace(destination.replace(".com/", ".com:8443/")),
            trace(destination.replace("play/video", "other")),
            trace(destination.replace("abc_123", "bad%2Fpath")),
            trace(video),
            trace("$video?api_key=another"),
            trace("$destination&api_key=example"),
            trace("$video?%61pi_key=example&X-Emby-Authorization=private"),
            trace("https://cdn.example/video", destination),
            trace(destination, destination),
        )
        for (requests in denied) {
            assertNull(requests.last().header("X-Emby-Token"))
            assertNull(requests.last().url.query)
        }
    }

    @Test
    fun preservesTheStatusOfRejectedExternalMedia() {
        for (code in listOf(401, 403)) {
            val failure = assertThrows(RouteFailure::class.java) { trace(destination, status = code) }
            assertEquals("external_resource_auth", failure.code)
            assertEquals(code, IOException(failure).diagnosticDetails("media3")["httpStatus"])
        }
    }
}
