package com.benjaminissa.issareader.core.opds

import com.benjaminissa.issareader.core.assertThrowing
import com.benjaminissa.issareader.core.opds.OpdsCatalog.SignInScheme
import com.benjaminissa.issareader.core.withTemporaryDirectory
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.cancelAndJoin
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import mockwebserver3.Dispatcher
import mockwebserver3.MockResponse
import mockwebserver3.MockWebServer
import mockwebserver3.RecordedRequest
import okio.Buffer
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File
import java.net.URI
import java.util.Collections
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit

/**
 * The client over real sockets: the things an interceptor standing in for the
 * network cannot show.
 *
 * Android's own. OkHttp adds its cookies, and reads a body off the wire,
 * beneath where [StubNetwork] answers, so a cookie that was sent back, or a
 * download that went on after it was stopped, would pass every test there.
 * Two servers on two ports are two origins, which is all a same-origin test
 * needs.
 */
class OpdsClientWireTest {
    private val servers = ArrayList<MockWebServer>()

    /** What reached a server: the path, and the two headers that must not travel. */
    private data class Seen(val path: String, val authorization: String?, val cookie: String?)

    private val seen = Collections.synchronizedList(ArrayList<Seen>())

    /** Every header each request carried, by its lowercased name. */
    private val headers = Collections.synchronizedList(ArrayList<Map<String, String>>())

    private fun server(answer: (RecordedRequest) -> MockResponse): MockWebServer {
        val server = MockWebServer()
        server.dispatcher = object : Dispatcher() {
            override fun dispatch(request: RecordedRequest): MockResponse {
                seen.add(Seen(request.url.encodedPath, request.headers["Authorization"], request.headers["Cookie"]))
                headers.add(request.headers.names().associate { it.lowercase() to (request.headers[it] ?: "") })
                return answer(request)
            }
        }
        server.start()
        servers.add(server)
        return server
    }

    @After
    fun tearDown() {
        for (server in servers) runCatching { server.close() }
    }

    private fun MockWebServer.address(path: String): URI = URI(url(path).toString())

    private fun feed(title: String): MockResponse = MockResponse.Builder()
        .setHeader("Content-Type", "application/atom+xml")
        // A cookie on every answer: none of them may ever come back.
        .setHeader("Set-Cookie", "session=tracked; Path=/")
        .body("feed: $title")
        .build()

    private val zip = byteArrayOf(0x50, 0x4B, 0x03, 0x04) + ByteArray(256 * 1024) { (it % 251).toByte() }

    private fun client(): OpdsClient = OpdsClient(decoder = StubDecoder(), requestTimeoutMillis = 5_000)

    @Test
    fun `a cookie a catalog sets is never sent back`() = runBlocking {
        val catalog = server { feed("Maple Street Library") }
        val client = client()
        repeat(3) { client.feed(catalog.address("/opds"), signIn = null) }
        assertEquals(3, seen.size)
        assertTrue(seen.toString(), seen.all { it.cookie == null })
    }

    /**
     * What a catalog is told about the reader, read off the wire: the address
     * asked for, an Accept header, and the four OkHttp sets for itself. No
     * language, nothing that names the app, its version or the device, and
     * nothing kept from an earlier answer.
     */
    @Test
    fun `a request carries an Accept header and OkHttp's own four, and nothing else`() = runBlocking {
        val catalog = server { feed("Maple Street Library") }
        val client = client()
        repeat(2) { client.feed(catalog.address("/opds"), signIn = null) }
        for (sent in headers) {
            assertEquals(setOf("accept", "accept-encoding", "connection", "host", "user-agent"), sent.keys)
            assertTrue(sent.toString(), sent.getValue("user-agent").startsWith("okhttp/"))
            assertEquals("gzip", sent["accept-encoding"])
        }
        assertEquals(2, headers.size)
    }

    @Test
    fun `a Basic challenge is answered once it is put, and a refused password is not sent twice`() = runBlocking {
        val catalog = server { request ->
            if (request.headers["Authorization"] == "Basic cmVhZGVyOm1hcGxlLXN0cmVldA==") {
                feed("Maple Street Library")
            } else {
                MockResponse.Builder().code(401).setHeader("WWW-Authenticate", "Basic realm=\"Library\"").body("Sign in.").build()
            }
        }
        val origin = OpdsOrigin.of(catalog.address("/"))!!
        val client = client()

        assertEquals("Maple Street Library", client.feed(catalog.address("/opds"), OpdsSignIn(origin, "reader", "maple-street")).title)
        assertEquals(listOf(null, "Basic cmVhZGVyOm1hcGxlLXN0cmVldA=="), seen.map { it.authorization })

        seen.clear()
        assertEquals(
            OpdsError.SignInRequired(),
            assertThrowing<OpdsError> { client.feed(catalog.address("/opds"), OpdsSignIn(origin, "reader", "guess")) },
        )
        // Asked, answered, refused: two requests, and no third.
        assertEquals(listOf(null, "Basic cmVhZGVyOmd1ZXNz"), seen.map { it.authorization })
    }

