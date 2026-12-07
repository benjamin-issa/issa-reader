package com.benjaminissa.issareader.app.ui.fixture

import com.benjaminissa.issareader.app.TestMedia
import com.benjaminissa.issareader.app.catalogs.CatalogLibrary
import com.benjaminissa.issareader.app.local.LocalLibrary
import com.benjaminissa.issareader.core.opds.CatalogStore
import com.benjaminissa.issareader.core.opds.OpdsCatalog
import com.benjaminissa.issareader.testing.Fixtures
import kotlinx.coroutines.CoroutineScope
import okhttp3.Headers.Companion.toHeaders
import okhttp3.HttpUrl
import okhttp3.Interceptor
import okhttp3.MediaType.Companion.toMediaTypeOrNull
import okhttp3.OkHttpClient
import okhttp3.Protocol
import okhttp3.Response
import okhttp3.ResponseBody.Companion.toResponseBody
import java.io.File
import java.net.ConnectException
import java.net.URI
import java.util.Base64
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit

/**
 * Catalogs for the layout sweep and the screens' tests, without a network:
 * the twin of the iPhone's `CatalogFixture`, answering the same addresses with
 * the same shelves, so the two sweeps' sheets show the same rows.
 *
 * - `https://catalog.issa-fixture.test/opds`: open. Folders, a page of books
 *   of every kind the format rule sorts, a second page, and search.
 * - `https://signin.issa-fixture.test/opds`: the same, behind a Basic
 *   challenge.
 * - `http://192.168.1.10:8080/opds`: the same again, behind a Basic
 *   challenge, over plain HTTP. Nothing answers HTTPS there, as on a home
 *   network.
 * - `https://notcatalog.issa-fixture.test`: a web page.
 *
 * Anything else is refused, as a host that is not there is. The one book
 * that downloads is the read-along the suites already carry
 * (`readalong.epub`), unless a test's library asks for another
 * (`alsoServes`). Covers are 404 on purpose, as the Storyteller fixture's
 * are: every row then draws its placeholder, and two runs produce the same
 * pixels.
 */
object CatalogFixture {
    val OPEN = URI("https://catalog.issa-fixture.test/opds")

    /** The design's own example of a catalog on a home network. */
    val HOME = URI("http://192.168.1.10:8080/opds")
    val MEMBERS = URI("https://signin.issa-fixture.test/opds")
    const val USERNAME = "reader"
    const val PASSWORD = "maple-street"

    /** A transport whose every request is answered here, never the network. */
    val http: OkHttpClient = OkHttpClient.Builder().addInterceptor { chain -> answer(chain) }.build()

    /**
     * A local library of a test's own, whose catalogs talk to this fixture.
     *
     * @param planted how many catalogs are on the list to begin with: none,
     *   one (the open one), two (that, and the home one on plain HTTP that
     *   asks for a sign-in) or three (those, and one over HTTPS that asks for
     *   a sign-in: a first, a middle and a last row).
     * @param password what is kept for the catalogs that sign in; a wrong one
     *   makes their first page ask again.
     * @param alsoServes books on the shelf whose files this library's
     *   catalogs serve as well, by the shelf's id for them (`alice`): for a
     *   test that downloads a row other than the first. The sweep's
     *   libraries serve only the first, so its failed download stays one.
     * @param signInHeld holds every signed-in request to the home catalog
     *   until it is counted down: a sign-in still on its way.
     */
    fun library(
        base: File,
        scope: CoroutineScope,
        planted: Int,
        password: String = PASSWORD,
        alsoServes: Set<String> = emptySet(),
        signInHeld: CountDownLatch? = null,
    ): LocalLibrary {
        val store = CatalogStore(File(base, "Catalogs"), CatalogLibrary.MemorySecrets())
        if (planted >= 1) store.add(OpdsCatalog(name = "Maple Street Library", url = OPEN))
        if (planted >= 2) {
            store.add(
                OpdsCatalog(
                    name = "Home Shelf", url = HOME, needsSignIn = true, username = USERNAME,
                    signInScheme = OpdsCatalog.SignInScheme.CHALLENGE,
                ),
                password = password,
            )
        }
        if (planted >= 3) {
            store.add(
                OpdsCatalog(
                    name = "Members' Reading Room", url = MEMBERS, needsSignIn = true, username = USERNAME,
                    signInScheme = OpdsCatalog.SignInScheme.CHALLENGE,
                ),
                password = password,
            )
        }
        val transport = if (alsoServes.isEmpty() && signInHeld == null) {
            http
        } else {
            OkHttpClient.Builder().addInterceptor { chain -> answer(chain, alsoServes, signInHeld) }.build()
        }
        val catalogs = CatalogLibrary(store = store, http = transport, scratch = File(base, "Downloads"), scope = scope)
        return LocalLibrary(
            root = File(base, "Local"),
            storeDirectory = File(base, "Store"),
            scope = scope,
            mediaSupport = TestMedia,
            contentResolver = null,
            catalogs = catalogs,
        ).also { it.addedHoldMillis = 10 }
    }

