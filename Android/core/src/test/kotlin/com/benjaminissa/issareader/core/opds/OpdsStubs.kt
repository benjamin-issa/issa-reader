package com.benjaminissa.issareader.core.opds

import com.benjaminissa.issareader.core.auth.TokenPersisting
import okhttp3.Headers
import okhttp3.Interceptor
import okhttp3.MediaType.Companion.toMediaTypeOrNull
import okhttp3.OkHttpClient
import okhttp3.Protocol
import okhttp3.Request
import okhttp3.Response
import okhttp3.ResponseBody.Companion.toResponseBody
import java.io.IOException
import java.net.ConnectException
import java.net.URI
import java.security.MessageDigest
import java.util.Base64
import java.util.UUID

/**
 * Catalogs that are not there, for the client's tests.
 *
 * An OkHttp interceptor that answers in place of the network, so the client
 * under test is the real one: its own following of redirects, its own
 * answering of challenges, and through them the credential policy. The stub
 * can do what a server does that matters here — challenge for a password
 * and see what comes back, redirect, refuse the connection — and it writes
 * down every request and every answer to a challenge, which is what the
 * tests assert on: not that a feed arrived, but what was sent to get it.
 *
 * Swift's stub is a `URLProtocol`, which is handed a challenge's answer as a
 * credential. Here a challenge is what it is on the wire, a 401 with a
 * `WWW-Authenticate` header, and its answer is the request that comes back
 * for the same address with `Authorization` set. That request is logged as
 * the answer, not as a request of its own, so `requested` counts what Swift's
 * does; a challenge nothing came back for is logged as answered with nothing.
 *
 * Each test makes its own `StubNetwork`, whose hosts carry its id.
 */
class StubNetwork(private val handler: (Request) -> Reply) {
    sealed interface Reply {
        class Respond(
            val status: Int = 200,
            val headers: Map<String, String> = emptyMap(),
            val body: ByteArray = ByteArray(0),
        ) : Reply

        /** The connection is refused: no HTTP answer at all. */
        data object Unreachable : Reply

        /** Nothing comes back, ever. */
        data object Hang : Reply

        class Redirect(val target: String) : Reply

        /**
         * Asks for a password, then answers by what comes back.
         *
         * @param method [BASIC], [DIGEST], or [EITHER] for a server that
         *   offers both.
         */
        class Challenge(
            val method: String = BASIC,
            val then: (username: String?, password: String?) -> Reply,
        ) : Reply

        companion object {
            fun feed(text: String): Reply =
                Respond(headers = mapOf("Content-Type" to "application/atom+xml"), body = text.encodeToByteArray())
        }
    }

    sealed interface Event {
        /** A request reached a server, with this `Authorization` header. */
        data class Request(val url: String, val authorization: String?) : Event

        /** A challenge at this address was answered, with this credential, or left unanswered. */
        data class Answered(val url: String, val username: String?, val password: String?) : Event
    }

    val id: String = UUID.randomUUID().toString().take(8).lowercase()

    /** The passwords a Digest answer is tried against, to say which was used. */
    var knownPasswords: List<String> = listOf("maple-street", "guess")

    private val lock = Any()
    private val log = ArrayList<Entry>()
    private val pending = HashMap<String, Pending>()
    private val answerHeaders = ArrayList<String>()

    private sealed interface Entry {
        class Request(val event: Event.Request) : Entry
        class Challenge(val url: String) : Entry {
            var username: String? = null
            var password: String? = null
        }
    }

    private class Pending(val method: String, val nonce: String, val then: (String?, String?) -> Reply, val slot: Entry.Challenge)

    /** A host on this network: `library-1a2b3c4d.opds.test`. */
    fun host(label: String = "library"): String = "$label-$id.opds.test"

    fun url(path: String = "/opds", host: String = "library", scheme: String = "https"): URI =
        URI("$scheme://${host(host)}$path")

    /** A client whose every request comes here, and never the network. */
    fun client(
        decoder: OpdsDecoding = StubDecoder(),
        deadlineMillis: Long = 10_000,
        feedLimit: Int = OpdsClient.FEED_LIMIT,
    ): OpdsClient = OpdsClient(
        decoder = decoder, http = http, requestTimeoutMillis = 10_000, deadlineMillis = deadlineMillis, feedLimit = feedLimit,
    )

