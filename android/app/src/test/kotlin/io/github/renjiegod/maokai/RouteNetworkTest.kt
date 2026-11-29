package io.github.renjiegod.maokai

import java.io.IOException
import java.util.concurrent.TimeUnit
import okhttp3.Credentials
import okhttp3.HttpUrl.Companion.toHttpUrl
import okhttp3.Protocol
import okhttp3.Request
import okhttp3.mockwebserver.MockResponse
import okhttp3.mockwebserver.MockWebServer
import okhttp3.mockwebserver.SocketPolicy
import okhttp3.tls.HandshakeCertificates
import okhttp3.tls.HeldCertificate
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotSame
import org.junit.Assert.assertNull
import org.junit.Assert.assertSame
import org.junit.Assert.assertThrows
import org.junit.Test

class RouteNetworkTest {
    @Test
    fun connectsThroughAuthenticatedProxyWithoutPuttingEmbyTokenInConnect() {
        val certificate = HeldCertificate.Builder().addSubjectAlternativeName("emby.invalid").build()
        val serverTls = HandshakeCertificates.Builder().heldCertificate(certificate).build()
        val clientTls = HandshakeCertificates.Builder().addTrustedCertificate(certificate.certificate).build()

        MockWebServer().use { proxy ->
            proxy.protocols = listOf(Protocol.HTTP_1_1)
            proxy.useHttps(serverTls.sslSocketFactory(), true)
            proxy.enqueue(MockResponse().setSocketPolicy(SocketPolicy.UPGRADE_TO_SSL_AT_END))
            proxy.enqueue(MockResponse().setBody("emby"))
            proxy.start()

            val origin = "https://emby.invalid/emby".toHttpUrl()
            val route = RouteConfig("home", origin, proxy.hostName, proxy.port, "clash", "secret")
            val pool = RouteClientPool()
            val client = pool.client(route).newBuilder()
                .sslSocketFactory(clientTls.sslSocketFactory(), clientTls.trustManager)
                .protocols(listOf(Protocol.HTTP_1_1))
                .build()
            val request = Request.Builder().url(origin)
                .header("X-Emby-Token", "emby-token").build()
            client.newCall(request).execute().use { response ->
                assertEquals("emby", response.body!!.string())
            }
            val tunnel = proxy.takeRequest(5, TimeUnit.SECONDS)!!
            assertEquals("CONNECT", tunnel.method)
            assertEquals(Credentials.basic("clash", "secret"), tunnel.getHeader("Proxy-Authorization"))
            assertNull(tunnel.getHeader("X-Emby-Token"))
            val api = proxy.takeRequest(5, TimeUnit.SECONDS)!!
            assertEquals("GET", api.method)
            assertEquals("emby-token", api.getHeader("X-Emby-Token"))
            assertNull(api.getHeader("Proxy-Authorization"))
            pool.clear()
        }
    }

    @Test
    fun stripsEmbyCredentialsFromRedirectedMediaAndPreservesByteRange() {
        MockWebServer().use { origin ->
            MockWebServer().use { media ->
                origin.start()
                media.start()
                origin.enqueue(
                    MockResponse().setResponseCode(302)
                        .setHeader("Location", media.url("/segment?api_key=secret&version=3")),
                )
                media.enqueue(MockResponse().setResponseCode(206).setBody("bytes"))
                val pool = RouteClientPool()
                val route = RouteConfig("origin", origin.url("/emby"), null, null, null, null)
                val request = Request.Builder().url(origin.url("/emby/videos/1/stream"))
                    .header("Authorization", "Emby Token=secret")
                    .header("X-Emby-Token", "secret")
                    .header("Range", "bytes=256-260")
                    .build()
                pool.client(route).newCall(request).execute().use { response ->
                    assertEquals(206, response.code)
                }
                val applicationRequest = origin.takeRequest(5, TimeUnit.SECONDS)!!
                assertEquals("secret", applicationRequest.getHeader("X-Emby-Token"))
                val segment = media.takeRequest(5, TimeUnit.SECONDS)!!
                assertEquals("/segment?version=3", segment.path)
                assertEquals("bytes=256-260", segment.getHeader("Range"))
                assertNull(segment.getHeader("X-Emby-Token"))
                assertNull(segment.getHeader("Authorization"))
                pool.clear()
            }
        }
    }

    @Test
    fun keepsApiRedirectForDartRouteVerification() {
        MockWebServer().use { server ->
            server.enqueue(MockResponse().setResponseCode(302).setHeader("Location", "/verify"))
            server.start()
            val route = RouteConfig("discovery", server.url("/"), null, null, null, null)
            val pool = RouteClientPool()
            val request = Request.Builder().url(server.url("/emby/System/Info/Public"))
                .tag(RequestRedirects::class.java, RequestRedirects(false)).build()
            pool.client(route).newCall(request).execute().use { response ->
                assertEquals(302, response.code)
                assertEquals("/verify", response.header("Location"))
            }
            assertEquals(1, server.requestCount)
            pool.clear()
        }
    }

    @Test
    fun keepsEmbyCredentialsInsideReverseProxyPath() {
        MockWebServer().use { server ->
            server.enqueue(
                MockResponse().setResponseCode(302).setHeader("Location", "/home/emby-other/segment?api_key=secret"),
            )
            server.enqueue(MockResponse().setResponseCode(403))
            server.start()

            val route = RouteConfig("reverse-proxy", server.url("/home/emby/"), null, null, null, null)
            val pool = RouteClientPool()
            val request = Request.Builder().url(server.url("/home/emby/stream/master.m3u8"))
                .header("X-Emby-Token", "secret").build()
            val failure = assertThrows(RouteFailure::class.java) {
                pool.client(route).newCall(request).execute().close()
            }
            assertEquals("external_resource_auth", failure.code)
            assertEquals("secret", server.takeRequest(5, TimeUnit.SECONDS)!!.getHeader("X-Emby-Token"))
            val otherApplication = server.takeRequest(5, TimeUnit.SECONDS)!!
            assertEquals("/home/emby-other/segment", otherApplication.path)
            assertNull(otherApplication.getHeader("X-Emby-Token"))
            pool.clear()
        }
    }

    @Test
    fun unreachableProxyLeavesOriginUntouchedAndPasswordChangesReplaceClient() {
        MockWebServer().use { origin ->
            origin.enqueue(MockResponse().setBody("origin"))
            origin.start()
            val offlineProxy = MockWebServer()
            offlineProxy.start()
            val port = offlineProxy.port
            offlineProxy.shutdown()

            val pool = RouteClientPool()
            val route = RouteConfig("proxy", origin.url("/"), "127.0.0.1", port, "user", "before")
            val firstClient = pool.client(route)
            assertSame(firstClient, pool.client(route))
            assertNotSame(firstClient, pool.client(route.copy(proxyPassword = "after")))
            assertThrows(IOException::class.java) {
                firstClient.newCall(Request.Builder().url(origin.url("/")).build()).execute().close()
            }
            assertEquals(0, origin.requestCount)
            pool.clear()
        }
    }
}
