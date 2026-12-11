package com.benjaminissa.issareader.epub

import com.benjaminissa.issareader.core.networking.isWebLink
import com.benjaminissa.issareader.core.opds.OpdsAcquisitionLink
import com.benjaminissa.issareader.core.opds.OpdsAddress
import com.benjaminissa.issareader.core.opds.OpdsEntry
import com.benjaminissa.issareader.core.opds.OpdsError
import com.benjaminissa.issareader.core.opds.OpdsFeed
import com.benjaminissa.issareader.core.opds.OpdsSearch
import com.benjaminissa.issareader.core.opds.OpdsSearchLink
import com.benjaminissa.issareader.core.opds.OpdsText
import java.net.URI

/**
 * Reads OPDS 1.x: a catalog page written as an Atom feed.
 *
 * Forgiving about everything but being a feed. Catalogs in the wild leave
 * out ids, types and relations, write links relative to wherever they were
 * served from, and put HTML in their summaries; each of those has an answer
 * here, and an entry that still cannot be made sense of is left out rather
 * than failing the page. Nothing in a feed is trusted: links that are not
 * `http` or `https` are dropped, text is stripped to plain text and cut to
 * length, and a page is cut off at [MAXIMUM_ENTRIES].
 */
object OpdsAtom {
    /** The most rows one page may add to a list. */
    const val MAXIMUM_ENTRIES = 2000

    /** The most links read from one entry, and people from one byline. */
    internal const val MAXIMUM_LINKS = 64
    internal const val MAXIMUM_AUTHORS = 20

    /**
     * @param url the address the feed was served from.
     * @throws OpdsError.NotACatalog for anything that is not an Atom feed.
     */
    fun feed(data: ByteArray, url: URI): OpdsFeed {
        val root = try {
            parse(data)
        } catch (_: Exception) {
            throw OpdsError.NotACatalog()
        }
        if (root.name != "feed") throw OpdsError.NotACatalog()
        val base = rebased(url, root)
        val links = root.children("link").take(MAXIMUM_LINKS).map { Link(it, base) }

        val entries = ArrayList<OpdsEntry>()
        val seen = HashSet<String>()
        for (node in root.children("entry").take(MAXIMUM_ENTRIES)) {
            val entry = entry(node, base) ?: continue
            if (seen.add(entry.id)) entries.add(entry)
        }

        return OpdsFeed(
            title = OpdsText.line(root.firstChild("title")?.let(::text) ?: ""),
            kind = kind(links, entries),
            entries = entries,
            next = links.firstOrNull { it.rel == "next" }?.url,
            search = search(links, base),
            start = links.firstOrNull { it.rel == "start" }?.url,
            up = links.firstOrNull { it.rel == "up" }?.url,
        )
    }

    /**
     * A catalog's XML, read as catalogs in the wild write it. Some put a
     * newline, or a byte-order mark and a newline, before the declaration,
     * which XML allows only at the very start; some write HTML's names for
     * characters (`&nbsp;`, `&eacute;`) in a summary, which XML does not
     * define. Neither stops the page being read.
     *
     * @throws EpubError.MalformedPackage for anything else that is not
     *   well-formed.
     */
    internal fun parse(data: ByteArray): EpubXmlNode {
        val lead = leadingBlanks(data)
        // A mark among them still says the encoding, as it would have first.
        val body = when {
            lead == 0 -> data
            hasByteOrderMark(data, lead) -> UTF8_MARK + data.copyOfRange(lead, data.size)
            else -> data.copyOfRange(lead, data.size)
        }
        return EpubXml.parse(body, substitutingHtmlEntities = true)
    }

    /** How many bytes of whitespace and UTF-8 byte-order marks a document starts with, in any order. */
    internal fun leadingBlanks(data: ByteArray): Int {
        var at = 0
        while (at < data.size) {
            at += when {
                data[at] == 0x20.toByte() || data[at] == 0x09.toByte() || data[at] == 0x0A.toByte() || data[at] == 0x0D.toByte() -> 1
                isByteOrderMark(data, at) -> UTF8_MARK.size
                else -> return at
            }
        }
        return at
    }

    private fun hasByteOrderMark(data: ByteArray, before: Int): Boolean = (0 until before).any { isByteOrderMark(data, it) }