    /** The transport itself, for a caller that builds its own client. */
    val http: OkHttpClient = OkHttpClient.Builder().addInterceptor(Interceptor(::intercept)).build()

    val events: List<Event>
        get() = synchronized(lock) {
            log.map { entry ->
                when (entry) {
                    is Entry.Request -> entry.event
                    is Entry.Challenge -> Event.Answered(entry.url, entry.username, entry.password)
                }
            }
        }

    /** The addresses requested, in order. */
    val requested: List<String> get() = events.filterIsInstance<Event.Request>().map { it.url }

    /** Every credential a challenge was answered with; null where the client declined. */
    val credentials: List<String?>
        get() = events.filterIsInstance<Event.Answered>().map { answer -> answer.username?.let { "$it:${answer.password ?: ""}" } }

    /** Every `Authorization` header a request set for itself, unasked. */
    val authorizations: List<String> get() = events.filterIsInstance<Event.Request>().mapNotNull { it.authorization }

    /** The `Authorization` header of every answer to a challenge, as it was sent. */
    val answers: List<String> get() = synchronized(lock) { answerHeaders.toList() }

    private fun intercept(chain: Interceptor.Chain): Response {
        val request = chain.request()
        val url = request.url.toString()
        val authorization = request.header("Authorization")
        val asked = synchronized(lock) { if (authorization != null) pending.remove(url) else null }
        val reply = if (asked != null && authorization != null) {
            val (username, password) = credential(authorization, asked, request)
            synchronized(lock) {
                asked.slot.username = username
                asked.slot.password = password
                answerHeaders.add(authorization)
            }
            asked.then(username, password)
        } else {
            synchronized(lock) { log.add(Entry.Request(Event.Request(url, authorization))) }
            handler(request)
        }
        return perform(reply, chain, url)
    }

    private fun perform(reply: Reply, chain: Interceptor.Chain, url: String): Response = when (reply) {
        is Reply.Respond -> response(chain, reply.status, reply.headers, reply.body)
        Reply.Unreachable -> throw ConnectException("Connection refused")
        Reply.Hang -> {
            while (!chain.call().isCanceled()) Thread.sleep(5)
            throw IOException("Canceled")
        }
        is Reply.Redirect -> response(chain, 302, mapOf("Location" to reply.target), ByteArray(0))
        is Reply.Challenge -> {
            val nonce = UUID.randomUUID().toString().replace("-", "")
            synchronized(lock) {
                val slot = Entry.Challenge(url)
                log.add(slot)
                pending[url] = Pending(reply.method, nonce, reply.then, slot)
            }
            val digest = "Digest realm=\"Stub\", nonce=\"$nonce\", qop=\"auth\", algorithm=SHA-256"
            val challenge = when (reply.method) {
                BASIC -> "Basic realm=\"Stub\""
                DIGEST -> digest
                else -> "Basic realm=\"Stub\", $digest"
            }
            response(chain, 401, mapOf("WWW-Authenticate" to challenge), ByteArray(0))
        }
    }

    /**
     * Headers as a server may send them: OkHttp refuses to send a value
     * outside ASCII, and reads one that arrives all the same.
     */
    private fun response(chain: Interceptor.Chain, status: Int, headers: Map<String, String>, body: ByteArray): Response =
        Response.Builder()
            .request(chain.request())
            .protocol(Protocol.HTTP_1_1)
            .code(status)
            .message("")
            .headers(Headers.Builder().apply { for ((name, value) in headers) addUnsafeNonAscii(name, value) }.build())
            .body(body.toResponseBody(headers["Content-Type"]?.toMediaTypeOrNull()))
            .build()

