package com.benjaminissa.issareader.app.catalogs

import com.benjaminissa.issareader.app.TestMedia
import com.benjaminissa.issareader.app.local.LocalLibrary
import com.benjaminissa.issareader.app.temporaryDirectory
import com.benjaminissa.issareader.core.opds.CatalogStore
import kotlinx.coroutines.CoroutineScope
import okhttp3.Headers.Companion.toHeaders
import okhttp3.Interceptor
import okhttp3.MediaType.Companion.toMediaTypeOrNull
import okhttp3.OkHttpClient
import okhttp3.Protocol
import okhttp3.Request
import okhttp3.Response
import okhttp3.ResponseBody.Companion.toResponseBody
import java.io.File
import java.io.IOException
import java.net.ConnectException
import java.net.URI
import java.net.UnknownHostException
import java.util.Base64
import java.util.UUID
import java.util.concurrent.ConcurrentHashMap

/**
 * A catalog that is not there, for the app's catalog tests: the same idea as
 * `:core`'s `StubNetwork`, which this module's tests cannot reach.
 *
 * An OkHttp interceptor, so the library under test talks through its real
 * client; the stub answers by a rule the test writes, can challenge for a
 * password, and keeps a record of every request and every answer to a
 * challenge. A challenge is a 401 with `WWW-Authenticate`, and its answer the
 * request that comes back for the same address with `Authorization` set:
 * that one is logged as the answer, not as a request of its own. Each test
 * makes its own stub, whose host carries its id; one transport reaches every
 * stub by that id, so a catalog can point a book at another stub's host.
 */
class CatalogStub(private val handler: (Request) -> Reply) {
    sealed interface Reply {
        class Respond(val status: Int = 200, val type: String = "application/atom+xml", val body: ByteArray = ByteArray(0)) : Reply

        data object Unreachable : Reply

        /** Nothing comes back until the request is cancelled. */
        data object Hang : Reply

        /** Asks for a password; the right one gets [granted], anything else a 401. */
        class Guarded(val username: String, val password: String, val granted: ByteArray, val type: String = "application/atom+xml") : Reply

        companion object {
            fun feed(xml: String): Reply = Respond(body = xml.encodeToByteArray())
        }
    }

    val id: String = UUID.randomUUID().toString().take(8).lowercase()

    private val lock = Any()
    private val log = ArrayList<Entry>()
    private val pending = HashMap<String, Asked>()

    private sealed interface Entry {
        class Requested(val url: String, val authorization: String?) : Entry
        class Challenged : Entry {
            var answer: String = "-"
        }
    }

    private class Asked(val guarded: Reply.Guarded, val slot: Entry.Challenged)

    init {
        stubs[id] = this
    }

    val host: String get() = "library-$id.opds.test"

    fun url(path: String = "/opds", scheme: String = "https"): URI = URI("$scheme://$host$path")

    /** The addresses requested, in order. */
    val requested: List<String> get() = synchronized(lock) { log.filterIsInstance<Entry.Requested>().map { it.url } }

    /** Every credential a challenge was answered with, `-` where none was. */
    val credentials: List<String> get() = synchronized(lock) { log.filterIsInstance<Entry.Challenged>().map { it.answer } }

    /** Every `Authorization` header a request set for itself, unasked. */
    val authorizations: List<String>
        get() = synchronized(lock) { log.filterIsInstance<Entry.Requested>().mapNotNull { it.authorization } }

    private fun answer(chain: Interceptor.Chain): Response {
        val request = chain.request()
        val url = request.url.toString()
        val authorization = request.header("Authorization")
        val asked = synchronized(lock) { if (authorization != null) pending.remove(url) else null }
        if (asked != null && authorization != null) {
            val pair = String(Base64.getDecoder().decode(authorization.removePrefix("Basic ")))
            synchronized(lock) { asked.slot.answer = pair }
            val guarded = asked.guarded
            return if (pair == "${guarded.username}:${guarded.password}") {
                respond(chain, 200, guarded.type, guarded.granted)
            } else {
                respond(chain, 401, "text/plain", "Sign in.".encodeToByteArray())
            }
        }
        synchronized(lock) { log.add(Entry.Requested(url, authorization)) }
        return when (val reply = handler(request)) {
            is Reply.Respond -> respond(chain, reply.status, reply.type, reply.body)
            Reply.Unreachable -> throw ConnectException("Connection refused")
            Reply.Hang -> {
                while (!chain.call().isCanceled()) Thread.sleep(5)
                throw IOException("Canceled")
            }
            is Reply.Guarded -> {
                synchronized(lock) {
                    val slot = Entry.Challenged()
                    log.add(slot)
                    pending[url] = Asked(reply, slot)
                }
                respond(chain, 401, "text/plain", "Sign in.".encodeToByteArray())
            }
        }
    }

    private fun respond(chain: Interceptor.Chain, status: Int, type: String, body: ByteArray): Response {
        val headers = HashMap<String, String>()
        headers["Content-Type"] = type
        if (status == 401) headers["WWW-Authenticate"] = "Basic realm=\"Stub\""
        return Response.Builder()
            .request(chain.request())
            .protocol(Protocol.HTTP_1_1)
            .code(status)
            .message("")
            .headers(headers.toHeaders())
            .body(body.toResponseBody(type.toMediaTypeOrNull()))
            .build()
    }

    /**
     * A local library whose catalogs talk to the stubs and nothing else,
     * with its own folders under a temporary directory.
     */
    fun library(scope: CoroutineScope): Pair<LocalLibrary, File> {
        val base = temporaryDirectory("issa-catalogs")
        base.mkdirs()
        val catalogs = CatalogLibrary(
            store = CatalogStore(File(base, "Catalogs"), CatalogLibrary.MemorySecrets()),
            http = http,
            scratch = File(base, "Downloads"),
            scope = scope,
        )
        val library = LocalLibrary(
            root = File(base, "Local"),
            storeDirectory = File(base, "Store"),
            scope = scope,
            mediaSupport = TestMedia,
            contentResolver = null,
            catalogs = catalogs,
        )
        library.addedHoldMillis = 10
        return library to base
    }

    companion object {
        private val stubs = ConcurrentHashMap<String, CatalogStub>()

        /** The one transport: a request goes to the stub its host names, and nowhere when it names none. */
        val http: OkHttpClient = OkHttpClient.Builder()
            .addInterceptor { chain ->
                // `library-1a2b3c4d.opds.test`: the id is between the first
                // hyphen and the first dot.
                val host = chain.request().url.host
                val stub = stubs[host.substringAfter('-', "").substringBefore('.')]
                    ?: throw UnknownHostException(host)
                stub.answer(chain)
            }
            .build()

        /** An acquisition feed of one book, offered as an EPUB at [href]. */
        fun oneBook(id: String = "urn:test:alice", title: String = "Alice's Adventures in Wonderland", href: String): String =
            """
            <feed xmlns="http://www.w3.org/2005/Atom"><title>Shelf</title>
              <entry><id>$id</id><title>$title</title><author><name>Lewis Carroll</name></author>
                <link rel="http://opds-spec.org/acquisition/open-access" type="application/epub+zip" href="$href"/>
              </entry>
            </feed>
            """.trimIndent()
    }
}
