package com.benjaminissa.issareader.core.opds

import com.benjaminissa.issareader.core.assertThrowing
import com.benjaminissa.issareader.core.opds.OpdsCatalog.SignInScheme
import com.benjaminissa.issareader.core.opds.StubNetwork.Event
import com.benjaminissa.issareader.core.opds.StubNetwork.Reply
import com.benjaminissa.issareader.core.withTemporaryDirectory
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.cancelAndJoin
import kotlinx.coroutines.delay
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File
import java.net.URI
import java.util.concurrent.atomic.AtomicInteger

/**
 * The client against catalogs that are not there ([StubNetwork]): what it
 * asks for, in what order, and above all what it sends with the question.
 * Ported from `OPDSClientTests.swift`.
 */
class OpdsClientTest {
    private val maple = "feed: Maple Street Library\nnav: Shelves | /opds/shelves\n"

    /** A server that wants "reader" and "maple-street", by a challenge. */
    private fun guarded(granted: Reply, method: String = StubNetwork.BASIC): Reply =
        Reply.Challenge(method) { username, password ->
            if (username == "reader" && password == "maple-street") {
                granted
            } else {
                // Refused: ask once more, as a server does, then give the 401.
                Reply.Challenge(method) { _, _ ->
                    Reply.Respond(status = 401, headers = mapOf("WWW-Authenticate" to "Basic realm=\"Stub\""))
                }
            }
        }

    private fun signIn(network: StubNetwork, host: String = "library"): OpdsSignIn = OpdsSignIn(
        confirmedFor = OpdsOrigin.of(network.url(host = host))!!, username = "reader", password = "maple-street",
    )

    private fun respond(status: Int = 200, type: String? = null, body: String = ""): Reply =
        Reply.Respond(status, type?.let { mapOf("Content-Type" to it) } ?: emptyMap(), body.encodeToByteArray())

    // Resolving a typed address

    @Test
    fun `a bare address is asked over HTTPS, and HTTP is never tried when HTTPS answers`() = runBlocking {
        val network = StubNetwork { request ->
            if (request.url.scheme == "https") Reply.feed(maple) else Reply.feed("feed: The wrong one")
        }
        val probe = network.client().probe("${network.host()}/opds")
        assertEquals(OpdsProbe(network.url(), "Maple Street Library", signIn = null), probe)
        assertEquals(listOf(network.url().toString()), network.requested)
    }

    @Test
    fun `plain HTTP is tried only when nothing speaks HTTPS there`() = runBlocking {
        val network = StubNetwork { request ->
            if (request.url.scheme == "https") Reply.Unreachable else Reply.feed(maple)
        }
        val probe = network.client().probe("${network.host()}/opds")
        assertEquals(network.url(scheme = "http"), probe.url)
        assertEquals(listOf(network.url().toString(), network.url(scheme = "http").toString()), network.requested)
    }

    /**
     * Any HTTPS answer means HTTPS is there: a 404, a web page and a server
     * error are each the answer, and none of them sends the question again
     * in the clear.
     */
    @Test
    fun `an HTTPS answer of any kind is never given up for plain HTTP`() = runBlocking {
        val answers: List<Pair<Reply, OpdsError>> = listOf(
            respond(status = 404) to OpdsError.NotACatalog(),
            respond(type = "text/html", body = "<html>Hello</html>") to OpdsError.NotACatalog(),
            respond(status = 503) to OpdsError.Server(503),
            Reply.Respond(status = 401, headers = mapOf("WWW-Authenticate" to "Bearer realm=\"api\"")) to
                OpdsError.UnsupportedSignIn(),
        )
        for ((answer, expected) in answers) {
            val network = StubNetwork { request ->
                if (request.url.scheme == "https") answer else Reply.feed(maple)
            }
            assertEquals(expected, assertThrowing<OpdsError> { network.client().probe(network.host()) })
            // OkHttp asks for a bare host's root as `/`.
            assertEquals(expected.toString(), listOf("https://${network.host()}/"), network.requested)
        }
    }

