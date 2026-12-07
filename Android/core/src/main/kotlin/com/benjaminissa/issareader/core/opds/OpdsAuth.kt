package com.benjaminissa.issareader.core.opds

import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import okhttp3.HttpUrl
import okhttp3.Request
import java.net.URI
import java.util.Base64

/** What a catalog's 401 asks for, read without sending it anything. */
sealed interface OpdsSignInDemand {
    /**
     * A username and password, and how they are to be sent.
     *
     * @param title the name the catalog gives itself in its Authentication
     *   Document, when it sent one. A 401 says nothing else about what is
     *   behind it.
     */
    data class Password(val scheme: OpdsCatalog.SignInScheme, val title: String?) : OpdsSignInDemand

    /** Something else: OAuth, a bearer token, a library's own card flow. */
    data object Unsupported : OpdsSignInDemand

    companion object {
        /** The two HTTP schemes the client answers. */
        private val answerable = setOf(OpdsCredentialPolicy.BASIC, OpdsCredentialPolicy.DIGEST)

        /**
         * OPDS Authentication 1.0's name for "a username and password, sent as
         * HTTP Basic".
         */
        internal const val BASIC_FLOW = "http://opds-spec.org/auth/basic"

        /**
         * Reads a 401.
         *
         * A `WWW-Authenticate` challenge for Basic or Digest comes first: that
         * is a challenge the client can answer, on the server's terms. Failing
         * that, an OPDS Authentication Document that offers Basic: the header
         * is then sent unasked, to the catalog's own origin. Anything else
         * cannot be signed in to from here.
         */
        fun read(wwwAuthenticate: String?, body: ByteArray): OpdsSignInDemand {
            val document = AuthenticationDocument.read(body)
            val schemes = challengeSchemes(wwwAuthenticate ?: "")
            if (schemes.any { it in answerable }) {
                return Password(OpdsCatalog.SignInScheme.CHALLENGE, document?.title)
            }
            if (document != null && BASIC_FLOW in document.flows) {
                return Password(OpdsCatalog.SignInScheme.BASIC_HEADER, document.title)
            }
            return Unsupported
        }

        /**
         * The scheme names in a `WWW-Authenticate` value, in lower case.
         *
         * One header can carry several challenges, run together with their own
         * parameters: `Digest realm="a", nonce="b", Basic realm="c"`. A scheme
         * is the word that begins a comma-separated piece and is not itself a
         * `name=value`.
         */
        internal fun challengeSchemes(header: String): Set<String> {
            val found = LinkedHashSet<String>()
            for (piece in header.split(',')) {
                val word = piece.trimmingOpdsSpaces().splitWhere(Char::isOpdsWhitespace).firstOrNull { it.isNotEmpty() } ?: ""
                if (word.isNotEmpty() && !word.contains('=') && !word.contains('"')) found.add(word.lowercase())
            }
            return found
        }
    }

    /**
     * As much of an OPDS Authentication Document as decides anything here:
     * its title, and the flows it offers.
     */
    private class AuthenticationDocument(val title: String?, val flows: Set<String>) {
        companion object {
            fun read(body: ByteArray): AuthenticationDocument? {
                // A 401's body is as often a web page; only an object with an
                // `authentication` list is the document.
                if (body.size > 256 * 1024) return null
                val root = try {
                    Json.parseToJsonElement(body.decodeToString()) as? JsonObject
                } catch (_: Exception) {
                    null
                } ?: return null
                val offered = root["authentication"] as? JsonArray ?: return null
                val title = (root["title"] as? JsonPrimitive)?.takeIf { it.isString }?.content
                    ?.let { OpdsText.line(it) }?.ifEmpty { null }
                val flows = offered.mapNotNull { flow ->
                    ((flow as? JsonObject)?.get("type") as? JsonPrimitive)?.takeIf { it.isString }?.content
                }
                return AuthenticationDocument(title, flows.toSet())
            }
        }
    }
}

/**
 * The username and password the reader has allowed to be sent, and the one
 * origin they may be sent to.
 *
 * Made only once the reader has pressed the button that says so: "Sign in
 * and Add Catalog", or, on plain HTTP, the button that names the address
 * and says it is not encrypted. A saved catalog's is made from what that
 * press stored. Nothing in the client sends a credential without one of
 * these in hand, and nothing sends it anywhere but [origin].
 *
 * @param confirmedFor the origin the reader pressed the button for.
 */
class OpdsSignIn(
    confirmedFor: OpdsOrigin,
    val username: String,
    val password: String,
    val scheme: OpdsCatalog.SignInScheme = OpdsCatalog.SignInScheme.CHALLENGE,
) {
    val origin: OpdsOrigin = confirmedFor

    override fun equals(other: Any?): Boolean =
        other is OpdsSignIn && other.origin == origin && other.username == username &&
            other.password == password && other.scheme == scheme

    override fun hashCode(): Int = (origin.hashCode() * 31 + username.hashCode()) * 31 + scheme.hashCode()

    /** Never the password: this is what a log line or a failed assertion prints. */
    override fun toString(): String = "OpdsSignIn(origin=$origin, scheme=$scheme)"
}

