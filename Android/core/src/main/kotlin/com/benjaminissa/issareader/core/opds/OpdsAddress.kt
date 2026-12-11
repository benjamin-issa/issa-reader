package com.benjaminissa.issareader.core.opds

import com.benjaminissa.issareader.core.networking.isWebLink
import okhttp3.HttpUrl
import okhttp3.HttpUrl.Companion.toHttpUrlOrNull
import java.net.URI
import java.net.URISyntaxException

/**
 * Turning what someone typed into a catalog's address.
 *
 * The sign-in form's twin (`ServerAddress`), with a catalog's rules rather
 * than Storyteller's: no default port and no API path to trim, and the query
 * is kept, because some servers put the reader's key there.
 */
object OpdsAddress {
    /** One address to try. */
    data class Candidate(
        val url: URI,
        /**
         * Plain HTTP for an address typed without a scheme: tried only when
         * the `https` candidate before it got no HTTP answer at all.
         */
        val isFallback: Boolean,
    )

    /**
     * Every address worth trying, in the order to try them.
     *
     * "Typing https:// is not required": a bare address is tried over HTTPS
     * first, and over plain HTTP only if nothing spoke HTTPS there. An
     * address with a scheme is taken at its word, so a deliberate `http://`
     * on a home network is the one thing tried. `opds://`, which some
     * catalogs print as their address, names no transport and is read as a
     * bare one.
     */
    fun candidates(input: String): List<Candidate> {
        var text = input.trimmingOpdsWhitespace()
        if (text.isEmpty()) return emptyList()
        if (text.lowercase().startsWith("opds://")) text = text.substring("opds://".length)
        val scheme = typedScheme(text)
        if (scheme != null) {
            if (scheme != "http" && scheme != "https") return emptyList()
            val url = normalize(text) ?: return emptyList()
            return listOf(Candidate(url, isFallback = false))
        }
        val found = ArrayList<Candidate>(2)
        normalize("https://$text")?.let { found.add(Candidate(it, isFallback = false)) }
        normalize("http://$text")?.let { found.add(Candidate(it, isFallback = true)) }
        return found
    }

    /**
     * The scheme an address was typed with, in lower case, or null for a bare
     * one. Only what stands before the first `://` and reads as a scheme: a
     * bare address may carry a whole URL in its query.
     */
    internal fun typedScheme(text: String): String? {
        val separator = text.indexOf("://")
        if (separator <= 0) return null
        val prefix = text.substring(0, separator)
        if (!isScheme(prefix)) return null
        return prefix.lowercase()
    }

    /**
     * One `http` or `https` address, cleaned up: a host is required, the
     * fragment goes, and so does userinfo. A reader behind a password types
     * `https://ben:hunter2@books.example.org`, and kept, the whole string
     * would be stored in the catalog list and drawn on its row. The password
     * belongs in the form's own field, and from there in the Keystore.
     */
    internal fun normalize(text: String): URI? {
        val parts = Parts.of(text)
        val scheme = parts.scheme?.lowercase() ?: return null
        if (scheme != "http" && scheme != "https") return null
        val authority = parts.authority?.substringAfterLast('@') ?: return null
        if (hostOf(authority).isNullOrEmpty()) return null
        val cleaned = Parts(scheme, authority, parts.path, parts.query, fragment = null)
        // Only what can be asked for: an address OkHttp will not take is one
        // nothing could ever answer at.
        val url = uri(cleaned.toString()) ?: return null
        return if (url.toString().toHttpUrlOrNull() != null) url else null
    }

    /**
     * Whether what was typed would be spoken to in the clear whatever
     * answers: the reader wrote `http://` themselves.
     */
    fun isExplicitCleartext(input: String): Boolean = typedScheme(input.trimmingOpdsWhitespace()) == "http"

    // Resolving a feed's links

    /**
     * A link as a feed wrote it, made absolute against the address the feed
     * was served from: Foundation's `URL(string:relativeTo:).absoluteURL`.
     *
     * By RFC 3986, written out, rather than `URI.resolve`: that one follows
     * the older RFC 2396, under which `?page=2` drops the last segment of the
     * page it stands on, and `URI` itself refuses an address with a space in
     * it, which feeds in the wild are full of. A character an address cannot
     * carry as it is goes percent-encoded, as Foundation sends it.
     *
     * @return null for a reference that is empty or cannot be made an address.
     *   Whether it is a web address is the caller's to ask ([isWebLink]).
     */
    fun resolve(reference: String, base: URI): URI? {
        if (reference.isEmpty()) return null
        val r = Parts.of(reference)
        // An address of its own stands as written.
        if (r.scheme != null) return uri(reference)
        val b = Parts.of(base.toString())
        val target = when {
            r.authority != null -> Parts(b.scheme, r.authority, removingDotSegments(r.path), r.query, r.fragment)
            r.path.isEmpty() -> Parts(b.scheme, b.authority, b.path, r.query ?: b.query, r.fragment)
            r.path.startsWith("/") -> Parts(b.scheme, b.authority, removingDotSegments(r.path), r.query, r.fragment)
            else -> Parts(b.scheme, b.authority, removingDotSegments(merged(b, r.path)), r.query, r.fragment)
        }
        return uri(target.toString())
    }