    // Routing

    private fun answer(chain: Interceptor.Chain, alsoServes: Set<String> = emptySet(), signInHeld: CountDownLatch? = null): Response {
        val url = chain.request().url
        val signedIn = chain.request().header("Authorization") ==
            "Basic " + Base64.getEncoder().encodeToString("$USERNAME:$PASSWORD".encodeToByteArray())
        val isHome = url.host == "192.168.1.10" && url.port == 8080
        if (signInHeld != null && isHome && signedIn) signInHeld.await(60, TimeUnit.SECONDS)
        return when {
            url.scheme == "https" && url.host == "catalog.issa-fixture.test" -> page(chain, url, "Maple Street Library", alsoServes)
            url.scheme == "https" && url.host == "signin.issa-fixture.test" ->
                if (signedIn) page(chain, url, "Members' Reading Room", alsoServes) else challenge(chain)
            url.scheme == "http" && isHome -> if (signedIn) page(chain, url, "Home Shelf", alsoServes) else challenge(chain)
            url.scheme == "https" && url.host == "notcatalog.issa-fixture.test" ->
                respond(chain, 200, "text/html", "<html><body>Hello</body></html>".encodeToByteArray())
            else -> throw ConnectException("Connection refused")
        }
    }

    private const val ATOM = "application/atom+xml;profile=opds-catalog"

    private fun page(chain: Interceptor.Chain, url: HttpUrl, catalog: String, alsoServes: Set<String>): Response {
        val book = url.encodedPath.removePrefix("/opds/books/").removeSuffix(".epub")
        if (url.encodedPath == "/opds/books/$book.epub" && book in alsoServes) {
            return respond(chain, 200, "application/epub+zip", Fixtures.epub("$book.epub").readBytes())
        }
        return page(chain, url, catalog)
    }

    private fun page(chain: Interceptor.Chain, url: HttpUrl, catalog: String): Response = when (url.encodedPath) {
        "/opds", "/opds/" -> respond(chain, 200, ATOM, root(catalog).encodeToByteArray())
        "/opds/all" -> respond(chain, 200, ATOM, books("All Books", shelf, next = "/opds/more").encodeToByteArray())
        "/opds/more" -> respond(chain, 200, ATOM, books("All Books", secondShelf, next = null).encodeToByteArray())
        "/opds/search" -> {
            val words = url.queryParameter("q")?.lowercase() ?: ""
            val found = (shelf + secondShelf).filter { it.title.lowercase().contains(words) }
            respond(chain, 200, ATOM, books("Results", found, next = null).encodeToByteArray())
        }
        "/opds/books/patient-record.epub" ->
            respond(chain, 200, "application/epub+zip", Fixtures.epub("readalong.epub").readBytes())
        else -> respond(chain, 404, "text/plain", "Not in this catalog.".encodeToByteArray())
    }

    private fun challenge(chain: Interceptor.Chain): Response = respond(chain, 401, "text/plain", "Sign in.".encodeToByteArray())

