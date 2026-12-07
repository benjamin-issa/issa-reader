package com.benjaminissa.issareader.core.opds

import com.benjaminissa.issareader.core.diagnostics.IssaLog
import com.benjaminissa.issareader.core.networking.await
import com.benjaminissa.issareader.core.networking.isWebLink
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.awaitCancellation
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull
import okhttp3.Authenticator
import okhttp3.Call
import okhttp3.CookieJar
import okhttp3.HttpUrl.Companion.toHttpUrlOrNull
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.Response
import okio.Buffer
import okio.buffer
import okio.sink
import java.io.File
import java.io.IOException
import java.net.URI
import java.nio.file.Files
import java.nio.file.StandardCopyOption
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicReference

/**
 * Reads a catalog's documents into the model.
 *
 * The parsers live in `:epub`, beside the XML reader they are built on, and
 * that module depends on this one; so the client is handed its decoder
 * rather than reaching for it.
 */
interface OpdsDecoding {
    /**
     * A feed from a response's body: Atom or OPDS 2.0 JSON, told apart by
     * the content type and, where that is missing or wrong, by the bytes.
     *
     * @param url the address the document was served from, which its
     *   relative links are resolved against.
     * @throws OpdsError.NotACatalog
     */
    fun feed(data: ByteArray, contentType: String?, url: URI): OpdsFeed

    /**
     * The search template an OpenSearch description document offers for
     * catalog results, as written, or null when it offers none.
     */
    fun searchTemplate(fromDescription: ByteArray): String?
}

/** What a typed address turned out to be. */
data class OpdsProbe(
    /**
     * Where the catalog answered, after any redirect: the address that is
     * saved, and whose origin a sign-in is for.
     */
    val url: URI,
    /**
     * The catalog's name for itself, when it gave one: its feed's title, or,
     * behind a sign-in, its Authentication Document's.
     */
    val title: String?,
    /** How it wants its username and password, or null when it wants none. */
    val signIn: OpdsCatalog.SignInScheme?,
)

/**
 * Talks to OPDS catalogs: any number of them, none of them trusted.
 *
 * One transport of its own with no cookie jar, no cache and no authenticator,
 * so nothing from one catalog is ever offered to another and nothing outlives
 * the process. Every request is a `GET` to an `http` or `https` address, and
 * every request's credentials are decided by [OpdsCredentialPolicy] from the
 * [OpdsSignIn] the caller passes: with none, nothing is sent, and a 401 comes
 * back as [OpdsError.SignInRequired].
 *
 * OkHttp would follow a redirect and answer a challenge by rules of its own,
 * so both are turned off on the transport and done here, where the policy is
 * asked each time: a redirect is followed with what a fresh request to its
 * target would carry, and a Basic or Digest challenge is answered once, at
 * the confirmed origin, and nowhere else.
 *
 * @param http stands in for the network, in a test and under the screenshot
 *   tests' fixture; the client's own in the app. Its interceptors are kept;
 *   its cookies, cache, authenticators and redirect following are not.
 * @param requestTimeoutMillis how long a request may go without hearing
 *   anything.
 * @param deadlineMillis how long a feed may take in all.
 * @param feedLimit the most a feed may weigh; a test passes a small one.
 */
