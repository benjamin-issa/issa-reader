package com.benjaminissa.issareader.core.opds

import java.net.URI

/**
 * One page of an OPDS catalog, whichever generation wrote it.
 *
 * OPDS 1.x is an Atom feed and OPDS 2.0 a JSON document; both are read into
 * this, so nothing above the parsers knows which a catalog speaks. Everything
 * here came from a server the reader typed an address for and nothing else
 * vouches for: every URL has been resolved against the feed's own address
 * and is `http` or `https`, every string has been cut to a length a list
 * can draw, and a field the feed left out is empty rather than a failure.
 */
data class OpdsFeed(
    val title: String,
    val kind: Kind,
    val entries: List<OpdsEntry> = emptyList(),
    /** The page after this one, when the catalog pages its lists. */
    val next: URI? = null,
    /** How to search this catalog, when it says how. */
    val search: OpdsSearchLink? = null,
    /** The catalog's first page. */
    val start: URI? = null,
    /** The page this one was reached from. */
    val up: URI? = null,
) {
    /**
     * Whether a page lists places to go or books to get. A page that does
     * both — OPDS 2.0 allows it, and sloppy 1.x feeds do it — counts as an
     * acquisition feed: its entries each say which they are.
     */
    enum class Kind { NAVIGATION, ACQUISITION }
}

/** One row of a feed: somewhere to go, or a book. */
data class OpdsEntry(
    /**
     * The entry's own identifier, or, for a feed that gave none, the address
     * it points at. Never empty.
     */
    val id: String,
    val title: String,
    val authors: List<String> = emptyList(),
    /** Plain text: a feed's HTML is stripped before it gets here. */
    val summary: String? = null,
    val cover: URI? = null,
    val thumbnail: URI? = null,
    val content: Content,
    /**
     * The heading this entry sits under, for an OPDS 2.0 page laid out in
     * groups. Null everywhere else.
     */
    val group: String? = null,
) {
    sealed interface Content {
        /** Another page of the catalog. */
        data class Navigation(val url: URI) : Content

        /** A book, with every way the catalog offers to get it. */
        data class Publication(val links: List<OpdsAcquisitionLink>) : Content
    }

    /** Whether this is a book rather than a place to go. */
    val isPublication: Boolean get() = content is Content.Publication

    /**
     * The one link this book can be downloaded through, or null when the
     * catalog offers it only in ways this app does not take: another format,
     * or a link that lends, sells or samples
     * ([OpdsAcquisitionLink.isDownloadableEpub]). An entry with no such link
     * is shown as "Not supported".
     */
    val download: OpdsAcquisitionLink?
        get() = (content as? Content.Publication)?.links?.firstOrNull { it.isDownloadableEpub }

    /** The smaller picture where the feed gave one, for a row; else the cover. */
    val listImage: URI? get() = thumbnail ?: cover

    /** "Mary Shelley", "Jacob Grimm, Wilhelm Grimm". */
    val byline: String get() = authors.joinToString(", ")
}

/** One way a catalog offers to get a book. */
data class OpdsAcquisitionLink(
    val url: URI,
    /** The media type the feed states for the file, parameters and all. */
    val type: String?,
    val rel: String,
    /** The file's size in bytes, when the feed states one. */
    val size: Long? = null,
) {
    /**
     * The format rule: an EPUB, offered outright.
     *
     * By the stated type and relation alone. A link with no type is not
     * guessed at from its file name, and a PDF, MOBI or kepub is refused
     * however it is offered: the file would be fetched only to be turned
     * away by the importer.
     */
    val isDownloadableEpub: Boolean
        get() {
            if (rel != ACQUISITION && rel != OPEN_ACCESS) return false
            val type = type ?: return false
            val media = type.split(';').firstOrNull { it.isNotEmpty() } ?: type
            return media.trimmingOpdsSpaces().lowercase() == EPUB_TYPE
        }

    companion object {
        /**
         * The two relations that hand over the file itself, to anyone who may
         * read the feed. Every other acquisition relation — borrow, buy,
         * sample, subscribe — starts a transaction this app does not carry
         * out.
         */
        const val ACQUISITION = "http://opds-spec.org/acquisition"
        const val OPEN_ACCESS = "http://opds-spec.org/acquisition/open-access"

        /** The only format this app opens. */
        const val EPUB_TYPE = "application/epub+zip"
    }
}

/** How a catalog says it can be searched. */
sealed interface OpdsSearchLink {
    /**
     * An OpenSearch description document, which has to be fetched to learn
     * the address a search is sent to.
     */
    data class Description(val url: URI) : OpdsSearchLink

    /**
     * The address itself, with a placeholder for the words: OpenSearch's
     * `{searchTerms}` or OPDS 2.0's `{?query}`. Kept as written, since a
     * template is not a URL until it is filled in, with the feed's address to
     * resolve it against.
     */
    data class Template(val template: String, val base: URI) : OpdsSearchLink
}

/**
 * What a catalog's document could not be read as.
 *
 * Swift's `OPDSError` enum, as a sealed exception hierarchy: equal by kind
 * and payload, as the enum is `Equatable`, so a caller can compare against a
 * fresh instance (`error == OpdsError.Unreachable()`).
 */
sealed class OpdsError(private val label: String) : Exception(label) {
    /** Nothing answered: no route, refused, timed out, or TLS failed. */
    class Unreachable : OpdsError("unreachable")

    /**
     * Something answered, and it is not an OPDS catalog: a web page, an error
     * status, a feed that will not parse.
     */
    class NotACatalog : OpdsError("notACatalog")

    /**
     * The catalog wants a username and password, and was sent none or refused
     * the ones it was sent.
     */
    class SignInRequired : OpdsError("signInRequired")

    /**
     * The catalog wants a kind of sign-in this app does not do: OAuth, a
     * library card flow, a bearer token.
     */
    class UnsupportedSignIn : OpdsError("unsupportedSignIn")

    /** The catalog's server said it had a problem of its own (a 5xx). */
    class Server(val status: Int) : OpdsError("server(status: $status)")

    /** The answer was larger than a feed, a cover or a book is allowed to be. */
    class TooLarge : OpdsError("tooLarge")

    /** A book's link gave something that is not an EPUB file. */
    class NotABook : OpdsError("notABook")

    /**
     * The download was stopped before it finished. Never thrown by the
     * client, where a cancelled caller is cancelled as any coroutine is; it is
     * how the app's catalog list names that ending.
     */
    class Cancelled : OpdsError("cancelled")

    // By the label, which carries the one payload there is.
    final override fun equals(other: Any?): Boolean = other is OpdsError && other.label == label

    final override fun hashCode(): Int = label.hashCode()

    /** The case as Swift's `String(describing:)` gives it, for a log line. */
    final override fun toString(): String = label
}