    @Test
    fun `an address typed with http is asked over HTTP and nothing else`() = runBlocking {
        val network = StubNetwork { Reply.feed(maple) }
        val probe = network.client().probe("http://${network.host()}/opds")
        assertEquals(network.url(scheme = "http"), probe.url)
        assertEquals(listOf(network.url(scheme = "http").toString()), network.requested)
    }

    @Test
    fun `an address typed with https is not retried in the clear`() = runBlocking {
        val network = StubNetwork { request ->
            if (request.url.scheme == "https") Reply.Unreachable else Reply.feed(maple)
        }
        assertEquals(
            OpdsError.Unreachable(),
            assertThrowing<OpdsError> { network.client().probe("https://${network.host()}/opds") },
        )
        assertEquals(listOf(network.url().toString()), network.requested)
    }

    @Test
    fun `an address nothing answers at, either way, is unreachable`() = runBlocking {
        val network = StubNetwork { Reply.Unreachable }
        assertEquals(OpdsError.Unreachable(), assertThrowing<OpdsError> { network.client().probe(network.host()) })
        assertEquals(2, network.requested.size)
    }

    @Test
    fun `a catalog that never answers is given up at the deadline`() = runBlocking {
        val network = StubNetwork { Reply.Hang }
        assertEquals(
            OpdsError.Unreachable(),
            assertThrowing<OpdsError> { network.client(deadlineMillis = 200).probe("https://${network.host()}") },
        )
    }

    @Test
    fun `a probe that follows a redirect reports where the catalog answered`() = runBlocking {
        val network = StubNetwork { request ->
            if (request.url.encodedPath == "/opds") Reply.Redirect("/catalog/") else Reply.feed(maple)
        }
        val probe = network.client().probe("https://${network.host()}/opds")
        assertEquals(network.url("/catalog/"), probe.url)
    }

    // A catalog that asks for a sign-in

    /**
     * Board 3's promise: the chip can say "This catalog asks you to sign in"
     * with nothing having been sent.
     */
    @Test
    fun `a probe reports the sign-in from the 401, and sends no credential to learn it`() = runBlocking {
        for (method in listOf(StubNetwork.BASIC, StubNetwork.DIGEST, StubNetwork.EITHER)) {
            val network = StubNetwork { guarded(Reply.feed(maple), method) }
            val probe = network.client().probe("https://${network.host()}/opds")
            assertEquals(method, OpdsProbe(network.url(), title = null, signIn = SignInScheme.CHALLENGE), probe)
            assertTrue("a credential was offered: ${network.credentials}", network.credentials.all { it == null })
            assertFalse("the challenge was never put to the client", network.credentials.isEmpty())
            assertTrue(network.authorizations.isEmpty())
            assertEquals(listOf(network.url().toString()), network.requested)
        }
    }

    @Test
    fun `an Authentication Document offering Basic is a sign-in, one offering only OAuth is unsupported`() = runBlocking {
        val basic = """{"title": "Maple Street Library", "authentication": [{"type": "http://opds-spec.org/auth/basic"}]}"""
        val network = StubNetwork { respond(status = 401, type = "application/opds-authentication+json", body = basic) }
        val probe = network.client().probe("https://${network.host()}/opds")
        assertEquals(OpdsProbe(network.url(), "Maple Street Library", SignInScheme.BASIC_HEADER), probe)
        assertTrue(network.authorizations.isEmpty())

        val oauth = """{"authentication": [{"type": "http://opds-spec.org/auth/oauth/implicit"}]}"""
        val other = StubNetwork { respond(status = 401, body = oauth) }
        assertEquals(
            OpdsError.UnsupportedSignIn(),
            assertThrowing<OpdsError> { other.client().probe("https://${other.host()}/opds") },
        )
    }

