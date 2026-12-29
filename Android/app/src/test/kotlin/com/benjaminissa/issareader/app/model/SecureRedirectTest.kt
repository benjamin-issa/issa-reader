package com.benjaminissa.issareader.app.model

import com.benjaminissa.issareader.app.AppSuite
import com.benjaminissa.issareader.app.LifecycleServer
import com.benjaminissa.issareader.app.SharedFixtures
import com.benjaminissa.issareader.app.TestTokens
import com.benjaminissa.issareader.app.close
import com.benjaminissa.issareader.app.mainTest
import com.benjaminissa.issareader.app.testApp
import com.benjaminissa.issareader.app.testScope
import com.benjaminissa.issareader.app.waitUntil
import com.benjaminissa.issareader.core.Session
import com.benjaminissa.issareader.core.model.Annotation
import com.benjaminissa.issareader.core.model.ReadiumLocator
import com.benjaminissa.issareader.core.networking.Endpoint
import com.benjaminissa.issareader.core.networking.ServerAddress
import com.benjaminissa.issareader.core.store.LibraryStore
import com.benjaminissa.issareader.core.sync.PositionOrigin
import kotlinx.coroutines.CoroutineScope
import mockwebserver3.Dispatcher
import mockwebserver3.MockResponse
import mockwebserver3.MockWebServer
import mockwebserver3.RecordedRequest
import okhttp3.tls.HandshakeCertificates
import okhttp3.tls.HeldCertificate
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.net.InetAddress
import java.net.URI

/**
 * IR-21: a server whose plain-HTTP address sends every request on to HTTPS.
 *
 * A redirect carries no sign-in, so every request made at the `http` address
 * was refused at the `https` one, and the refusal signed the reader out. The
 * address the server is really at is the one to use and to remember, with
 * everything this device keeps for the old one.
 */
class SecureRedirectTest : AppSuite() {
    /** A Storyteller on HTTPS, and the same host's plain-HTTP port, which only redirects to it. */
    private class Moved(redirectHost: String? = null, signedIn: Boolean = true) {
        private val held = HeldCertificate.Builder()
            .addSubjectAlternativeName("localhost").addSubjectAlternativeName("127.0.0.1").build()
        private val certificates = HandshakeCertificates.Builder()
            .heldCertificate(held).addTrustedCertificate(held.certificate).build()
        val server = LifecycleServer(certificates)
        val https: URI = server.url
        private val front = MockWebServer()
        val http: URI
        val tokens = TestTokens()
        val defaults = SharedFixtures.scratchDefaults()

        init {
            val target = https.toString().replace("//${https.host}", "//${redirectHost ?: https.host}")
            front.dispatcher = object : Dispatcher() {
                override fun dispatch(request: RecordedRequest) = MockResponse.Builder()
                    .code(308).setHeader("Location", target + request.url.encodedPath).build()
            }
            front.start(InetAddress.getByName(https.host), 0)
            http = URI("http://${https.host}:${front.port}")
            defaults.putString(AppModel.LAST_SERVER_KEY, http.toString())
            if (signedIn) {
                tokens.write("token-A", http.toString())
                defaults.putString(AppModel.accountKey(http), "reader-A")
            }
        }

        fun app(scope: CoroutineScope): AppModel = testApp(
            scope, keychain = tokens, defaults = defaults,
            makeSession = { server.sessionFor(it, tokens) }, probeClient = server.http,
        )

        fun close() {
            runCatching { front.close() }
            server.close()
        }
    }

    private val scope = testScope()
    private var moved: Moved? = null

    private fun moved(redirectHost: String? = null, signedIn: Boolean = true) =
        Moved(redirectHost, signedIn).also { moved = it }

    @After
    fun tearDown() {
        moved?.close()
        scope.close()
    }

    private val highlight = Annotation(
        bookUuid = LifecycleServer.first, kind = Annotation.Kind.HIGHLIGHT, excerpt = "All children, except one, grow up.",
        locator = ReadiumLocator(
            href = "OEBPS/ch1.xhtml", type = "application/xhtml+xml",
            locations = ReadiumLocator.Locations(progression = 0.1, totalProgression = 0.1),
        ),
    )

    /** What this device already holds for the server, filed under its `http` address. */
    private suspend fun keepLibrary(moved: Moved) {
        val store = LibraryStore(moved.http.toString())
        store.setAccount("reader-A")
        store.replaceCatalogue(listOf(SharedFixtures.book("First", uuid = LifecycleServer.first)))
        store.save(highlight)
        store.close()
    }

