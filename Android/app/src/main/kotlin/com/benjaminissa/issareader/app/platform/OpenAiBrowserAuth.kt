package com.benjaminissa.issareader.app.platform

import android.app.Activity
import android.content.ActivityNotFoundException
import android.content.Context
import android.content.Intent
import android.net.Uri
import androidx.browser.customtabs.CustomTabsClient
import androidx.browser.customtabs.CustomTabsIntent
import com.benjaminissa.issareader.app.ask.AskDevice
import com.benjaminissa.issareader.app.ask.OpenAiSignInBrowser
import com.benjaminissa.issareader.ask.OpenAiOAuth
import com.benjaminissa.issareader.ask.OpenAiOAuthSession
import com.benjaminissa.issareader.core.diagnostics.IssaLog
import com.benjaminissa.issareader.core.model.removingPercentEncoding
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.isActive
import kotlinx.coroutines.suspendCancellableCoroutine
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull
import okhttp3.HttpUrl
import java.io.IOException
import java.lang.ref.WeakReference
import java.net.InetAddress
import java.net.ServerSocket
import java.net.Socket
import java.net.SocketTimeoutException
import java.security.MessageDigest
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.Executors
import java.util.concurrent.Semaphore
import java.util.concurrent.atomic.AtomicBoolean
import kotlin.concurrent.thread
import kotlin.coroutines.resume
import kotlin.coroutines.resumeWithException

/**
 * Sign in with ChatGPT, in the reader's browser: Swift's `OpenAIBrowserAuth`.
 *
 * OpenAI sends the browser back to `http://127.0.0.1:<port>/auth/callback` and
 * to nowhere else, so for as long as the sign-in page is open the app listens
 * on a port of the phone's own loopback address ([OpenAiLoopbackListener]).
 * The page opens in a Custom Tab, over the app. When the answer arrives the
 * listener sends the browser on to `issareader://openai-auth/done`, a link of
 * the app's own that does nothing but bring it forward, and the code in the
 * answer is traded for the session.
 *
 * Nothing is stored here, and nothing is logged but the kind of a failure:
 * never a token, a code, a verifier, an address or a callback.
 *
 * @param waitMillis how long the reader has to sign in before the wait ends
 *   as a sign-in they cancelled.
 */
class OpenAiBrowserAuth internal constructor(
    private val page: SignInPage,
    private val hold: ProcessHold,
    private val wire: OpenAiSignInWire = OpenAiSignInWire(),
    private val waitMillis: Long = WAIT_MILLIS,
) : OpenAiSignInBrowser {
    constructor(context: Context) : this(
        CustomTabSignInPage(context.applicationContext),
        ForegroundServiceHold(context.applicationContext),
    )

    /** The activity the sign-in page opens over, so the page shares its task and closing it lands on the app. */
    fun attach(activity: Activity) = page.attach(activity)

    override suspend fun signIn(hostId: String, existingClientId: String?): OpenAiOAuthSession {
        val listener = try {
            OpenAiLoopbackListener.bind()
        } catch (error: Exception) {
            IssaLog.error("openai sign-in listener did not start", mapOf("kind" to error.javaClass.simpleName))
            throw OpenAiOAuth.Failure.CouldNotStartListener
        }
        try {
            // Android freezes a process with nothing on screen within seconds,
            // and the app has nothing on screen while the browser is in front:
            // a frozen listener would leave OpenAI's redirect unanswered. A
            // foreground service keeps the process running until the answer
            // is in, and not a moment longer.
            val held = hold.acquire()
            if (held == null) {
                IssaLog.error("openai sign-in could not hold the process")
                throw OpenAiOAuth.Failure.CouldNotStartListener
            }
            try {
                val request = OpenAiOAuth.AuthorizationRequest.make(
                    port = listener.port,
                    hostId = hostId,
                    existingClientId = existingClientId,
                    authorizeEndpoint = wire.authorizeEndpoint,
                )
                // The port is already listening, so an answer that beats the
                // wait below is queued, not lost.
                page.open(request.url)?.let { reason -> throw OpenAiOAuth.Failure.CouldNotOpenBrowser(reason) }
                val target = withTimeoutOrNull(waitMillis) { listener.awaitCallback(request.state) }
                    ?: throw OpenAiOAuth.Failure.Cancelled
                page.returnToApp()
                val callback = OpenAiOAuth.parseCallback(target, request.state, existingClientId)
                return exchange(callback, request)
            } finally {
                held.close()
            }
        } catch (error: IOException) {
            IssaLog.error("openai sign-in listener failed", mapOf("kind" to error.javaClass.simpleName))
            throw OpenAiOAuth.Failure.CouldNotStartListener
        } finally {
            listener.close()
        }
    }

    /**
     * Trades the code for the session. Once the code is sent OpenAI may have
     * issued tokens, so a Cancel arriving now does not stop the answer being
     * read: the session is revoked, not left issued with nothing holding it.
     */
    private suspend fun exchange(callback: OpenAiOAuth.CallbackResult, request: OpenAiOAuth.AuthorizationRequest): OpenAiOAuthSession {
        val session = withContext(NonCancellable) { wire.exchange(callback, request) }
        if (!currentCoroutineContext().isActive) {
            withContext(NonCancellable) { wire.revoke(session) }
            currentCoroutineContext().ensureActive()
        }
        return session
    }

    companion object {
        /** Five minutes: long enough for a password manager and a second factor. */
        const val WAIT_MILLIS = 5 * 60 * 1000L
    }
}

