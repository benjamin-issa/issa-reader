package com.benjaminissa.issareader.core.opds

import okhttp3.Challenge
import java.security.MessageDigest
import java.security.SecureRandom

/**
 * A server's HTTP Digest challenge, and the answer to it (RFC 7616).
 *
 * `URLSession` answers Digest for the Swift client. OkHttp answers no
 * challenge at all, so the answer is worked out here: MD5 and SHA-256, each
 * with its `-sess` variant, `qop=auth`, and the older form with no `qop`
 * that RFC 2069 servers still send. The password itself never leaves the
 * device this way, on `https` or `http`: what is sent is a hash of it with
 * the server's nonce.
 *
 * Whether to answer at all is not decided here. That is
 * [OpdsCredentialPolicy.answer]'s, asked first.
 */
internal class OpdsDigest private constructor(
    private val realm: String,
    private val nonce: String,
    private val opaque: String?,
    val algorithm: Algorithm,
    /** Whether the server asked for `qop=auth`; without it the answer is RFC 2069's. */
    private val usesQop: Boolean,
    /** Whether the server asked for the username hashed as well (RFC 7616 §3.4.4). */
    private val userhash: Boolean,
) {
    /** The hashes a challenge may name, strongest last. */
    enum class Algorithm(val token: String, val hash: String, val isSession: Boolean) {
        MD5("MD5", "MD5", false),
        MD5_SESSION("MD5-sess", "MD5", true),
        SHA_256("SHA-256", "SHA-256", false),
        SHA_256_SESSION("SHA-256-sess", "SHA-256", true),
    }

    /**
     * The `Authorization` header that answers this challenge.
     *
     * @param method the request's method: `GET`.
     * @param uri the request's target as it is sent: the path and its query.
     * @param cnonce the client's own nonce; a test passes the one its vector
     *   was computed with.
     */
    fun authorization(
        username: String, password: String, method: String, uri: String, cnonce: String = newCnonce(),
    ): String {
        var ha1 = hash("$username:$realm:$password")
        if (algorithm.isSession) ha1 = hash("$ha1:$nonce:$cnonce")
        val ha2 = hash("$method:$uri")
        val response = if (usesQop) hash("$ha1:$nonce:$NONCE_COUNT:$cnonce:auth:$ha2") else hash("$ha1:$nonce:$ha2")

        val fields = ArrayList<String>()
        fields.add("username=${quoted(if (userhash) hash("$username:$realm") else username)}")
        fields.add("realm=${quoted(realm)}")
        fields.add("nonce=${quoted(nonce)}")
        fields.add("uri=${quoted(uri)}")
        fields.add("algorithm=${algorithm.token}")
        fields.add("response=\"$response\"")
        if (usesQop) {
            fields.add("qop=auth")
            fields.add("nc=$NONCE_COUNT")
        }
        if (usesQop || algorithm.isSession) fields.add("cnonce=${quoted(cnonce)}")
        if (opaque != null) fields.add("opaque=${quoted(opaque)}")
        if (userhash) fields.add("userhash=true")
        return "Digest " + fields.joinToString(", ")
    }

    private fun hash(text: String): String =
        MessageDigest.getInstance(algorithm.hash).digest(text.encodeToByteArray()).joinToString("") { "%02x".format(it) }

    companion object {
        /**
         * Every request answers a challenge of its own, with a nonce the
         * server has just made, so the count is always the first.
         */
        private const val NONCE_COUNT = "00000001"

        /**
         * The Digest challenge to answer among those a 401 carried: the one
         * with the strongest hash this can compute, or null when none can be
         * answered (no Digest challenge, an unknown hash, `auth-int` alone).
         */
        fun strongest(challenges: List<Challenge>): OpdsDigest? =
            challenges.mapNotNull(::of).maxByOrNull { it.algorithm.ordinal }

        fun of(challenge: Challenge): OpdsDigest? {
            if (!challenge.scheme.equals("Digest", ignoreCase = true)) return null
            val fields = challenge.authParams
            val nonce = fields["nonce"] ?: return null
            val named = fields["algorithm"] ?: Algorithm.MD5.token
            val algorithm = Algorithm.entries.firstOrNull { it.token.equals(named, ignoreCase = true) } ?: return null
            val offered = fields["qop"]?.split(',')?.map { it.trim().lowercase() }
            // `auth-int` signs the request's body, which a GET has none of
            // and this does not do.
            if (offered != null && "auth" !in offered) return null
            return OpdsDigest(
                realm = fields["realm"] ?: "",
                nonce = nonce,
                opaque = fields["opaque"],
                algorithm = algorithm,
                usesQop = offered != null,
                userhash = fields["userhash"].equals("true", ignoreCase = true),
            )
        }

        /** A value as a quoted string: a quote or a backslash inside it escaped. */
        private fun quoted(value: String): String = "\"" + value.replace("\\", "\\\\").replace("\"", "\\\"") + "\""

        private val random = SecureRandom()

        private fun newCnonce(): String {
            val bytes = ByteArray(16)
            random.nextBytes(bytes)
            return bytes.joinToString("") { "%02x".format(it) }
        }
    }
}