    private fun isByteOrderMark(data: ByteArray, at: Int): Boolean =
        at + UTF8_MARK.size <= data.size && (UTF8_MARK.indices).all { data[at + it] == UTF8_MARK[it] }

    private val UTF8_MARK = byteArrayOf(0xEF.toByte(), 0xBB.toByte(), 0xBF.toByte())

    // Links

    internal const val ACQUISITION_PREFIX = "http://opds-spec.org/acquisition"

    /**
     * The relations a cover has gone by, OPDS's own and the Stanza names
     * older servers still write.
     */
    private val coverRelations = setOf(
        "http://opds-spec.org/image", "http://opds-spec.org/cover", "x-stanza-cover-image",
    )
    private val thumbnailRelations = setOf(
        "http://opds-spec.org/image/thumbnail", "http://opds-spec.org/thumbnail",
        "x-stanza-cover-image-thumbnail",
    )

    private class Link(node: EpubXmlNode, base: URI) {
        val rel: String = (node["rel"] ?: "").trimmingWhitespace()

        /** The media type as written, in lower case, parameters included. */
        val type: String = (node["type"] ?: "").lowercase()

        /** The `href` as written, for a search template, which is not a URL. */
        val href: String = (node["href"] ?: "").trimmingWhitespaceAndNewlines()

        /** The `href` resolved against the feed, when it is a web address. */
        val url: URI? = resolve(href, base)
        val length: Long? = node["length"]?.let(::swiftInt)?.takeIf { it > 0 }

        val isAcquisition: Boolean get() = rel.startsWith(ACQUISITION_PREFIX)

        /**
         * A link to another page of a catalog, by its type: a feed, in
         * either generation, and not a single entry's own document.
         */
        val isFeed: Boolean
            get() = (type.contains("application/atom+xml") && !type.contains("type=entry")) ||
                type.contains("application/opds+json")
    }

    /**
     * A feed's or an entry's `href`, made absolute. Null for anything that is
     * not a web address once resolved: `javascript:`, `file:`, `data:`.
     */
    fun resolve(href: String, against: URI): URI? = OpdsAddress.resolve(href, against)?.takeIf { it.isWebLink }

    /**
     * The address relative links are read against: the feed's own, moved by
     * an `xml:base` when the element carries one.
     */
    private fun rebased(url: URI, node: EpubXmlNode): URI {
        val written = node["xml:base"] ?: return url
        return resolve(written, url) ?: url
    }

    private fun search(links: List<Link>, base: URI): OpdsSearchLink? {
        val offered = links.filter { it.rel == "search" }
        // The address itself, where the feed gives it, saves fetching the
        // description that would only repeat it.
        offered.firstOrNull { it.isFeed && OpdsSearch.hasTerms(it.href) }?.let {
            return OpdsSearchLink.Template(it.href, base)
        }
        val described = offered.firstOrNull { it.type.contains("opensearchdescription") }
        return described?.url?.let { OpdsSearchLink.Description(it) }
    }

    private fun kind(links: List<Link>, entries: List<OpdsEntry>): OpdsFeed.Kind {
        if (entries.any { it.isPublication }) return OpdsFeed.Kind.ACQUISITION
        val own = links.firstOrNull { it.rel == "self" }?.type ?: ""
        return if (own.contains("kind=acquisition")) OpdsFeed.Kind.ACQUISITION else OpdsFeed.Kind.NAVIGATION
    }

    // Entries