class OpdsClient(
    private val decoder: OpdsDecoding,
    http: OkHttpClient = OkHttpClient(),
    requestTimeoutMillis: Long = 20_000,
    private val deadlineMillis: Long = 60_000,
    private val feedLimit: Int = FEED_LIMIT,
    private val io: CoroutineDispatcher = Dispatchers.IO,
) {
    private val http: OkHttpClient = http.newBuilder()
        .followRedirects(false)
        .followSslRedirects(false)
        .cookieJar(CookieJar.NO_COOKIES)
        .cache(null)
        .authenticator(Authenticator.NONE)
        .proxyAuthenticator(Authenticator.NONE)
        .connectTimeout(requestTimeoutMillis, TimeUnit.MILLISECONDS)
        .readTimeout(requestTimeoutMillis, TimeUnit.MILLISECONDS)
        .writeTimeout(requestTimeoutMillis, TimeUnit.MILLISECONDS)
        .build()

    /** Search templates already read from their description documents. */
    private val templates = ConcurrentHashMap<URI, SearchTemplate>()

    private class SearchTemplate(val template: String, val base: URI)

    // Finding a catalog

    /**
     * Asks a typed address what it is, sending nothing but the question.
     *
     * HTTPS first for an address typed bare, and plain HTTP only when
     * nothing spoke HTTPS there at all. Any HTTPS answer, an error status
     * included, means HTTPS is there, and it is not given up.
     *
     * @throws OpdsError.Unreachable when nothing answered,
     *   [OpdsError.NotACatalog] when something did that is not a catalog,
     *   [OpdsError.UnsupportedSignIn] when it wants a sign-in this app cannot
     *   do.
     */
    suspend fun probe(typed: String): OpdsProbe {
        val candidates = OpdsAddress.candidates(typed)
        if (candidates.isEmpty()) throw OpdsError.NotACatalog()
        for (candidate in candidates) {
            try {
                return probe(candidate.url)
            } catch (_: OpdsError.Unreachable) {
                continue
            }
        }
        throw OpdsError.Unreachable()
    }

    private suspend fun probe(url: URI): OpdsProbe {
        val answer = get(url, signIn = null, limit = feedLimit, accept = FEED_TYPES)
        return when {
            answer.status in 200..299 -> {
                val feed = decoded(answer) ?: throw OpdsError.NotACatalog()
                OpdsProbe(answer.url, feed.title.ifEmpty { null }, signIn = null)
            }
            answer.status == 401 -> when (val demand = answer.demand) {
                is OpdsSignInDemand.Password -> OpdsProbe(answer.url, demand.title, demand.scheme)
                OpdsSignInDemand.Unsupported -> throw OpdsError.UnsupportedSignIn()
            }
            answer.status >= 500 -> throw OpdsError.Server(answer.status)
            else -> throw OpdsError.NotACatalog()
        }
    }

    // Reading it

    /**
     * One page of a catalog.
     *
     * @throws OpdsError.SignInRequired for a 401 that a username and password
     *   would answer: none was passed, or the ones passed were refused.
     */
    suspend fun feed(url: URI, signIn: OpdsSignIn?): OpdsFeed {
        val answer = get(url, signIn, limit = feedLimit, accept = FEED_TYPES)
        check(answer)
        return decoded(answer) ?: throw OpdsError.NotACatalog()
    }

    /**
     * A cover's bytes. Sent the catalog's sign-in only when the picture is
     * on the catalog's own origin; most are not.
     */
    suspend fun image(url: URI, signIn: OpdsSignIn?): ByteArray {
        val answer = get(url, signIn, limit = IMAGE_LIMIT, accept = "image/*")
        check(answer)
        return answer.data
    }

    /**
     * The address a search for [query] is sent to.
     *
     * A templated link is filled in where it stands. An OpenSearch
     * description is fetched once, and its template remembered for the life
     * of the client.
     */
    suspend fun searchUrl(link: OpdsSearchLink, query: String, signIn: OpdsSignIn?): URI {
        val template: String
        val base: URI
        when (link) {
            is OpdsSearchLink.Template -> {
                template = link.template
                base = link.base
            }
            is OpdsSearchLink.Description -> {
                val known = templates[link.url] ?: run {
                    val answer = get(
                        link.url, signIn, limit = 256 * 1024,
                        accept = "application/opensearchdescription+xml, application/xml;q=0.9, */*;q=0.5",
                    )
                    check(answer)
                    val found = withContext(io) { decoder.searchTemplate(answer.data) } ?: throw OpdsError.NotACatalog()
                    SearchTemplate(found, answer.url).also { templates[link.url] = it }
                }
                template = known.template
                base = known.base
            }
        }
        return OpdsSearch.url(template, base, query) ?: throw OpdsError.NotACatalog()
    }

    // Downloading a book

    /**
     * Fetches a book to a file, and says how far it has got.
     *
     * Streamed to disk, never held in memory. What arrives is checked for
     * being a ZIP at all before it is handed back: a server that answers a
     * book's link with a sign-in page says 200 as well.
     *
     * A caller that is cancelled is cancelled, as any coroutine is, and
     * nothing is left at [destination].
     *
     * @param destination where the finished file goes. Its folder is created.
     * @param progress 0…1 as the bytes arrive, when the server said how many
     *   to expect. Called on an I/O thread.
     */
    suspend fun download(url: URI, signIn: OpdsSignIn?, destination: File, progress: (Double) -> Unit = {}) {
        if (!url.isWebLink) throw OpdsError.NotABook()
        val request = request(url, signIn, accept = "application/epub+zip, */*;q=0.1") ?: throw OpdsError.NotABook()
        exchange(request, signIn) { response, _ ->
            when {
                response.code in 200..299 -> Unit
                response.code == 401 -> throw OpdsError.SignInRequired()
                response.code >= 500 -> throw OpdsError.Server(response.code)
                else -> throw OpdsError.NotABook()
            }
            val expected = response.body.contentLength()
            if (expected > BOOK_LIMIT) throw OpdsError.TooLarge()
            destination.parentFile?.mkdirs()
            // Beside where it is going, and moved there only once it has all
            // arrived and looks like a book.
            val arriving = File(destination.parentFile, "${destination.name}.part")
            try {
                var received = 0L
                response.body.source().use { source ->
                    arriving.sink().buffer().use { sink ->
                        val chunk = Buffer()
                        while (true) {
                            val read = source.read(chunk, CHUNK)
                            if (read == -1L) break
                            received += read
                            if (received > BOOK_LIMIT) throw OpdsError.TooLarge()
                            sink.write(chunk, read)
                            // Indeterminate until the server has said how much is coming.
                            if (expected > 0) progress((received.toDouble() / expected).coerceIn(0.0, 1.0))
                        }
                    }
                }
                if (!looksLikeZip(arriving)) throw OpdsError.NotABook()
                try {
                    Files.move(arriving.toPath(), destination.toPath(), StandardCopyOption.REPLACE_EXISTING)
                } catch (error: Exception) {
                    IssaLog.failure("keep catalog download", error)
                    throw OpdsError.NotABook()
                }
            } finally {
                arriving.delete()
            }
        }
    }

    // One request

    private class Answer(
        val status: Int,
        /** The address that answered, after any redirect. */
        val url: URI,
        val contentType: String?,
        val wwwAuthenticate: String?,
        val data: ByteArray,
    ) {
        val demand: OpdsSignInDemand get() = OpdsSignInDemand.read(wwwAuthenticate, data)
    }

    /** Maps the statuses every document shares. */
    private fun check(answer: Answer) {
        when {
            answer.status in 200..299 -> return
            answer.status == 401 -> when (answer.demand) {
                is OpdsSignInDemand.Password -> throw OpdsError.SignInRequired()
                OpdsSignInDemand.Unsupported -> throw OpdsError.UnsupportedSignIn()
            }
            answer.status >= 500 -> throw OpdsError.Server(answer.status)
            else -> throw OpdsError.NotACatalog()
        }
    }

    /** The feed in an answer's body, read off the caller's thread, or null when it is not one. */
    private suspend fun decoded(answer: Answer): OpdsFeed? = withContext(io) {
        try {
            decoder.feed(answer.data, answer.contentType, answer.url)
        } catch (_: Exception) {
            null
        }
    }

    /** A `GET` for [url], or null for an address OkHttp will not ask. */
    private fun request(url: URI, signIn: OpdsSignIn?, accept: String): Request? {
        val target = url.toString().toHttpUrlOrNull() ?: return null
        val request = Request.Builder().url(target).get().header("Accept", accept)
        OpdsCredentialPolicy.header(target, signIn)?.let { request.header("Authorization", it) }
        return request.build()
    }

    /** One `GET`, read into memory up to [limit] and no further. */
    private suspend fun get(url: URI, signIn: OpdsSignIn?, limit: Int, accept: String): Answer {
        if (!url.isWebLink) throw OpdsError.NotACatalog()
        val request = request(url, signIn, accept) ?: throw OpdsError.NotACatalog()
        return withTimeoutOrNull(deadlineMillis) {
            exchange(request, signIn) { response, redirected ->
                val body = response.body
                if (body.contentLength() > limit) throw OpdsError.TooLarge()
                val data = Buffer()
                body.source().use { source ->
                    while (true) {
                        val read = source.read(data, CHUNK)
                        if (read == -1L) break
                        if (data.size > limit) throw OpdsError.TooLarge()
                    }
                }
                Answer(
                    status = response.code,
                    url = if (redirected) OpdsAddress.uri(response.request.url) else url,
                    contentType = response.header("Content-Type"),
                    wwwAuthenticate = response.headers("WWW-Authenticate").takeIf { it.isNotEmpty() }?.joinToString(", "),
                    data = data.readByteArray(),
                )
            }
        } ?: throw OpdsError.Unreachable()
    }

    /**
     * Sends [first] and reads what finally answers, following redirects and
     * answering a challenge as the policy allows.
     *
     * Whole on an I/O thread: the wait, the read and every close. Closing a
     * response with its body unread reads the rest of it off the socket,
     * which on Android's main thread takes the app down
     * (`Call.await`). And a caller cancelled part-way through a body stops
     * the transfer at once rather than at the next silence.
     *
     * @param read given the response that answered, and whether a redirect
     *   was followed to reach it.
     */
    private suspend fun <T> exchange(first: Request, signIn: OpdsSignIn?, read: (Response, Boolean) -> T): T =
        withContext(io) {
            coroutineScope {
                val live = AtomicReference<Call?>()
                // A blocked read hears nothing of a cancelled coroutine; the
                // call being cancelled is what ends it.
                val stopper = launch {
                    try {
                        awaitCancellation()
                    } finally {
                        live.get()?.cancel()
                    }
                }
                try {
                    val (response, redirected) = send(first, signIn, live)
                    response.use { read(it, redirected) }
                } catch (_: IOException) {
                    // Stopped by the caller, or never got through.
                    currentCoroutineContext().ensureActive()
                    throw OpdsError.Unreachable()
                } finally {
                    stopper.cancel()
                }
            }
        }

    /**
     * The response that finally answers [first], and whether a redirect was
     * followed to reach it. Every response before it is closed here.
     *
     * @param live told each call as it is made, for [exchange] to cancel.
     */
    private suspend fun send(first: Request, signIn: OpdsSignIn?, live: AtomicReference<Call?>): Pair<Response, Boolean> {
        var request = first
        var hops = 0
        var refused = 0
        while (true) {
            val call = http.newCall(request)
            live.set(call)
            val response = call.await()
            val followed = if (hops < MAXIMUM_REDIRECTS) redirect(response, request, signIn) else null
            if (followed != null) {
                response.close()
                request = followed
                hops += 1
                // Another address, and a challenge there is its own first.
                refused = 0
                continue
            }
            val answered = try {
                answer(response, request, signIn, refused)
            } catch (refusal: OpdsError) {
                response.close()
                throw refusal
            }
            if (answered != null) {
                response.close()
                request = answered
                refused += 1
                continue
            }
            return response to (hops > 0)
        }
    }

    /** The request a redirect is followed with, or null when [response] is not one to follow. */
    private fun redirect(response: Response, request: Request, signIn: OpdsSignIn?): Request? {
        if (response.code !in REDIRECTS) return null
        val location = response.header("Location") ?: return null
        return OpdsCredentialPolicy.redirect(location, request, signIn)
    }

    /**
     * The request that answers a 401's challenge, or null when the policy
     * says to send nothing and the 401 is the caller's answer.
     *
     * Digest before Basic when a server offers both, as the stronger of the
     * two: its answer does not carry the password.
     *
     * @throws OpdsError.UnsupportedSignIn for a Digest answer no header can
     *   carry ([OpdsDigest.authorization]).
     */
    private fun answer(response: Response, request: Request, signIn: OpdsSignIn?, refused: Int): Request? {
        if (response.code != 401 && response.code != 407) return null
        val offered = response.challenges()
        val digest = OpdsDigest.strongest(offered)
        val method = when {
            digest != null -> OpdsCredentialPolicy.DIGEST
            offered.any { it.scheme.equals("Basic", ignoreCase = true) } -> OpdsCredentialPolicy.BASIC
            else -> return null
        }
        val url = request.url
        val asked = OpdsCredentialPolicy.Challenge(
            method = method, scheme = url.scheme, host = url.host, port = url.port,
            isProxy = response.code == 407, previousFailures = refused,
        )
        val credential = OpdsCredentialPolicy.answer(asked, signIn) as? OpdsCredentialPolicy.Answer.Credential
            ?: return null
        val target = url.encodedPath + (url.encodedQuery?.let { "?$it" } ?: "")
        val header = if (digest != null) {
            // An answer no header can carry, never Basic in its place: the
            // server asked for the password not to be sent.
            digest.authorization(credential.username, credential.password, request.method, target)
                ?: throw OpdsError.UnsupportedSignIn()
        } else {
            // Base64 of the UTF-8, which any header carries.
            OpdsCredentialPolicy.basic(credential.username, credential.password)
        }
        return request.newBuilder().header("Authorization", header).build()
    }

    companion object {
        /** The most a feed, or a search description, may weigh. */
        const val FEED_LIMIT = 16 * 1024 * 1024

        /** The most a cover may weigh. */
        const val IMAGE_LIMIT = 12 * 1024 * 1024

        /** The largest book fetched: the importer's own limit. */
        const val BOOK_LIMIT = 4L * 1024 * 1024 * 1024

        private const val FEED_TYPES =
            "application/atom+xml;profile=opds-catalog, application/opds+json;q=0.9, application/atom+xml;q=0.8, */*;q=0.5"

        private val REDIRECTS = setOf(301, 302, 303, 307, 308)

        /** How many redirects one request is followed through before the last is its answer. */
        private const val MAXIMUM_REDIRECTS = 20

        private const val CHUNK = 64L * 1024

        /**
         * Whether a file begins the way every EPUB does: a ZIP's local file
         * header.
         */
        internal fun looksLikeZip(file: File): Boolean = try {
            file.inputStream().use { input ->
                val head = ByteArray(4)
                input.read(head) == 4 && head.contentEquals(byteArrayOf(0x50, 0x4B, 0x03, 0x04))
            }
        } catch (_: IOException) {
            false
        }
    }
}