    /**
     * [text] as a `URI`, with whatever an address cannot carry as it is —
     * a space, a quote, a letter outside ASCII — percent-encoded first.
     */
    fun uri(text: String): URI? {
        val parts = Parts.of(text)
        val encoded = Parts(
            parts.scheme, parts.authority, encoded(parts.path), parts.query?.let(::encoded), parts.fragment?.let(::encoded),
        )
        return try {
            URI(encoded.toString())
        } catch (_: URISyntaxException) {
            null
        }
    }

    /** An address OkHttp has been asked for, as the `URI` the rest of the app holds. */
    internal fun uri(url: HttpUrl): URI = uri(url.toString()) ?: url.toUri()

    /** The host of an authority, without its port, its brackets kept: null when the port is not a number. */
    private fun hostOf(authority: String): String? {
        if (authority.startsWith("[")) {
            val close = authority.indexOf(']')
            if (close < 0) return null
            val rest = authority.substring(close + 1)
            if (rest.isNotEmpty() && (!rest.startsWith(":") || !rest.drop(1).all { it in '0'..'9' })) return null
            return authority.substring(0, close + 1)
        }
        val colon = authority.indexOf(':')
        if (colon < 0) return authority
        if (!authority.substring(colon + 1).all { it in '0'..'9' }) return null
        return authority.substring(0, colon)
    }

    private fun isScheme(text: String): Boolean =
        text.isNotEmpty() && text[0].isAsciiLetter() &&
            text.all { it.isAsciiLetter() || it in '0'..'9' || it == '+' || it == '-' || it == '.' }

    private fun Char.isAsciiLetter(): Boolean = this in 'a'..'z' || this in 'A'..'Z'

    /** An address taken apart by RFC 3986's own expression (appendix B). */
    private class Parts(
        val scheme: String?,
        val authority: String?,
        val path: String,
        val query: String?,
        val fragment: String?,
    ) {
        override fun toString(): String = buildString {
            if (scheme != null) append(scheme).append(':')
            if (authority != null) append("//").append(authority)
            append(path)
            if (query != null) append('?').append(query)
            if (fragment != null) append('#').append(fragment)
        }

        companion object {
            fun of(text: String): Parts {
                var rest = text
                var fragment: String? = null
                rest.indexOf('#').takeIf { it >= 0 }?.let {
                    fragment = rest.substring(it + 1)
                    rest = rest.substring(0, it)
                }
                var query: String? = null
                rest.indexOf('?').takeIf { it >= 0 }?.let {
                    query = rest.substring(it + 1)
                    rest = rest.substring(0, it)
                }
                var scheme: String? = null
                val colon = rest.indexOf(':')
                if (colon > 0 && isScheme(rest.substring(0, colon))) {
                    scheme = rest.substring(0, colon)
                    rest = rest.substring(colon + 1)
                }
                var authority: String? = null
                if (rest.startsWith("//")) {
                    val end = rest.indexOf('/', startIndex = 2).let { if (it < 0) rest.length else it }
                    authority = rest.substring(2, end)
                    rest = rest.substring(end)
                }
                return Parts(scheme, authority, rest, query, fragment)
            }
        }
    }

    /** RFC 3986 §5.2.3: a relative path takes the place of the base's last segment. */
    private fun merged(base: Parts, path: String): String {
        if (base.authority != null && base.path.isEmpty()) return "/$path"
        val slash = base.path.lastIndexOf('/')
        return if (slash < 0) path else base.path.substring(0, slash + 1) + path
    }