    /**
     * The same request twice: once before the reader has pressed the
     * button, once after.
     */
    @Test
    fun `a challenge is answered only once the reader has confirmed the sign-in`() = runBlocking {
        val network = StubNetwork { guarded(Reply.feed(maple)) }
        val client = network.client()

        assertEquals(OpdsError.SignInRequired(), assertThrowing<OpdsError> { client.feed(network.url(), signIn = null) })
        assertTrue(network.credentials.all { it == null })
        val before = network.events.size

        val feed = client.feed(network.url(), signIn(network))
        assertEquals("Maple Street Library", feed.title)
        assertEquals("reader:maple-street", network.credentials.last())
        assertTrue(network.events.size > before)
        // Answered, not volunteered: no request set the header for itself.
        assertTrue(network.authorizations.isEmpty())
    }

    @Test
    fun `a refused username or password is offered once, then reported`() = runBlocking {
        val network = StubNetwork { guarded(Reply.feed(maple)) }
        val wrong = OpdsSignIn(confirmedFor = OpdsOrigin.of(network.url())!!, username = "reader", password = "guess")
        assertEquals(OpdsError.SignInRequired(), assertThrowing<OpdsError> { network.client().feed(network.url(), wrong) })
        assertEquals(listOf("reader:guess", null), network.credentials)
    }

    // Android's own: `URLSession` answers Digest for the Swift client.

    @Test
    fun `a Digest challenge is answered with a hash of the password, never the password`() = runBlocking {
        val network = StubNetwork { guarded(Reply.feed(maple), StubNetwork.DIGEST) }
        val feed = network.client().feed(network.url("/opds?shelf=new"), signIn(network))
        assertEquals("Maple Street Library", feed.title)
        // The stub worked the answer out for itself, and it is to that password.
        assertEquals(listOf("reader:maple-street"), network.credentials)
        val answer = network.answers.single()
        assertTrue(answer, answer.startsWith("Digest "))
        assertTrue(answer, answer.contains("uri=\"/opds?shelf=new\""))
        assertFalse(answer.contains("maple-street"))
        assertTrue(network.authorizations.isEmpty())

        val refusing = StubNetwork { guarded(Reply.feed(maple), StubNetwork.DIGEST) }
        val wrong = OpdsSignIn(confirmedFor = OpdsOrigin.of(refusing.url())!!, username = "reader", password = "guess")
        assertEquals(OpdsError.SignInRequired(), assertThrowing<OpdsError> { refusing.client().feed(refusing.url(), wrong) })
        assertEquals(listOf("reader:guess", null), refusing.credentials)
    }

    @Test
    fun `a server that offers Basic and Digest is answered with Digest`() = runBlocking {
        val network = StubNetwork { guarded(Reply.feed(maple), StubNetwork.EITHER) }
        network.client().feed(network.url(), signIn(network))
        assertEquals(listOf("reader:maple-street"), network.credentials)
        assertTrue(network.answers.single().startsWith("Digest "))
    }

    /** A server that challenges with [challenge] every time, and gives [granted] to the answer [accepts] says is right. */
    private fun challenging(challenge: String, accepts: (String) -> Boolean = { false }) = StubNetwork { request ->
        val answer = request.header("Authorization")
        if (answer != null && accepts(answer)) {
            Reply.feed(maple)
        } else {
            Reply.Respond(status = 401, headers = mapOf("WWW-Authenticate" to challenge))
        }
    }

    /**
     * OkHttp throws for a header value outside printable ASCII, so a
     * Digest answer that would carry one is refused in words, and nothing
     * is sent: a realm, a nonce or an opaque the server wrote that way, or
     * a username outside ASCII to a server that has not said it takes UTF-8.
     */
    @Test
    fun `a Digest sign-in a header cannot carry is refused as unsupported, not thrown`() = runBlocking {
        val challenges = listOf(
            "Digest realm=\"Bibliothèque\", nonce=\"abc\", qop=\"auth\"",
            "Digest realm=\"Stub\", nonce=\"abç\", qop=\"auth\"",
            "Digest realm=\"Stub\", nonce=\"abc\", qop=\"auth\", opaque=\"o\u0001p\"",
        )
        for (challenge in challenges) {
            val network = challenging(challenge)
            assertEquals(
                challenge, OpdsError.UnsupportedSignIn(), assertThrowing<OpdsError>(challenge) { network.client().feed(network.url(), signIn(network)) },
            )
            assertTrue(challenge, network.authorizations.isEmpty())
        }

        val network = challenging("Digest realm=\"Stub\", nonce=\"abc\", qop=\"auth\"")
        val accented = OpdsSignIn(confirmedFor = OpdsOrigin.of(network.url())!!, username = "josé", password = "maple-street")
        assertEquals(OpdsError.UnsupportedSignIn(), assertThrowing<OpdsError> { network.client().feed(network.url(), accented) })
        assertTrue(network.authorizations.isEmpty())
    }