/**
 * OpenAI's side of the sign-in, a test's to replace with a local server.
 *
 * @param exchange trades the callback's code for a session.
 * @param revoke tells OpenAI a session nothing will hold is over.
 */
internal class OpenAiSignInWire(
    val authorizeEndpoint: HttpUrl = OpenAiOAuth.authorizeEndpoint,
    val exchange: suspend (OpenAiOAuth.CallbackResult, OpenAiOAuth.AuthorizationRequest) -> OpenAiOAuthSession =
        { callback, request -> OpenAiOAuth.exchangeCode(callback, request) },
    val revoke: suspend (OpenAiOAuthSession) -> Unit = { session -> OpenAiOAuth.revoke(session) },
)

/** Where OpenAI's sign-in page is shown, and the way back from it. */
internal interface SignInPage {
    fun attach(activity: Activity) {}

    /** Shows [url] in the reader's browser. Null when it opened, or the sentence that says why it did not. */
    fun open(url: HttpUrl): String?

    /** Brings the app back in front of the browser, once the answer is in. */
    fun returnToApp()
}

/**
 * The sign-in page in a Custom Tab of the reader's default browser, or — on a
 * phone whose browser offers none — in whatever opens a web address.
 *
 * Not the Auth Tab the server's sign-in uses (`AuthTabBrowser`): that hands
 * back a redirect to a scheme, and OpenAI redirects to a loopback address,
 * which the listener answers.
 */
internal class CustomTabSignInPage(private val context: Context) : SignInPage {
    private var activity: WeakReference<Activity>? = null

    override fun attach(activity: Activity) {
        this.activity = WeakReference(activity)
    }

    override fun open(url: HttpUrl): String? {
        val address = Uri.parse(url.toString())
        // From the activity, so the tab joins the app's task: closing it lands
        // on the app, and the app may bring itself forward over it.
        val host = activity?.get()?.takeUnless { it.isFinishing || it.isDestroyed }
        fun launch(intent: Intent): Boolean = try {
            if (host == null) intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            (host ?: context).startActivity(intent)
            true
        } catch (_: ActivityNotFoundException) {
            false
        } catch (_: SecurityException) {
            false
        }
        // Addressed to the browser by name: an app that claims OpenAI's links
        // must not be handed the sign-in page in the browser's place.
        val browser = CustomTabsClient.getPackageName(context, null)
        if (browser != null) {
            val tab = CustomTabsIntent.Builder().setShowTitle(true).build().intent.setData(address).setPackage(browser)
            if (launch(tab)) return null
        }
        if (launch(Intent(Intent.ACTION_VIEW, address).addCategory(Intent.CATEGORY_BROWSABLE))) return null
        IssaLog.error("openai sign-in page had nothing to open it")
        return couldNotOpen()
    }

    override fun returnToApp() {
        val intent = context.packageManager.getLaunchIntentForPackage(context.packageName) ?: return
        intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP or Intent.FLAG_ACTIVITY_SINGLE_TOP)
        // The redirect the listener answered with brings the app forward too;
        // a start the system will not allow from here leaves it to that.
        runCatching { context.startActivity(intent) }
    }

    companion object {
        /** What the reader is told when nothing on the phone can show a web page. */
        fun couldNotOpen(noun: String = AskDevice.noun): String =
            "Couldn't open ChatGPT's sign-in page. Check this $noun has a web browser, then try again."
    }
}

/** Keeps the app's process running while it has nothing on screen. */
internal fun interface ProcessHold {
    /** The hold, released by closing it — or null when the system refused one. */
    suspend fun acquire(): AutoCloseable?
}

// The loopback listener

/** What the listener answers one request with, and — when the request was the sign-in's answer — the request's target. */
internal class LoopbackReply(val response: String, val callback: String?)