    @Test
    fun `a launch moves to the https address, and the reader stays signed in with their highlights`() = mainTest {
        val moved = moved()
        keepLibrary(moved)
        val app = moved.app(scope)

        app.restoreIfPossible()

        assertTrue("signed out by the redirect: ${app.session?.state?.value}", app.session?.state?.value is Session.State.SignedIn)
        assertEquals(AppModel.Phase.READY, app.phase)
        assertEquals(moved.https, app.session?.serverUrl)
        assertEquals(moved.https.toString(), app.serverAddress)
        assertEquals(moved.https.toString(), moved.defaults.getString(AppModel.LAST_SERVER_KEY))
        assertEquals("token-A", moved.tokens.read(moved.https.toString()))
        assertNull("the sign-in was left under the unencrypted address", moved.tokens.read(moved.http.toString()))
        assertEquals("the highlights stayed behind", listOf(highlight.id), app.store?.annotations(LifecycleServer.first)?.map { it.id })
        assertTrue("the library was not read from there", waitUntil { app.books.any { it.title.startsWith("First, for") } })

        // What is written from now on reaches the server.
        app.writePosition(highlight.locator, timestamp = 1_800_000_000_000.0, bookUuid = LifecycleServer.first, origin = PositionOrigin.CHOSEN)
        assertTrue(
            "the place never reached the server",
            waitUntil { moved.server.writes("token-A").any { it.path == Endpoint.positions(LifecycleServer.first) } },
        )
    }

    /** The launch after: the address is the https one, and the library is still the one it always was. */
    @Test
    fun `the next launch finds the same library`() = mainTest {
        val moved = moved()
        keepLibrary(moved)
        val before = testScope()
        moved.app(before).restoreIfPossible()
        before.close()

        val app = moved.app(scope)
        app.restoreIfPossible()

        assertEquals(moved.https, app.session?.serverUrl)
        assertEquals(listOf(highlight.id), app.store?.annotations(LifecycleServer.first)?.map { it.id })
    }

    @Test
    fun `an http address typed for the first time connects to where it leads`() = mainTest {
        val moved = moved(signedIn = false)
        moved.defaults.putString(AppModel.LAST_SERVER_KEY, null)
        val app = moved.app(scope)

        app.connect(moved.http.toString())
        assertEquals(moved.https.toString(), app.serverAddress)
        app.adopt("token-A")

        assertTrue("the sign-in did not hold: ${app.session?.state?.value}", app.session?.state?.value is Session.State.SignedIn)
        assertEquals("token-A", moved.tokens.read(moved.https.toString()))
    }

    /** The reader this already happened to: no sign-in left, the library still here. */
    @Test
    fun `signing in again after being signed out brings the highlights back`() = mainTest {
        val moved = moved()
        keepLibrary(moved)
        moved.tokens.delete(moved.http.toString())
        val app = moved.app(scope)

        app.restoreIfPossible()
        assertEquals(AppModel.Phase.CHOOSE_SERVER, app.phase)
        assertEquals(moved.https.toString(), app.serverAddress)
        app.adopt("token-A")

        assertEquals(AppModel.Phase.READY, app.phase)
        assertEquals(listOf(highlight.id), app.store?.annotations(LifecycleServer.first)?.map { it.id })
    }

    /** Another host is not this server vouching for somewhere else, and the refusal there is no verdict on the sign-in. */
    @Test
    fun `a redirect to another host is not taken, and signs no one out`() = mainTest {
        val moved = moved(redirectHost = "127.0.0.1")
        check(moved.http.host != "127.0.0.1")
        keepLibrary(moved)
        val app = moved.app(scope)

        app.restoreIfPossible()

        assertEquals(moved.http, app.session?.serverUrl)
        assertEquals(moved.http.toString(), app.serverAddress)
        assertEquals("the sign-in was thrown away", "token-A", moved.tokens.read(moved.http.toString()))
        assertNull(moved.tokens.read(moved.https.toString()))
        assertEquals("the shelf was taken away", AppModel.Phase.READY, app.phase)
        assertFalse(app.books.isEmpty())
        assertTrue("a sign-in was sent to another host", moved.server.requests().none { it.bearer != null })
    }

    @Test
    fun `only the same host over https is an address to move to`() {
        val asked = URI("http://books.example:8001/shelf")
        fun leads(to: String) = ServerAddress.movedToHttps(asked, answeredAt = URI(to))?.toString()
        assertEquals("https://books.example/shelf", leads("https://books.example/shelf/api/v2/server/public"))
        assertEquals("https://books.example/shelf", leads("https://Books.Example:443/shelf/api/v2/server/public"))
        assertEquals("https://books.example:8443", leads("https://books.example:8443/api/v2/server/public"))
        assertNull("another host", leads("https://login.example/api/v2/server/public"))
        assertNull("still unencrypted", leads("http://books.example/api/v2/server/public"))
        assertNull("a sign-in page", leads("https://books.example/login?next=/api/v2/server/public"))
        assertNull(
            "already encrypted",
            ServerAddress.movedToHttps(URI("https://books.example"), URI("https://books.example:8443/api/v2/server/public")),
        )
    }
}