    /** RFC 7616 §3.4: a username a quoted string cannot carry goes as `username*`, to a server that takes UTF-8. */
    @Test
    fun `a username outside ASCII signs in to a Digest catalog that takes UTF-8`() = runBlocking {
        val network = challenging("Digest realm=\"Stub\", nonce=\"abc\", qop=\"auth\", algorithm=SHA-256, charset=UTF-8") {
            it.contains("username*=UTF-8''jos%C3%A9")
        }
        val accented = OpdsSignIn(confirmedFor = OpdsOrigin.of(network.url())!!, username = "josé", password = "maple-street")
        assertEquals("Maple Street Library", network.client().feed(network.url(), accented).title)
        val sent = network.authorizations.single()
        assertFalse(sent, sent.contains("username=\""))
    }

    /** Basic sends the username and password as Base64 of their UTF-8, which any header carries. */
    @Test
    fun `a username and password outside ASCII sign in by Basic, answered or sent unasked`() = runBlocking {
        val network = StubNetwork {
            Reply.Challenge(StubNetwork.BASIC) { username, password ->
                if (username == "josé" && password == "contraseña") Reply.feed(maple) else Reply.Respond(status = 403)
            }
        }
        val accented = OpdsSignIn(confirmedFor = OpdsOrigin.of(network.url())!!, username = "josé", password = "contraseña")
        assertEquals("Maple Street Library", network.client().feed(network.url(), accented).title)
        assertEquals(listOf("josé:contraseña"), network.credentials)

        val header = OpdsCredentialPolicy.basic("josé", "contraseña")
        val unasked = challenging("Basic realm=\"Stub\"") { it == header }
        val sentUnasked = OpdsSignIn(
            confirmedFor = OpdsOrigin.of(unasked.url())!!, username = "josé", password = "contraseña", scheme = SignInScheme.BASIC_HEADER,
        )
        assertEquals("Maple Street Library", unasked.client().feed(unasked.url(), sentUnasked).title)
        assertEquals(listOf(header), unasked.authorizations)
    }

    // The same-origin rule

    /**
     * A cover, a book and a feed, each on a host the reader did not add and
     * each asking for a password: none gets one.
     */
    @Test
    fun `another host that challenges is sent nothing`() = runBlocking {
        for (kind in listOf("cover", "book", "feed")) {
            for (method in listOf(StubNetwork.BASIC, StubNetwork.DIGEST)) {
                val network = StubNetwork { guarded(Reply.feed(maple), method) }
                val client = network.client()
                val elsewhere = network.url("/thing", host = "cdn")
                val confirmed = signIn(network)
                val error = withTemporaryDirectory("opds") { folder ->
                    val file = File(folder, "book.epub")
                    val thrown = assertThrowing<OpdsError> {
                        when (kind) {
                            "cover" -> client.image(elsewhere, confirmed)
                            "book" -> client.download(elsewhere, confirmed, file)
                            else -> client.feed(elsewhere, confirmed)
                        }
                    }
                    assertFalse(file.exists())
                    thrown
                }
                assertEquals(kind, OpdsError.SignInRequired(), error)
                assertTrue("$kind: ${network.credentials}", network.credentials.all { it == null })
                assertFalse(network.credentials.isEmpty())
                assertTrue(network.authorizations.isEmpty())
            }
        }
    }