/**
 * Where a catalog's sign-in goes, decided in one place a test can ask.
 *
 * Three questions, and every request the client makes passes through them:
 * whether to answer a server's authentication challenge, whether a request
 * carries the Basic header unasked, and what a redirect is followed with.
 * Each answers "nothing" unless the reader has confirmed a sign-in and the
 * address in question is that sign-in's own origin.
 */
object OpdsCredentialPolicy {
    /** The two challenges that are answered, by the scheme's name in lower case. */
    const val BASIC = "basic"
    const val DIGEST = "digest"

    /**
     * The part of a challenge the decision turns on.
     *
     * @param method the scheme the server challenged with, in lower case:
     *   [BASIC], [DIGEST], or any other (`ntlm`, `negotiate`, `bearer`).
     * @param scheme the scheme of the address that challenged: `http`, `https`.
     * @param isProxy whether a proxy in between asked (a 407), and not the
     *   server itself.
     * @param previousFailures how many answers this request has already had
     *   refused.
     */
    data class Challenge(
        val method: String,
        val scheme: String?,
        val host: String,
        val port: Int,
        val isProxy: Boolean = false,
        val previousFailures: Int = 0,
    )

    sealed interface Answer {
        /** Answer with the reader's username and password. */
        class Credential(val username: String, val password: String) : Answer {
            override fun equals(other: Any?): Boolean =
                other is Credential && other.username == username && other.password == password

            override fun hashCode(): Int = username.hashCode()

            override fun toString(): String = "Credential(username=$username)"
        }

        /** Send nothing: the 401 is the answer the caller gets. */
        data object Nothing : Answer
    }

    /**
     * Whether a challenge is answered.
     *
     * Only an HTTP Basic or Digest challenge, from the server itself and
     * not a proxy in between, at exactly the confirmed origin, and only the
     * first time: a second challenge on one request means the first answer
     * was refused, and repeating it would hammer the account's lock-out.
     * NTLM and Negotiate are the other two that take a password, and neither
     * is ever given one.
     */
    fun answer(challenge: Challenge, signIn: OpdsSignIn?): Answer {
        if (challenge.method != BASIC && challenge.method != DIGEST) return Answer.Nothing
        val scheme = challenge.scheme
        if (signIn == null || challenge.isProxy || challenge.previousFailures != 0 || scheme == null ||
            OpdsOrigin(scheme, challenge.host, challenge.port) != signIn.origin
        ) {
            return Answer.Nothing
        }
        return Answer.Credential(signIn.username, signIn.password)
    }

    /**
     * The `Authorization` header a request sets for itself: none, unless the
     * catalog is one that never challenges ([OpdsCatalog.SignInScheme.BASIC_HEADER])
     * and the request is to its own origin.
     */
    fun header(url: URI, signIn: OpdsSignIn?): String? = header(OpdsOrigin.of(url), signIn)

    internal fun header(url: HttpUrl, signIn: OpdsSignIn?): String? = header(OpdsOrigin.of(url), signIn)

    private fun header(origin: OpdsOrigin?, signIn: OpdsSignIn?): String? {
        if (signIn == null || signIn.scheme != OpdsCatalog.SignInScheme.BASIC_HEADER || origin != signIn.origin) return null
        return basic(signIn.username, signIn.password)
    }

    /** `Basic cmVhZGVyOm1hcGxlLXN0cmVldA==`: a username and password as HTTP Basic sends them, in UTF-8. */
    internal fun basic(username: String, password: String): String =
        "Basic " + Base64.getEncoder().encodeToString("$username:$password".encodeToByteArray())

    /**
     * The request a redirect is followed with, or null to stop at the
     * redirect itself.
     *
     * Only to a web address. And whatever `Authorization` the redirected
     * request carried is replaced by what a fresh request to that address
     * would carry: nothing for another origin, since a redirect is not the
     * catalog vouching for where it points.
     *
     * OkHttp's own following is turned off on the client's transport, so
     * this is the only thing that follows one.
     *
     * @param location the redirect's `Location`, as the server wrote it.
     * @param from the request that was redirected.
     */
    fun redirect(location: String, from: Request, signIn: OpdsSignIn?): Request? {
        // Resolved by OkHttp, which builds nothing but `http` and `https`.
        val target = from.url.resolve(location) ?: return null
        val next = from.newBuilder().url(target)
        val header = header(target, signIn)
        if (header != null) next.header("Authorization", header) else next.removeHeader("Authorization")
        return next.build()
    }
}