    @Test
    fun `a redirect to another origin carries no sign-in, and a challenge there is not answered`() = runBlocking {
        val elsewhere = server { request ->
            if (request.url.encodedPath == "/open") {
                feed("Somewhere Else")
            } else {
                MockResponse.Builder().code(401).setHeader("WWW-Authenticate", "Basic realm=\"Elsewhere\"").build()
            }
        }
        val catalog = server { request ->
            val target = if (request.url.encodedPath == "/to-open") "/open" else "/guarded"
            MockResponse.Builder().code(302).setHeader("Location", elsewhere.url(target).toString()).build()
        }
        val origin = OpdsOrigin.of(catalog.address("/"))!!
        val client = client()

        // The header a catalog is sent unasked stops at its own edge.
        val unasked = OpdsSignIn(origin, "reader", "maple-street", SignInScheme.BASIC_HEADER)
        assertEquals("Somewhere Else", client.feed(catalog.address("/to-open"), unasked).title)
        assertEquals(
            listOf(Seen("/to-open", "Basic cmVhZGVyOm1hcGxlLXN0cmVldA==", null), Seen("/open", null, null)),
            seen.toList(),
        )

        // And a challenge from where the redirect led is the answer, not a question.
        seen.clear()
        val asked = OpdsSignIn(origin, "reader", "maple-street")
        assertEquals(
            OpdsError.SignInRequired(),
            assertThrowing<OpdsError> { client.feed(catalog.address("/to-guarded"), asked) },
        )
        assertEquals(listOf(Seen("/to-guarded", null, null), Seen("/guarded", null, null)), seen.toList())
    }

    @Test
    fun `a book arrives whole, and says how far it has got`() = runBlocking {
        val catalog = server {
            MockResponse.Builder().setHeader("Content-Type", "application/epub+zip").body(Buffer().write(zip)).build()
        }
        withTemporaryDirectory("opds-wire") { folder ->
            val file = File(folder, "Alice.epub")
            val reports = Collections.synchronizedList(ArrayList<Double>())
            client().download(catalog.address("/books/alice.epub"), signIn = null, destination = file) { reports.add(it) }
            assertTrue(file.readBytes().contentEquals(zip))
            assertEquals(1.0, reports.last(), 0.0)
            assertEquals(reports.sorted(), reports.toList())
            assertTrue("more than one report for a quarter of a megabyte", reports.size > 1)
            assertEquals(listOf("Alice.epub"), folder.list()?.toList())
        }
    }

    @Test
    fun `a download stopped part-way stops at once, and leaves nothing behind`() = runBlocking {
        val catalog = server {
            // A first piece, then a server that takes a minute over the rest.
            MockResponse.Builder()
                .setHeader("Content-Type", "application/epub+zip")
                .body(Buffer().write(zip))
                .throttleBody(64 * 1024, 60, TimeUnit.SECONDS)
                .build()
        }
        withTemporaryDirectory("opds-wire") { folder ->
            val file = File(folder, "Alice.epub")
            val started = CountDownLatch(1)
            val client = client()
            val download = CoroutineScope(Dispatchers.Default).async {
                client.download(catalog.address("/books/alice.epub"), signIn = null, destination = file) { started.countDown() }
            }
            assertTrue("the first bytes never arrived", started.await(10, TimeUnit.SECONDS))
            // Blocked in a read by now. Stopping it must not wait for the
            // server, or for the five seconds a silent connection is given.
            withTimeout(3_000) { download.cancelAndJoin() }
            assertTrue(download.isCancelled)
            assertFalse(file.exists())
            assertNull("the half that arrived was left", folder.list()?.firstOrNull())
        }
    }

    @Test
    fun `a page that is not a book is not kept`() = runBlocking {
        val catalog = server { MockResponse.Builder().setHeader("Content-Type", "text/html").body("<html>Sign in</html>").build() }
        withTemporaryDirectory("opds-wire") { folder ->
            val file = File(folder, "book.epub")
            assertEquals(
                OpdsError.NotABook(),
                assertThrowing<OpdsError> { client().download(catalog.address("/books/alice.epub"), null, file) },
            )
            assertTrue(folder.list().isNullOrEmpty())
        }
    }

    @Test
    fun `nothing listening is unreachable`() = runBlocking {
        val closed = server { feed("Gone") }
        val address = closed.address("/opds")
        closed.close()
        assertEquals(OpdsError.Unreachable(), assertThrowing<OpdsError> { client().feed(address, signIn = null) })
    }
}