/**
 * The listener's judgement of one request, apart from its sockets.
 *
 * Any app on the phone can connect to a loopback port, and so can a web page
 * the reader has open. Only the browser the sign-in was opened in knows the
 * `state` the sign-in was started with, so a request without exactly that
 * state is not the answer: it is refused, and the wait goes on. Nothing that
 * does not know the state can end the sign-in, or put words in front of the
 * reader — no reply quotes anything a request said.
 */
internal object OpenAiLoopback {
    /** The app's own link, which brings it forward and does nothing else. */
    const val COMPLETION_REDIRECT = "issareader://openai-auth/done"

    /** The longest request read. A real one is a few hundred bytes. */
    const val MAX_REQUEST_BYTES = 16 * 1024

    const val SIGNED_IN = "Signed in. Returning to Issa Reader…"

    /** For an answer that is OpenAI's refusal: the app says what happened, not this page. */
    const val RETURN = "You can go back to Issa Reader now."

    private val notFound = LoopbackReply(
        "HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n",
        callback = null,
    )

    /**
     * @param head the request's head as it was read, or null for one that was
     *   too long or never finished.
     * @param expectedState the state the sign-in was started with.
     */
    fun reply(head: String?, expectedState: String): LoopbackReply {
        val target = requestTarget(head) ?: return notFound
        if (target.substringBefore('#').substringBefore('?') != OpenAiOAuth.CALLBACK_PATH) return notFound
        val query = query(target)
        val state = query["state"]
        if (expectedState.isEmpty() || state == null || !sameText(state, expectedState)) return notFound
        val signedIn = query["error"].isNullOrEmpty() && !query["code"].isNullOrEmpty()
        return LoopbackReply(redirect(if (signedIn) SIGNED_IN else RETURN), callback = target)
    }

    /** The target of `GET <target> HTTP/1.x`, and of nothing else. */
    private fun requestTarget(head: String?): String? {
        val line = head?.lineSequence()?.firstOrNull() ?: return null
        val parts = line.split(' ')
        if (parts.size != 3 || parts[0] != "GET" || !parts[2].startsWith("HTTP/1.")) return null
        return parts[1].takeIf { it.startsWith("/") }
    }

    /** The query as `OpenAiOAuth.parseCallback` reads it: the first of a repeated name counts. */
    private fun query(target: String): Map<String, String> {
        val items = HashMap<String, String>()
        for (item in target.substringBefore('#').substringAfter('?', missingDelimiterValue = "").split('&')) {
            val equals = item.indexOf('=')
            if (equals < 0) continue
            val name = item.substring(0, equals).removingPercentEncoding() ?: continue
            val value = item.substring(equals + 1).removingPercentEncoding() ?: continue
            items.putIfAbsent(name, value)
        }
        return items
    }

    /** Compared in the same time whatever matches, so a guess learns nothing from how long it took. */
    private fun sameText(one: String, other: String): Boolean =
        MessageDigest.isEqual(one.toByteArray(Charsets.UTF_8), other.toByteArray(Charsets.UTF_8))

    private fun redirect(sentence: String): String {
        val body = "<!doctype html><meta charset=utf-8><meta name=viewport content=\"width=device-width\">" +
            "<title>Issa Reader</title><p>$sentence</p>"
        return "HTTP/1.1 302 Found\r\n" +
            "Location: $COMPLETION_REDIRECT\r\n" +
            "Content-Type: text/html; charset=utf-8\r\n" +
            "Content-Length: ${body.toByteArray(Charsets.UTF_8).size}\r\n" +
            "Cache-Control: no-store\r\n" +
            "Connection: close\r\n\r\n" +
            body
    }
}

/**
 * A one-answer HTTP listener on `127.0.0.1` and a port the system chose.
 *
 * Bound to the loopback address by its number — never `localhost`, which a
 * hosts file can point elsewhere, and never every address, which would open
 * the port to the network. Each connection is read on a thread of its own, so
 * one that connects and says nothing (a browser warming up a connection does)
 * cannot keep the answer waiting behind it.
 */
