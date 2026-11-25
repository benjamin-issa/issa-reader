package com.benjaminissa.issareader.app.platform

import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.cancelAndJoin
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Rule
import org.junit.Test
import org.junit.rules.Timeout
import java.io.IOException
import java.net.InetAddress
import java.net.InetSocketAddress
import java.net.Socket

/**
 * The loopback listener a ChatGPT sign-in's redirect lands on: which requests
 * it takes for the answer, and that nothing else can end the wait. The states
 * and codes are fakes.
 */
class OpenAiLoopbackTest {
    /** Nothing here waits for long: a test still running after this has hung, and fails instead. */
    @get:Rule val timeout: Timeout = Timeout.seconds(120)

    private val state = "st4te-0nly-the-browser-knows"

    private fun get(target: String, method: String = "GET", version: String = "HTTP/1.1") =
        "$method $target $version\r\nHost: 127.0.0.1\r\nAccept: text/html\r\n\r\n"

    private fun reply(target: String) = OpenAiLoopback.reply(get(target), state)

    // The judgement of one request

    @Test
    fun `the answer is the request for the callback path that carries the state`() {
        val target = "/auth/callback?code=c0de&state=$state&client_id=oaiapp_1"
        val reply = reply(target)

        assertEquals("the target is handed on whole, for the callback to be checked again", target, reply.callback)
        assertTrue(reply.response, reply.response.startsWith("HTTP/1.1 302 Found\r\n"))
        assertTrue("the browser is sent to the app's own link", "\r\nLocation: issareader://openai-auth/done\r\n" in reply.response)
        assertTrue(reply.response.endsWith("<p>Signed in. Returning to Issa Reader…</p>"))
        assertTrue("\r\nCache-Control: no-store\r\n" in reply.response)
    }

    @Test
    fun `a percent-encoded state is the same state`() {
        val reply = OpenAiLoopback.reply(get("/auth/callback?code=c&state=a%2Db"), "a-b")
        assertEquals("/auth/callback?code=c&state=a%2Db", reply.callback)
    }

    @Test
    fun `any other path is refused and is not the answer`() {
        for (target in listOf("/", "/favicon.ico", "/auth/callback/", "/auth/callbackx?state=$state&code=c", "/auth?state=$state&code=c", "/AUTH/CALLBACK?state=$state&code=c")) {
            val reply = reply(target)
            assertNull(target, reply.callback)
            assertTrue(target, reply.response.startsWith("HTTP/1.1 404 Not Found\r\n"))
        }
    }

    @Test
    fun `a request without exactly the state is refused, whatever else it says`() {
        val targets = listOf(
            "/auth/callback",
            "/auth/callback?code=c0de",
            "/auth/callback?code=c0de&state=",
            "/auth/callback?code=c0de&state=wrong",
            "/auth/callback?code=c0de&state=${state}x",
            "/auth/callback?code=c0de&state=${state.dropLast(1)}",
            "/auth/callback?code=c0de&state=${state.uppercase()}",
            // The first of a repeated name counts, as it does when the callback is checked.
            "/auth/callback?code=c0de&state=wrong&state=$state",
            // An error cannot end the sign-in either, unless it comes with the state.
            "/auth/callback?error=access_denied",
            "/auth/callback?error=access_denied&error_description=Call+this+number&state=wrong",
        )
        for (target in targets) {
            val reply = reply(target)
            assertNull(target, reply.callback)
            assertTrue(target, reply.response.startsWith("HTTP/1.1 404 Not Found\r\n"))
        }
        assertNull("no state expected is no state matched", OpenAiLoopback.reply(get("/auth/callback?code=c&state="), "").callback)
    }

    @Test
    fun `OpenAI's refusal, with the state, is the answer and gets a page that says nothing of it`() {
        val target = "/auth/callback?error=access_denied&error_description=Call+555+0100+now&state=$state"
        val reply = reply(target)

        assertEquals(target, reply.callback)
        assertTrue(reply.response.startsWith("HTTP/1.1 302 Found\r\n"))
        assertTrue("\r\nLocation: issareader://openai-auth/done\r\n" in reply.response)
        assertTrue(reply.response.endsWith("<p>You can go back to Issa Reader now.</p>"))
        assertFalse("nothing the request said is shown", "555" in reply.response || "access_denied" in reply.response)
        // The state without a code is no sign-in, and is not called one.
        assertTrue(reply("/auth/callback?state=$state").response.endsWith("<p>You can go back to Issa Reader now.</p>"))
    }

