package com.benjaminissa.issareader.core.opds

import com.benjaminissa.issareader.core.networking.isWebLink
import java.net.URI

/**
 * Building the address a catalog search is sent to.
 *
 * Catalogs say how in two dialects. OpenSearch, which OPDS 1.x borrows,
 * writes `…/search?q={searchTerms}&page={startPage?}`; OPDS 2.0 writes a URI
 * template, `…/search{?query}`. Both are filled in here, by one small
 * expander that knows the handful of names either uses, so nothing above it
 * has to know which dialect a catalog speaks.
 */
object OpdsSearch {
    /**
     * The search address for [query], or null when the template has no place
     * for the words, or fills in to something that is not a web address.
     *
     * @param base the address of the document the template came from, for a
     *   template written relative to it.
     */
    fun url(template: String, base: URI, query: String): URI? {
        if (!hasTerms(template)) return null
        val filled = expand(template, query.trimmingOpdsWhitespace())
        return OpdsAddress.resolve(filled, base)?.takeIf { it.isWebLink }
    }

    /** Whether a template has somewhere to put the words. */
    fun hasTerms(template: String): Boolean =
        expressions(template).any { expression -> expression.names.any { it in termNames } }

    /** The names the reader's words go under: OpenSearch's and OPDS 2.0's. */
    private val termNames = setOf("searchTerms", "query")

    /**
     * What OpenSearch's other parameters are given when a template insists
     * on them. One marked optional (`{startPage?}`) is left empty instead.
     */
    private val defaults = mapOf(
        "startPage" to "1", "startIndex" to "1", "count" to "20",
        "language" to "*", "inputEncoding" to "UTF-8", "outputEncoding" to "UTF-8",
    )

    private class Expression(
        /** Where the expression stands in the template, braces included. */
        val start: Int,
        val end: Int,
        /** `?` or `&` for a URI template's form-style expansion; null for a plain substitution. */
        val form: Char?,
        val names: List<String>,
        /** OpenSearch's trailing `?`, by name. */
        val optional: Set<String>,
    )

    private fun expressions(template: String): List<Expression> {
        val found = ArrayList<Expression>()
        var index = 0
        while (true) {
            val open = template.indexOf('{', index)
            if (open < 0) break
            val close = template.indexOf('}', open)
            if (close < 0) break
            var inside = template.substring(open + 1, close)
            var form: Char? = null
            val first = inside.firstOrNull()
            if (first != null && first in "?&") {
                form = first
                inside = inside.substring(1)
            } else if (first != null && first in "+#./;") {
                inside = inside.substring(1)
            }
            val names = ArrayList<String>()
            val optional = HashSet<String>()
            for (raw in inside.split(',')) {
                if (raw.isEmpty()) continue
                var name = raw
                // OpenSearch marks a parameter it can do without: `{startPage?}`.
                val isOptional = name.endsWith("?")
                if (isOptional) name = name.dropLast(1)
                // A URI template's modifiers: `{query*}`, `{query:20}`.
                name.indexOf(':').takeIf { it >= 0 }?.let { name = name.substring(0, it) }
                if (name.endsWith("*")) name = name.dropLast(1)
                if (isOptional) optional.add(name)
                names.add(name)
            }
            found.add(Expression(open, close + 1, form, names, optional))
            index = close + 1
        }
        return found
    }

    private fun expand(template: String, query: String): String {
        val out = StringBuilder()
        var index = 0
        for (expression in expressions(template)) {
            out.append(template, index, expression.start)
            index = expression.end
            fun value(name: String): String? {
                if (name in termNames) return encode(query)
                if (name in expression.optional) return null
                return defaults[name]?.let(::encode)
            }
            val form = expression.form
            if (form != null) {
                val pairs = expression.names.mapNotNull { name -> value(name)?.let { "$name=$it" } }
                if (pairs.isNotEmpty()) out.append(form).append(pairs.joinToString("&"))
            } else {
                out.append(expression.names.mapNotNull(::value).joinToString(","))
            }
        }
        out.append(template, index, template.length)
        return out.toString()
    }

    /**
     * Percent-encoded down to the unreserved characters, so the words cannot
     * add a parameter, a path segment or a fragment of their own.
     */
    private fun encode(text: String): String {
        val out = StringBuilder()
        for (byte in text.encodeToByteArray()) {
            val char = (byte.toInt() and 0xFF).toChar()
            if (char in UNRESERVED) out.append(char) else out.append('%').append("%02X".format(byte.toInt() and 0xFF))
        }
        return out.toString()
    }

    /**
     * RFC 3986's unreserved set, ASCII only: a letter test would let every
     * accented letter through unencoded.
     */
    private const val UNRESERVED = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~"
}