    /** RFC 3986 §5.2.4. */
    private fun removingDotSegments(path: String): String {
        var input = path
        val output = StringBuilder()
        while (input.isNotEmpty()) {
            when {
                input.startsWith("../") -> input = input.substring(3)
                input.startsWith("./") -> input = input.substring(2)
                input.startsWith("/./") -> input = input.substring(2)
                input == "/." -> input = "/"
                input.startsWith("/../") -> {
                    input = input.substring(3)
                    output.setLength(output.lastIndexOf("/").coerceAtLeast(0))
                }
                input == "/.." -> {
                    input = "/"
                    output.setLength(output.lastIndexOf("/").coerceAtLeast(0))
                }
                input == "." || input == ".." -> input = ""
                else -> {
                    val end = input.indexOf('/', startIndex = 1).let { if (it < 0) input.length else it }
                    output.append(input, 0, end)
                    input = input.substring(end)
                }
            }
        }
        return output.toString()
    }

    /** What a path, a query or a fragment may carry as it is. */
    private const val KEPT = "-._~!$&'()*+,;=:@/?"

    private fun encoded(component: String): String {
        val out = StringBuilder(component.length)
        var index = 0
        while (index < component.length) {
            val char = component[index]
            val isEscape = char == '%' && index + 2 < component.length &&
                Character.digit(component[index + 1], 16) >= 0 && Character.digit(component[index + 2], 16) >= 0
            if (char.code < 0x80 && (char.isLetterOrDigit() || char in KEPT || isEscape)) {
                out.append(char)
                index += 1
                continue
            }
            val codePoint = component.codePointAt(index)
            for (byte in String(Character.toChars(codePoint)).encodeToByteArray()) {
                out.append('%').append("%02X".format(byte.toInt() and 0xFF))
            }
            index += Character.charCount(codePoint)
        }
        return out.toString()
    }
}

/**
 * Scheme, host and port: the one place a catalog's sign-in may be sent.
 *
 * A feed is free to point its covers and its books at any address it likes,
 * and a server is free to redirect anywhere. Neither is the catalog vouching
 * for that address, so the username and password go to the origin the reader
 * added and nowhere else: the same host over the other scheme, or on another
 * port, is somewhere else.
 */
class OpdsOrigin(scheme: String, host: String, val port: Int) {
    val scheme: String = scheme.lowercase()
    val host: String = host.lowercase()

    fun contains(url: URI): Boolean = of(url) == this

    val isEncrypted: Boolean get() = scheme == "https"

    /**
     * "http://192.168.1.10:8080": what the button that sends a password in
     * the clear names. The port is left off when it is the scheme's own.
     */
    val address: String
        get() {
            val isDefault = port == (if (scheme == "https") 443 else 80)
            val name = if (host.contains(':')) "[$host]" else host
            return "$scheme://$name" + if (isDefault) "" else ":$port"
        }

    override fun equals(other: Any?): Boolean =
        other is OpdsOrigin && other.scheme == scheme && other.host == host && other.port == port

    override fun hashCode(): Int = (scheme.hashCode() * 31 + host.hashCode()) * 31 + port

    override fun toString(): String = address

    companion object {
        /**
         * The origin of a web address, or null for anything that is not one.
         *
         * Read the way OkHttp reads the address it is about to connect to, so
         * the host compared is the host spoken to: lower case, an
         * international name in its ASCII form, the scheme's own port filled
         * in.
         */
        fun of(url: URI): OpdsOrigin? {
            if (!url.isWebLink) return null
            return url.toString().toHttpUrlOrNull()?.let(::of)
        }

        internal fun of(url: HttpUrl): OpdsOrigin = OpdsOrigin(url.scheme, url.host, url.port)
    }
}

// Foundation's character sets, where the Swift sources lean on them.

/** Unicode's White_Space: Swift's `Character.isWhitespace`, and `CharacterSet.whitespacesAndNewlines`. */
internal fun Char.isOpdsWhitespace(): Boolean = when (code) {
    in 0x0009..0x000D, 0x0020, 0x0085, 0x00A0, 0x1680, in 0x2000..0x200A, 0x2028, 0x2029, 0x202F, 0x205F, 0x3000 -> true
    else -> false
}

/** Swift's `Character.isNewline`. */
internal fun Char.isOpdsNewline(): Boolean = when (code) {
    in 0x000A..0x000D, 0x0085, 0x2028, 0x2029 -> true
    else -> false
}

/** `trimmingCharacters(in: .whitespacesAndNewlines)`. */
internal fun String.trimmingOpdsWhitespace(): String = trim { it.isOpdsWhitespace() }

/** `trimmingCharacters(in: .whitespaces)`: the space separators and tab, no newlines. */
internal fun String.trimmingOpdsSpaces(): String = trim { it.isOpdsWhitespace() && !it.isOpdsNewline() }