    @Test
    fun `only a GET in HTTP 1 is read`() {
        val target = "/auth/callback?code=c0de&state=$state"
        assertNull(OpenAiLoopback.reply(get(target, method = "POST"), state).callback)
        assertNull(OpenAiLoopback.reply(get(target, method = "get"), state).callback)
        assertNull(OpenAiLoopback.reply(get(target, version = "HTTP/2"), state).callback)
        assertNull(OpenAiLoopback.reply("GET $target\r\n\r\n", state).callback)
        assertNull("an absolute address is not a path", OpenAiLoopback.reply(get("http://127.0.0.1$target"), state).callback)
        assertNull(OpenAiLoopback.reply("", state).callback)
        assertNull("a request that was too long, or never finished", OpenAiLoopback.reply(null, state).callback)
        assertEquals(target, OpenAiLoopback.reply(get(target, version = "HTTP/1.0"), state).callback)
        assertEquals("a bare line feed ends a line too", target, OpenAiLoopback.reply("GET $target HTTP/1.1\n\n", state).callback)
    }

    @Test
    fun `no reply quotes the request`() {
        val marker = "<script>alert(1)</script>"
        for (target in listOf("/$marker", "/auth/callback?state=$state&code=$marker", "/auth/callback?state=$state&error=$marker&error_description=$marker")) {
            assertFalse(target, marker in OpenAiLoopback.reply("GET $target HTTP/1.1\r\n\r\n", state).response)
        }
    }

    // The listener

    /** Sends [request] to the listener and returns everything it answered before closing. */
    private fun send(port: Int, request: String): String = Socket().use { socket ->
        socket.connect(InetSocketAddress(InetAddress.getByAddress(byteArrayOf(127, 0, 0, 1)), port), 2_000)
        socket.soTimeout = 5_000
        socket.getOutputStream().apply {
            write(request.toByteArray(Charsets.ISO_8859_1))
            flush()
        }
        socket.getInputStream().readBytes().toString(Charsets.UTF_8)
    }

    private fun refusesConnections(port: Int): Boolean = try {
        Socket().use { it.connect(InetSocketAddress(InetAddress.getByAddress(byteArrayOf(127, 0, 0, 1)), port), 1_000) }
        false
    } catch (_: IOException) {
        true
    }

    @Test
    fun `it listens on the loopback address alone, on a port the system chose`() {
        OpenAiLoopbackListener.bind().use { listener ->
            assertEquals("127.0.0.1", listener.address.hostAddress)
            assertTrue(listener.address.isLoopbackAddress)
            assertFalse("never every address", listener.address.isAnyLocalAddress)
            assertTrue(listener.port in 1..65535)
            OpenAiLoopbackListener.bind().use { other -> assertTrue(other.port != listener.port) }
        }
    }

    @Test
    fun `requests that are not the answer are refused and the wait goes on until the answer comes`() = runBlocking {
        val listener = OpenAiLoopbackListener.bind()
        try {
            val waiting = async(Dispatchers.IO) { listener.awaitCallback(state) }

            assertTrue(send(listener.port, get("/favicon.ico")).startsWith("HTTP/1.1 404"))
            assertTrue(send(listener.port, get("/auth/callback?code=stolen&state=guess")).startsWith("HTTP/1.1 404"))
            assertTrue(send(listener.port, get("/auth/callback?error=access_denied")).startsWith("HTTP/1.1 404"))
            assertTrue(send(listener.port, get("/auth/callback?code=c0de&state=$state", method = "POST")).startsWith("HTTP/1.1 404"))
            assertFalse("none of them ended the wait", waiting.isCompleted)
            assertFalse(listener.isClosed)

            val answered = send(listener.port, get("/auth/callback?code=c0de&state=$state&client_id=oaiapp_1"))
            assertTrue(answered, answered.startsWith("HTTP/1.1 302 Found"))
            assertEquals("/auth/callback?code=c0de&state=$state&client_id=oaiapp_1", withTimeout(5_000) { waiting.await() })
            assertTrue("one answer, and the port is given back", listener.isClosed)
            assertTrue(refusesConnections(listener.port))
        } finally {
            listener.close()
        }
    }