    @Test
    fun `the same host over the other scheme, or on another port, is another origin`() = runBlocking {
        val network = StubNetwork { guarded(Reply.feed(maple)) }
        val client = network.client()
        val confirmed = signIn(network)
        val plain = network.url(scheme = "http")
        val otherPort = URI("https://${network.host()}:8443/opds")
        for (elsewhere in listOf(plain, otherPort)) {
            assertEquals(OpdsError.SignInRequired(), assertThrowing<OpdsError> { client.feed(elsewhere, confirmed) })
        }
        assertTrue(network.credentials.all { it == null })
        assertEquals(2, network.credentials.size)
    }

    @Test
    fun `a redirect to another host drops the sign-in`() = runBlocking {
        val network = StubNetwork { request ->
            val host = request.url.host
            if (host.startsWith("library")) {
                guarded(Reply.Redirect("https://${host.replace("library", "cdn")}/opds"))
            } else {
                guarded(Reply.feed(maple))
            }
        }
        assertEquals(
            OpdsError.SignInRequired(),
            assertThrowing<OpdsError> { network.client().feed(network.url(), signIn(network)) },
        )
        // The catalog's own host was answered; the host it redirected to was not.
        val answers = network.events.filterIsInstance<Event.Answered>().map {
            "${URI(it.url).host.take(3)}:${it.username ?: "-"}"
        }
        assertEquals(listOf("lib:reader", "cdn:-"), answers)
        // And nothing carried the answer across: the request the redirect made had no header.
        assertEquals(listOf(null, null), network.events.filterIsInstance<Event.Request>().map { it.authorization })
    }

    /**
     * For the catalog whose 401 is an Authentication Document: the header is
     * set unasked, so the rule has to be kept by hand.
     */
    @Test
    fun `the unasked Basic header goes to the catalog's origin, survives a redirect within it, and stops at its edge`() = runBlocking {
        val network = StubNetwork { request ->
            val host = request.url.host
            when (request.url.encodedPath) {
                "/opds" -> Reply.Redirect("https://$host/catalog")
                "/away" -> Reply.Redirect("https://${host.replace("library", "cdn")}/landed")
                else -> Reply.feed(maple)
            }
        }
        val client = network.client()
        val unasked = OpdsSignIn(
            confirmedFor = OpdsOrigin.of(network.url())!!, username = "reader", password = "maple-street",
            scheme = SignInScheme.BASIC_HEADER,
        )
        val header = "Basic cmVhZGVyOm1hcGxlLXN0cmVldA=="

        client.feed(network.url("/opds"), unasked)
        assertEquals(
            listOf<Event>(
                Event.Request(network.url("/opds").toString(), header),
                Event.Request(network.url("/catalog").toString(), header),
            ),
            network.events,
        )

        client.feed(network.url("/away"), unasked)
        assertEquals(Event.Request(network.url("/landed", host = "cdn").toString(), null), network.events.last())

        client.image(network.url("/cover.png", host = "cdn"), unasked)
        assertEquals(Event.Request(network.url("/cover.png", host = "cdn").toString(), null), network.events.last())

        // And with no sign-in confirmed, nothing sets it at all.
        client.feed(network.url("/catalog"), signIn = null)
        assertEquals(Event.Request(network.url("/catalog").toString(), null), network.events.last())
    }

    // Paging and search

    @Test
    fun `pages are followed by their next links until one has none`() = runBlocking {
        val network = StubNetwork { request ->
            when (request.url.encodedQuery) {
                null -> Reply.feed("feed: New\nnext: ?page=2\nbook: One | /b/1.epub | application/epub+zip")
                "page=2" -> Reply.feed("feed: New\nnext: /opds?page=3\nbook: Two | /b/2.epub | application/epub+zip")
                else -> Reply.feed("feed: New\nbook: Three | /b/3.epub | application/epub+zip")
            }
        }
        val client = network.client()
        val titles = ArrayList<String>()
        var page: URI? = network.url()
        while (page != null) {
            val feed = client.feed(page, signIn = null)
            titles += feed.entries.map { it.title }
            page = feed.next
        }
        assertEquals(listOf("One", "Two", "Three"), titles)
        assertEquals(
            listOf(network.url().toString(), network.url("/opds?page=2").toString(), network.url("/opds?page=3").toString()),
            network.requested,
        )
    }