    private fun respond(chain: Interceptor.Chain, status: Int, type: String, body: ByteArray): Response {
        val headers = HashMap<String, String>()
        headers["Content-Type"] = type
        if (status == 401) headers["WWW-Authenticate"] = "Basic realm=\"Fixture\""
        return Response.Builder()
            .request(chain.request())
            .protocol(Protocol.HTTP_1_1)
            .code(status)
            .message("")
            .headers(headers.toHeaders())
            .body(body.toResponseBody(type.toMediaTypeOrNull()))
            .build()
    }

    // The catalog

    /** @param offer `rel|type|href`, as the feed is to offer it. */
    private class Book(val id: String, val title: String, val author: String, val summary: String, val offer: String)

    private val shelf = listOf(
        Book(
            "patient-record", "The Patient Record of the Days", "A. Fixture",
            "An invented read-along, short enough to download in a test.",
            "http://opds-spec.org/acquisition/open-access|application/epub+zip|books/patient-record.epub",
        ),
        Book(
            "alice", "Alice's Adventures in Wonderland", "Lewis Carroll",
            "Alice follows a white rabbit down a hole and into Wonderland.",
            "http://opds-spec.org/acquisition|application/epub+zip|books/alice.epub",
        ),
        Book(
            "dracula", "Dracula", "Bram Stoker",
            "Jonathan Harker's journal, and what came of his visit to Transylvania.",
            "http://opds-spec.org/acquisition/open-access|application/pdf|books/dracula.pdf",
        ),
        Book(
            "peter-and-wendy", "Peter and Wendy", "J. M. Barrie",
            "The boy who would not grow up.",
            "http://opds-spec.org/acquisition/borrow|application/epub+zip|borrow/peter-and-wendy",
        ),
    )

    private val secondShelf = listOf(
        Book(
            "time-machine", "The Time Machine", "H. G. Wells",
            "A Victorian inventor travels to the year 802,701.",
            "http://opds-spec.org/acquisition|application/epub+zip|books/time-machine.epub",
        ),
        Book(
            "frankenstein", "Frankenstein; or, The Modern Prometheus", "Mary Shelley",
            "A young scientist makes a creature, and abandons it.",
            "http://opds-spec.org/acquisition|application/x-mobipocket-ebook|books/frankenstein.mobi",
        ),
    )

    private fun root(title: String): String =
        """
        <?xml version="1.0" encoding="UTF-8"?>
        <feed xmlns="http://www.w3.org/2005/Atom">
          <id>urn:fixture:root</id>
          <title>$title</title>
          <link rel="search" href="/opds/search?q={searchTerms}" type="application/atom+xml"/>
          <entry>
            <id>urn:fixture:all</id>
            <title>All Books</title>
            <content type="text">Every book in the library, by title.</content>
            <link rel="subsection" href="/opds/all" type="application/atom+xml;profile=opds-catalog;kind=acquisition"/>
          </entry>
          <entry>
            <id>urn:fixture:more</id>
            <title>New Arrivals</title>
            <content type="text">Added this month.</content>
            <link rel="subsection" href="/opds/more" type="application/atom+xml;profile=opds-catalog;kind=acquisition"/>
          </entry>
        </feed>
        """.trimIndent()

    private fun books(title: String, books: List<Book>, next: String?): String {
        val entries = books.joinToString("\n") { book ->
            val offer = book.offer.split('|')
            """
              <entry>
                <id>urn:fixture:book:${book.id}</id>
                <title>${book.title}</title>
                <author><name>${book.author}</name></author>
                <summary>${book.summary}</summary>
                <link rel="${offer[0]}" type="${offer[1]}" href="/opds/${offer[2]}"/>
              </entry>
            """.trimIndent()
        }
        val more = next?.let { "<link rel=\"next\" href=\"$it\" type=\"application/atom+xml\"/>" } ?: ""
        return """
<?xml version="1.0" encoding="UTF-8"?>
<feed xmlns="http://www.w3.org/2005/Atom">
  <id>urn:fixture:$title</id>
  <title>$title</title>
  <link rel="search" href="/opds/search?q={searchTerms}" type="application/atom+xml"/>
  $more
$entries
</feed>
        """.trim()
    }
}