    @Test
    fun `a request too long to be one is refused and the wait goes on`() = runBlocking {
        val listener = OpenAiLoopbackListener.bind()
        try {
            val waiting = async(Dispatchers.IO) { listener.awaitCallback(state) }
            // The right path and state, behind more header than is ever read.
            val oversized = "GET /auth/callback?code=c0de&state=$state HTTP/1.1\r\nX-Padding: " +
                "a".repeat(OpenAiLoopback.MAX_REQUEST_BYTES) + "\r\n\r\n"
            val answer = try {
                send(listener.port, oversized)
            } catch (_: IOException) {
                // The listener stopped reading and hung up on what was left.
                "HTTP/1.1 404"
            }
            assertTrue(answer, answer.startsWith("HTTP/1.1 404"))
            assertFalse(waiting.isCompleted)

            send(listener.port, get("/auth/callback?code=c0de&state=$state"))
            assertEquals("/auth/callback?code=c0de&state=$state", withTimeout(5_000) { waiting.await() })
        } finally {
            listener.close()
        }
    }

    @Test
    fun `a connection that says nothing does not keep the answer waiting`() = runBlocking {
        // A read timeout far longer than the wait below: the answer can only
        // arrive in time if it is not queued behind the silent connection.
        val listener = OpenAiLoopbackListener.bind(readTimeoutMillis = 30_000)
        try {
            val waiting = async(Dispatchers.IO) { listener.awaitCallback(state) }
            val loopback = InetAddress.getByAddress(byteArrayOf(127, 0, 0, 1))
            // As a browser does: a connection opened ahead of the request and never used.
            Socket().use { silent ->
                silent.connect(InetSocketAddress(loopback, listener.port), 2_000)
                send(listener.port, get("/auth/callback?code=c0de&state=$state"))
                assertEquals("/auth/callback?code=c0de&state=$state", withTimeout(10_000) { waiting.await() })
                // And it is not left open once the answer is in.
                silent.soTimeout = 10_000
                assertEquals(-1, runCatching { silent.getInputStream().read() }.getOrDefault(-1))
            }
        } finally {
            listener.close()
        }
    }

    @Test
    fun `a request that never finishes is dropped when its time is up, and is not the answer`() = runBlocking {
        val listener = OpenAiLoopbackListener.bind(readTimeoutMillis = 300)
        try {
            val waiting = async(Dispatchers.IO) { listener.awaitCallback(state) }
            val loopback = InetAddress.getByAddress(byteArrayOf(127, 0, 0, 1))
            Socket().use { silent ->
                silent.connect(InetSocketAddress(loopback, listener.port), 2_000)
                Socket().use { half ->
                    half.connect(InetSocketAddress(loopback, listener.port), 2_000)
                    half.getOutputStream().apply {
                        // The right path and state, and no end to the request.
                        write("GET /auth/callback?code=c0de&state=$state HTTP/1.1\r\n".toByteArray())
                        flush()
                    }
                    // Hung up on with nothing said, having said nothing.
                    silent.soTimeout = 10_000
                    assertEquals(-1, silent.getInputStream().read())
                    half.soTimeout = 10_000
                    assertTrue(half.getInputStream().readBytes().toString(Charsets.UTF_8).startsWith("HTTP/1.1 404"))
                }
            }
            assertFalse(waiting.isCompleted)
            assertFalse("and the listener is still listening", listener.isClosed)
            waiting.cancelAndJoin()
        } finally {
            listener.close()
        }
    }

    @Test
    fun `cancelling the wait closes the port`() = runBlocking {
        val listener = OpenAiLoopbackListener.bind()
        val waiting = async(Dispatchers.IO) { listener.awaitCallback(state) }
        // Listening before it is cancelled.
        assertTrue(send(listener.port, get("/")).startsWith("HTTP/1.1 404"))

        waiting.cancelAndJoin()

        assertTrue(waiting.isCancelled)
        assertTrue(listener.isClosed)
        assertTrue(refusesConnections(listener.port))
        try {
            waiting.await()
            fail("a cancelled wait answered")
        } catch (_: CancellationException) {
            // As it should.
        }
    }
}