    /** The username and password an answer carries: read off a Basic one, worked out for a Digest one. */
    private fun credential(authorization: String, asked: Pending, request: Request): Pair<String?, String?> {
        if (authorization.startsWith("Basic ")) {
            val pair = String(Base64.getDecoder().decode(authorization.removePrefix("Basic ")))
            return pair.substringBefore(':') to pair.substringAfter(':', "")
        }
        if (!authorization.startsWith("Digest ")) return null to null
        val fields = DIGEST_FIELD.findAll(authorization.removePrefix("Digest "))
            .associate { it.groupValues[1] to (it.groups[2]?.value ?: it.groupValues[3]) }
        val username = fields["username"] ?: return null to null
        val target = request.url.encodedPath + (request.url.encodedQuery?.let { "?$it" } ?: "")
        // The answer has to be to this challenge, for this request.
        if (fields["nonce"] != asked.nonce || fields["uri"] != target || fields["qop"] != "auth") return username to "?"
        val password = knownPasswords.firstOrNull { candidate ->
            val ha1 = sha256("$username:${fields["realm"]}:$candidate")
            val ha2 = sha256("${request.method}:$target")
            sha256("$ha1:${asked.nonce}:${fields["nc"]}:${fields["cnonce"]}:auth:$ha2") == fields["response"]
        }
        return username to (password ?: "?")
    }

    companion object {
        const val BASIC = "basic"
        const val DIGEST = "digest"

        /** A server that offers both, Basic first. */
        const val EITHER = "either"

        private val DIGEST_FIELD = Regex("""(\w+)=(?:"((?:[^"\\]|\\.)*)"|([^,\s]+))""")

        private fun sha256(text: String): String =
            MessageDigest.getInstance("SHA-256").digest(text.encodeToByteArray()).joinToString("") { "%02x".format(it) }
    }
}

/**
 * A feed in a few lines of text, so the client's tests do not need the real
 * parsers, which live a module above this one.
 *
 * ```
 * feed: Maple Street Library
 * next: page2
 * search: /search?q={searchTerms}
 * describe: /opensearch.xml
 * nav: Shelves | /shelves
 * book: Dracula | /books/dracula.epub | application/epub+zip
 * ```
 */
class StubDecoder : OpdsDecoding {
    override fun feed(data: ByteArray, contentType: String?, url: URI): OpdsFeed {
        val lines = data.decodeToString().split('\n').map { it.trim() }.filter { it.isNotEmpty() }
        val first = lines.firstOrNull()
        if (first == null || !first.startsWith("feed:")) throw OpdsError.NotACatalog()
        var feed = OpdsFeed(title = value(first), kind = OpdsFeed.Kind.NAVIGATION)
        for (line in lines.drop(1)) {
            val fields = value(line).split('|').map { it.trim() }
            fun resolved(index: Int): URI? = fields.getOrNull(index)?.let { OpdsAddress.resolve(it, url) }
            when {
                line.startsWith("next:") -> feed = feed.copy(next = resolved(0))
                line.startsWith("search:") -> feed = feed.copy(search = OpdsSearchLink.Template(fields[0], url))
                line.startsWith("describe:") -> feed = feed.copy(search = resolved(0)?.let { OpdsSearchLink.Description(it) })
                line.startsWith("nav:") -> resolved(1)?.let { target ->
                    val entry = OpdsEntry(id = target.toString(), title = fields[0], content = OpdsEntry.Content.Navigation(target))
                    feed = feed.copy(entries = feed.entries + entry)
                }
                line.startsWith("book:") -> resolved(1)?.let { target ->
                    val link = OpdsAcquisitionLink(target, fields.getOrNull(2), OpdsAcquisitionLink.ACQUISITION)
                    val entry = OpdsEntry(
                        id = target.toString(), title = fields[0], content = OpdsEntry.Content.Publication(listOf(link)),
                    )
                    feed = feed.copy(kind = OpdsFeed.Kind.ACQUISITION, entries = feed.entries + entry)
                }
            }
        }
        return feed
    }

    override fun searchTemplate(fromDescription: ByteArray): String? {
        val text = fromDescription.decodeToString()
        return if (text.startsWith("template:")) value(text) else null
    }

    private fun value(line: String): String = if (':' in line) line.substringAfter(':').trim() else ""
}

/** Passwords in memory, for the catalog store's tests. */
class MemorySecrets : TokenPersisting {
    private val stored = HashMap<String, String>()

    /** Set to make the next writes fail, as locked storage does. */
    @Volatile var refusesWrites = false

    val all: Map<String, String> get() = synchronized(stored) { HashMap(stored) }

    override fun read(account: String): String? = synchronized(stored) { stored[account] }

    override fun write(token: String, account: String): Boolean {
        if (refusesWrites) return false
        synchronized(stored) { stored[account] = token }
        return true
    }

    override fun delete(account: String): Boolean {
        synchronized(stored) { stored.remove(account) }
        return true
    }
}