    @Test
    fun `a templated search link is filled in without asking the catalog anything`() = runBlocking {
        val network = StubNetwork { Reply.feed(maple) }
        val url = network.client().searchUrl(
            OpdsSearchLink.Template("/opds/search{?query}", network.url()), query = "time machine", signIn = null,
        )
        assertEquals(network.url("/opds/search?query=time%20machine"), url)
        assertTrue(network.requested.isEmpty())
    }

    @Test
    fun `an OpenSearch description is fetched once, and its template read against its own address`() = runBlocking {
        val network = StubNetwork { respond(body = "template: results?q={searchTerms}") }
        val client = network.client()
        val link = OpdsSearchLink.Description(network.url("/opds/meta/opensearch.xml"))
        val first = client.searchUrl(link, query = "alice", signIn = null)
        val second = client.searchUrl(link, query = "dracula", signIn = null)
        assertEquals(network.url("/opds/meta/results?q=alice"), first)
        assertEquals(network.url("/opds/meta/results?q=dracula"), second)
        assertEquals(listOf(network.url("/opds/meta/opensearch.xml").toString()), network.requested)
    }

    @Test
    fun `a description with no catalog template, or a template with no place for the words, is no search`() = runBlocking {
        val network = StubNetwork { respond(body = "<html>Search</html>") }
        val client = network.client()
        assertEquals(
            OpdsError.NotACatalog(),
            assertThrowing<OpdsError> { client.searchUrl(OpdsSearchLink.Description(network.url("/os.xml")), "x", null) },
        )
        assertEquals(
            OpdsError.NotACatalog(),
            assertThrowing<OpdsError> {
                client.searchUrl(OpdsSearchLink.Template("/search?q=fixed", network.url()), "x", null)
            },
        )
    }

    // Reading

    @Test
    fun `only web addresses are ever asked`() = runBlocking {
        val network = StubNetwork { Reply.feed(maple) }
        val client = network.client()
        for (address in listOf("file:///etc/passwd", "ftp://${network.host()}/opds", "data:text/plain,feed")) {
            val url = URI(address)
            assertEquals(OpdsError.NotACatalog(), assertThrowing<OpdsError> { client.feed(url, signIn = null) })
            assertEquals(OpdsError.NotACatalog(), assertThrowing<OpdsError> { client.image(url, signIn = null) })
            withTemporaryDirectory("opds") { folder ->
                assertEquals(
                    OpdsError.NotABook(),
                    assertThrowing<OpdsError> { client.download(url, signIn = null, destination = File(folder, "x.epub")) },
                )
            }
        }
        assertTrue(network.requested.isEmpty())
    }

    @Test
    fun `a redirect to something that is not a web address is not followed`() = runBlocking {
        for (target in listOf("file:///etc/passwd", "intent://example#Intent;end", "content://media/1")) {
            val network = StubNetwork { Reply.Redirect(target) }
            // The redirect itself is the answer, and it is not a catalog;
            // what matters is that nothing was read from where it pointed.
            assertEquals(
                target, OpdsError.NotACatalog(),
                assertThrowing<OpdsError> { network.client(deadlineMillis = 1_000).feed(network.url(), signIn = null) },
            )
            assertEquals(listOf(network.url().toString()), network.requested)
        }
    }

    /** Android's own: OkHttp's following is off, so the end of a loop is this client's to find. */
    @Test
    fun `a catalog that redirects for ever is given up on`() = runBlocking {
        val turns = AtomicInteger()
        val network = StubNetwork { Reply.Redirect("/opds?turn=${turns.incrementAndGet()}") }
        assertEquals(OpdsError.NotACatalog(), assertThrowing<OpdsError> { network.client().feed(network.url(), null) })
        assertEquals(21, network.requested.size)
    }