internal class OpenAiLoopbackListener private constructor(
    private val server: ServerSocket,
    private val readTimeoutMillis: Long,
) : AutoCloseable {
    val port: Int get() = server.localPort

    /** The address listened on, for a test to see it is the loopback and nothing wider. */
    val address: InetAddress get() = server.inetAddress

    val isClosed: Boolean get() = server.isClosed

    private val connections = ConcurrentHashMap.newKeySet<Socket>()

    /**
     * Waits for the sign-in's answer and returns its target — the path and
     * query, for `OpenAiOAuth.parseCallback`. Every other request is refused
     * and the wait goes on ([OpenAiLoopback.reply]). Cancelling closes the
     * listener.
     *
     * @throws IOException when the listener broke before an answer came.
     */
    suspend fun awaitCallback(expectedState: String): String = suspendCancellableCoroutine { continuation ->
        continuation.invokeOnCancellation { close() }
        thread(name = "openai-sign-in-callback", isDaemon = true) {
            serve(expectedState) { result ->
                // A wait already cancelled takes neither.
                result.fold({ continuation.resume(it) }, { continuation.resumeWithException(it) })
            }
        }
    }

    private fun serve(expectedState: String, deliver: (Result<String>) -> Unit) {
        val delivered = AtomicBoolean(false)
        val slots = Semaphore(MAX_CONNECTIONS)
        val handlers = Executors.newCachedThreadPool { work -> Thread(work, "openai-sign-in-request").apply { isDaemon = true } }
        try {
            while (true) {
                val socket = server.accept()
                // More at once than any browser opens is something else: turned away unread.
                if (!slots.tryAcquire()) {
                    runCatching { socket.close() }
                    continue
                }
                connections += socket
                handlers.execute {
                    try {
                        val callback = socket.use { answer(it, expectedState) }
                        if (callback != null && delivered.compareAndSet(false, true)) {
                            deliver(Result.success(callback))
                            close()
                        }
                    } catch (_: IOException) {
                        // One connection going wrong is not the listener going wrong.
                    } finally {
                        connections -= socket
                        slots.release()
                    }
                }
            }
        } catch (error: IOException) {
            // Closed: the answer came, or the wait was cancelled or timed out.
            if (delivered.compareAndSet(false, true)) deliver(Result.failure(error))
        } finally {
            handlers.shutdown()
        }
    }

    /** Reads one request and answers it. The target, when it was the sign-in's answer. */
    private fun answer(socket: Socket, expectedState: String): String? {
        val (head, heardAnything) = readHead(socket)
        // A connection that never spoke is closed without a word.
        if (!heardAnything) return null
        val reply = OpenAiLoopback.reply(head, expectedState)
        socket.getOutputStream().apply {
            write(reply.response.toByteArray(Charsets.UTF_8))
            flush()
        }
        runCatching { socket.shutdownOutput() }
        return reply.callback
    }

    /**
     * The request's head — up to the blank line — or null when it ran past
     * [OpenAiLoopback.MAX_REQUEST_BYTES], stopped short, or took longer than
     * the read timeout altogether; and whether anything arrived at all.
     */
    private fun readHead(socket: Socket): Pair<String?, Boolean> {
        val deadline = System.nanoTime() + readTimeoutMillis * 1_000_000
        val input = socket.getInputStream()
        val buffer = ByteArray(OpenAiLoopback.MAX_REQUEST_BYTES)
        var length = 0
        while (true) {
            val remaining = (deadline - System.nanoTime()) / 1_000_000
            if (remaining <= 0) return null to (length > 0)
            socket.soTimeout = remaining.toInt().coerceAtLeast(1)
            val read = try {
                input.read(buffer, length, buffer.size - length)
            } catch (_: SocketTimeoutException) {
                return null to (length > 0)
            }
            if (read < 0) return null to (length > 0)
            val searchFrom = (length - 3).coerceAtLeast(0)
            length += read
            if (headEnds(buffer, searchFrom, length)) return String(buffer, 0, length, Charsets.ISO_8859_1) to true
            if (length == buffer.size) return null to true
        }
    }

    private fun headEnds(buffer: ByteArray, from: Int, length: Int): Boolean {
        for (index in from until length) {
            if (buffer[index] != '\n'.code.toByte()) continue
            if (index + 1 < length && buffer[index + 1] == '\n'.code.toByte()) return true
            if (index + 2 < length && buffer[index + 1] == '\r'.code.toByte() && buffer[index + 2] == '\n'.code.toByte()) return true
        }
        return false
    }

    /** Stops listening and drops every connection still open. Safe to call twice, and from any thread. */
    override fun close() {
        runCatching { server.close() }
        for (socket in connections) runCatching { socket.close() }
    }

    companion object {
        /** How long one connection has to send its request. */
        const val READ_TIMEOUT_MILLIS = 10_000L

        private const val MAX_CONNECTIONS = 8
        private const val BACKLOG = 16

        /** @throws IOException when the loopback address has no port to give. */
        fun bind(readTimeoutMillis: Long = READ_TIMEOUT_MILLIS): OpenAiLoopbackListener =
            OpenAiLoopbackListener(ServerSocket(0, BACKLOG, InetAddress.getByAddress(byteArrayOf(127, 0, 0, 1))), readTimeoutMillis)
    }
}