    private fun entry(node: EpubXmlNode, feedBase: URI): OpdsEntry? {
        val base = rebased(feedBase, node)
        val links = node.children("link").take(MAXIMUM_LINKS).map { Link(it, base) }

        val content: OpdsEntry.Content = if (links.any { it.isAcquisition }) {
            // A book, whatever else it links to. One whose every link is
            // unusable is still listed, as a book this app cannot get.
            OpdsEntry.Content.Publication(
                links.filter { it.isAcquisition }.mapNotNull { link ->
                    link.url?.let { OpdsAcquisitionLink(it, link.type.ifEmpty { null }, link.rel, link.length) }
                },
            )
        } else {
            OpdsEntry.Content.Navigation(navigationTarget(links) ?: return null)
        }

        val title = OpdsText.line(node.firstChild("title")?.let(::text) ?: "")
        var id = OpdsText.line(node.firstChild("id")?.allText ?: "", limit = 1000)
        if (id.isEmpty()) {
            id = when (content) {
                is OpdsEntry.Content.Navigation -> content.url.toString()
                is OpdsEntry.Content.Publication -> content.links.firstOrNull()?.url?.toString() ?: title
            }
        }
        if (id.isEmpty()) return null

        var people = node.children("author").mapNotNull { it.firstChild("name")?.let(::text) }
        if (people.isEmpty()) people = node.children("creator").map(::text)
        val authors = people.map { OpdsText.line(it, limit = 200) }.filter { it.isNotEmpty() }

        val summary = listOf(node.firstChild("summary"), node.firstChild("content"))
            .mapNotNull { it?.let(::text) }
            .map { OpdsText.plain(it) }
            .firstOrNull { it.isNotEmpty() }

        return OpdsEntry(
            id = id,
            title = title.ifEmpty { "Untitled" },
            authors = authors.take(MAXIMUM_AUTHORS),
            summary = summary,
            cover = links.firstOrNull { it.rel in coverRelations }?.url,
            thumbnail = links.firstOrNull { it.rel in thumbnailRelations }?.url,
            content = content,
        )
    }

    /**
     * Where an entry that is not a book leads.
     *
     * In the order a tidy catalog would say it, down to the least a sloppy
     * one gets away with: a subsection, a link typed as a catalog page, any
     * link typed as a feed, and last a link that says nothing about itself
     * at all. A link typed as a web page is never followed: it is not a
     * page of the catalog.
     */
    private fun navigationTarget(links: List<Link>): URI? {
        val usable = links.filter { it.url != null && it.rel != "self" && !it.type.startsWith("image/") }
        val choice = usable.firstOrNull { it.rel == "subsection" && !it.type.contains("html") }
            ?: usable.firstOrNull { it.isFeed && it.type.contains("opds-catalog") }
            ?: usable.firstOrNull { it.isFeed }
            ?: usable.firstOrNull { it.type.isEmpty() && (it.rel.isEmpty() || it.rel == "alternate") }
        return choice?.url
    }

    // Text

    private val blocks = setOf("p", "div", "li", "blockquote", "h1", "h2", "h3", "h4", "h5", "h6")

    /**
     * An element's text, with the paragraph breaks its XHTML children would
     * have drawn: `content type="xhtml"` arrives as elements, not as markup
     * in a string, and read flat its paragraphs run together.
     */
    private fun text(node: EpubXmlNode): String {
        if (node.children.isEmpty()) return node.text
        val out = StringBuilder(node.text)
        for (child in node.children) {
            val name = child.name.lowercase()
            if (name == "br") out.append('\n')
            val isBlock = name in blocks
            if (isBlock) out.append("\n\n")
            out.append(text(child))
            if (isBlock) out.append("\n\n")
            out.append(child.tail)
        }
        return out.toString()
    }
}

/**
 * Reads an OpenSearch description document for the one thing a catalog
 * needs from it: the address a search is sent to.
 */
object OpenSearchDescription {
    /**
     * The template for catalog results, as written, or null when the
     * document offers none.
     *
     * A description usually lists several: a web page of results, an RSS
     * feed, suggestions as you type. Only one that answers with a catalog
     * page is any use here, preferring the one that says so outright.
     */
    fun template(data: ByteArray): String? {
        val root = try {
            OpdsAtom.parse(data)
        } catch (_: Exception) {
            return null
        }
        if (root.name.lowercase() != "opensearchdescription") return null
        val offered = root.children.filter { it.name.lowercase() == "url" }.take(32).mapNotNull { node ->
            val type = (node["type"] ?: "").lowercase()
            val relations = (node["rel"] ?: "results").lowercase().split(' ')
            val template = node["template"]
            if ("results" !in relations || template == null || !OpdsSearch.hasTerms(template)) return@mapNotNull null
            when {
                type.contains("application/atom+xml") -> template to (if (type.contains("opds-catalog")) 3 else 2)
                type.contains("application/opds+json") -> template to 2
                else -> null
            }
        }
        return offered.maxByOrNull { it.second }?.first
    }
}
