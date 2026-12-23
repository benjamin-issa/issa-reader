package com.benjaminissa.issareader.app

import okhttp3.Request
import org.junit.Assert.assertEquals
import org.junit.Assume.assumeNoException
import org.junit.Test
import java.io.IOException
import java.net.InetAddress
import java.net.ServerSocket
import kotlin.concurrent.thread

/** The stand-in server the suites ask, held to being the one that answers. */
class StubServerTest {
    /**
     * The port number a stub is given is its own on `127.0.0.1` alone, and
     * `CoverCacheKeyTest` failed now and then because of it.
     */
    @Test
    fun `another program on the same port of the other loopback address takes no request`() {
        StubServer { Answer(200, "ours") }.use { server ->
            val stranger = try {
                ServerSocket(server.url.port, 50, InetAddress.getByName("::1"))
            } catch (e: IOException) {
                assumeNoException("no second loopback address here to stand on", e)
                return
            }
            stranger.use {
                thread(isDaemon = true) { runCatching { while (true) stranger.accept().close() } }
                val body = server.http.newCall(Request.Builder().url("${server.url}/art").build()).execute().use { it.body.string() }
                assertEquals("ours", body)
                assertEquals(listOf("/art"), server.requests().map { it.path })
            }
        }
    }
}