    @Test
    fun `a feed larger than a feed may be is refused part-way`() = runBlocking {
        val network = StubNetwork { Reply.feed("feed: Big\n" + "nav: A | /a\n".repeat(5000)) }
        assertEquals(
            OpdsError.TooLarge(),
            assertThrowing<OpdsError> { network.client(feedLimit = 4096).feed(network.url(), signIn = null) },
        )
    }

    @Test
    fun `what answers and is not a feed is not a catalog, a server's own failure is said as one`() = runBlocking {
        val html = StubNetwork { respond(type = "text/html", body = "<html/>") }
        assertEquals(OpdsError.NotACatalog(), assertThrowing<OpdsError> { html.client().feed(html.url(), null) })
        val missing = StubNetwork { respond(status = 404) }
        assertEquals(OpdsError.NotACatalog(), assertThrowing<OpdsError> { missing.client().feed(missing.url(), null) })
        val broken = StubNetwork { respond(status = 502) }
        assertEquals(OpdsError.Server(502), assertThrowing<OpdsError> { broken.client().feed(broken.url(), null) })
    }

    // Downloading

    private val zip = byteArrayOf(0x50, 0x4B, 0x03, 0x04) + "mimetypeapplication/epub+zip".encodeToByteArray()

    @Test
    fun `a book is fetched to the file asked for, with the sign-in its catalog's challenge is owed`() = runBlocking {
        val network = StubNetwork {
            guarded(Reply.Respond(headers = mapOf("Content-Type" to "application/epub+zip"), body = zip))
        }
        withTemporaryDirectory("opds") { folder ->
            val file = File(File(folder, "nested"), "Alice.epub")
            val reports = java.util.Collections.synchronizedList(ArrayList<Double>())
            network.client().download(network.url("/books/alice.epub"), signIn(network), file) { reports.add(it) }
            assertTrue(file.readBytes().contentEquals(zip))
            assertEquals(listOf("reader:maple-street"), network.credentials)
            assertEquals(1.0, reports.last(), 0.0)
            assertEquals(listOf("Alice.epub"), file.parentFile.list()?.toList())
        }
    }

    @Test
    fun `a download that is not a ZIP, or not there, leaves no file`() = runBlocking {
        withTemporaryDirectory("opds") { folder ->
            val file = File(folder, "book.epub")
            val page = StubNetwork { respond(type = "text/html", body = "<html>Sign in</html>") }
            assertEquals(OpdsError.NotABook(), assertThrowing<OpdsError> { page.client().download(page.url(), null, file) })
            val missing = StubNetwork { Reply.Respond(status = 404, body = zip) }
            assertEquals(
                OpdsError.NotABook(), assertThrowing<OpdsError> { missing.client().download(missing.url(), null, file) },
            )
            val broken = StubNetwork { respond(status = 503) }
            assertEquals(
                OpdsError.Server(503), assertThrowing<OpdsError> { broken.client().download(broken.url(), null, file) },
            )
            val down = StubNetwork { Reply.Unreachable }
            assertEquals(OpdsError.Unreachable(), assertThrowing<OpdsError> { down.client().download(down.url(), null, file) })
            assertFalse(file.exists())
            assertTrue("nothing half-arrived is left either", folder.list().isNullOrEmpty())
        }
    }

    /**
     * Swift's client says `.cancelled`. Here a cancelled caller is cancelled,
     * as any coroutine is, and the app's catalog list names that ending.
     */
    @Test
    fun `a cancelled download is cancelled, and leaves no file`() = runBlocking {
        val network = StubNetwork { Reply.Hang }
        withTemporaryDirectory("opds") { folder ->
            val file = File(folder, "book.epub")
            val client = network.client()
            val download = CoroutineScope(Dispatchers.Default).async { client.download(network.url(), null, file) }
            delay(200)
            // Joined, and soon: the download has to hear that it was stopped,
            // not sit out the server's silence.
            withTimeout(5_000) { download.cancelAndJoin() }
            assertTrue(download.isCancelled)
            assertFalse(file.exists())
            assertTrue(folder.list().isNullOrEmpty())
        }
    }
}
