package com.benjaminissa.issareader.epub

import com.benjaminissa.issareader.core.opds.OpdsAcquisitionLink
import com.benjaminissa.issareader.core.opds.OpdsDecoding
import com.benjaminissa.issareader.core.opds.OpdsEntry
import com.benjaminissa.issareader.core.opds.OpdsError
import com.benjaminissa.issareader.core.opds.OpdsFeed
import com.benjaminissa.issareader.core.opds.OpdsSearch
import com.benjaminissa.issareader.core.opds.OpdsSearchLink
import com.benjaminissa.issareader.core.opds.OpdsText
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.booleanOrNull
import kotlinx.serialization.json.doubleOrNull
import java.net.URI

/**
 * Reads OPDS 2.0: a catalog page written as JSON.
 *
 * Into the same model as the Atom reader, so a list cannot tell the two
 * apart. Read as a tree of JSON values rather than into typed classes,
 * because half the format's fields come in more than one shape — a relation
 * is a string or a list of them, an author a string, an object or a list of
 * either — and a document with one field in a shape nobody expected should
 * lose that field, not the page.
 */
object Opds2 {
    /**
     * @param url the address the document was served from.
     * @throws OpdsError.NotACatalog for JSON that is not a catalog page.
     */
    fun feed(data: ByteArray, url: URI): OpdsFeed {
        val root = try {
            decodeUtf8OrNull(data)?.let { Json.parseToJsonElement(it) } as? JsonObject
        } catch (_: Exception) {
            null
        }
        val metadata = root?.get("metadata") as? JsonObject
        if (root == null || metadata == null ||
            listOf("links", "navigation", "publications", "groups").none { root[it] is JsonArray }
        ) {
            throw OpdsError.NotACatalog()
        }

        val entries = ArrayList<OpdsEntry>()
        val seen = HashSet<String>()
        fun add(found: List<OpdsEntry>) {
            for (entry in found) {
                if (entries.size < OpdsAtom.MAXIMUM_ENTRIES && seen.add(entry.id)) entries.add(entry)
            }
        }
        add(collection(root, url, group = null))
        for (group in (root["groups"] as? JsonArray ?: emptyList<JsonElement>()).take(200)) {
            if (group !is JsonObject) continue
            val title = (group["metadata"] as? JsonObject)?.let { string(it["title"]) }
            add(collection(group, url, group = title?.let { OpdsText.line(it) }))
        }

        val links = links(root["links"], url)
        return OpdsFeed(
            title = OpdsText.line(string(metadata["title"]) ?: ""),
            kind = if (entries.any { it.isPublication }) OpdsFeed.Kind.ACQUISITION else OpdsFeed.Kind.NAVIGATION,
            entries = entries,
            next = links.firstOrNull { "next" in it.rels }?.url,
            search = search(links, url),
            start = links.firstOrNull { "start" in it.rels }?.url,
            up = links.firstOrNull { "up" in it.rels }?.url,
        )
    }

    // Collections

    /**
     * The places and the books one collection lists: the page itself, or one
     * of its groups.
     */
    private fun collection(source: JsonObject, base: URI, group: String?): List<OpdsEntry> {
        val places = links(source["navigation"], base).mapNotNull { link ->
            val url = link.url ?: return@mapNotNull null
            OpdsEntry(
                id = url.toString(),
                title = link.title.ifEmpty { "Untitled" },
                content = OpdsEntry.Content.Navigation(url),
                group = group,
            )
        }
        val books = (source["publications"] as? JsonArray ?: emptyList<JsonElement>()).take(OpdsAtom.MAXIMUM_ENTRIES)
            .mapNotNull { (it as? JsonObject)?.let { book -> publication(book, base, group) } }
        return places + books
    }

    private fun publication(source: JsonObject, base: URI, group: String?): OpdsEntry? {
        val metadata = source["metadata"] as? JsonObject ?: JsonObject(emptyMap())
        val links = links(source["links"], base)
        val acquisitions = links.mapNotNull { link ->
            val url = link.url ?: return@mapNotNull null
            val rel = link.rels.firstOrNull { it.startsWith(OpdsAtom.ACQUISITION_PREFIX) } ?: return@mapNotNull null
            OpdsAcquisitionLink(url, link.type.ifEmpty { null }, rel)
        }

        val title = OpdsText.line(string(metadata["title"]) ?: "")
        var id = OpdsText.line(string(metadata["identifier"]) ?: "", limit = 1000)
        if (id.isEmpty()) {
            id = links.firstOrNull { "self" in it.rels }?.url?.toString()
                ?: acquisitions.firstOrNull()?.url?.toString() ?: title
        }
        if (id.isEmpty()) return null

        // Widest first where the catalog gave sizes; as listed where it did
        // not, which by convention is the cover first.
        val images = links(source["images"], base).filter { it.url != null }
        val sized = images.filter { it.width != null }.sortedByDescending { it.width ?: 0.0 }
        val cover = sized.firstOrNull() ?: images.firstOrNull()
        val thumbnail = if (sized.size > 1) sized.last() else null

        val summary = string(metadata["description"])?.let { OpdsText.plain(it) }?.ifEmpty { null }
        return OpdsEntry(
            id = id,
            title = title.ifEmpty { "Untitled" },
            authors = names(metadata["author"]).take(OpdsAtom.MAXIMUM_AUTHORS),
            summary = summary,
            cover = cover?.url,
            thumbnail = thumbnail?.url,
            content = OpdsEntry.Content.Publication(acquisitions),
            group = group,
        )
    }

    // Links

    private class Link(
        val rels: List<String>,
        val type: String,
        val href: String,
        val url: URI?,
        val title: String,
        val width: Double?,
    )

    private fun links(value: JsonElement?, base: URI): List<Link> =
        (value as? JsonArray ?: emptyList<JsonElement>()).take(OpdsAtom.MAXIMUM_ENTRIES).mapNotNull { item ->
            val source = item as? JsonObject ?: return@mapNotNull null
            val href = text(source["href"]) ?: return@mapNotNull null
            val rels = when (val rel = source["rel"]) {
                is JsonArray -> rel.mapNotNull(::text)
                else -> listOfNotNull(text(rel))
            }
            val isTemplated = (source["templated"] as? JsonPrimitive)?.takeIf { !it.isString }?.booleanOrNull ?: false
            Link(
                rels = rels,
                type = (text(source["type"]) ?: "").lowercase(),
                href = href,
                // A template is not an address until it is filled in.
                url = if (isTemplated) null else OpdsAtom.resolve(href, base),
                title = OpdsText.line(string(source["title"]) ?: ""),
                width = (source["width"] as? JsonPrimitive)?.takeIf { !it.isString }?.doubleOrNull,
            )
        }

    private fun search(links: List<Link>, base: URI): OpdsSearchLink? {
        val offered = links.filter { "search" in it.rels }
        offered.firstOrNull { OpdsSearch.hasTerms(it.href) }?.let { return OpdsSearchLink.Template(it.href, base) }
        val described = offered.firstOrNull { it.type.contains("opensearchdescription") }
        return described?.url?.let { OpdsSearchLink.Description(it) }
    }

    // Values that come in several shapes

    /** A JSON string, and nothing else. */
    private fun text(value: JsonElement?): String? = (value as? JsonPrimitive)?.takeIf { it.isString }?.content

    /** A string, or the first value of a language map (`{"en": "…"}`). */
    private fun string(value: JsonElement?): String? = when (value) {
        is JsonObject -> text(value["en"]) ?: value.keys.sorted().firstNotNullOfOrNull { text(value[it]) }
        else -> text(value)
    }

    /** Contributors: a name, an object with a `name`, or a list of either. */
    private fun names(value: JsonElement?): List<String> {
        val found: List<String> = when {
            value is JsonArray -> value.take(OpdsAtom.MAXIMUM_AUTHORS).flatMap(::names)
            value is JsonObject && "name" in value -> listOfNotNull(string(value["name"]))
            else -> listOfNotNull(string(value))
        }
        return found.map { OpdsText.line(it, limit = 200) }.filter { it.isNotEmpty() }
    }
}

/**
 * Reads whatever a catalog served, in whichever generation it speaks.
 *
 * The [OpdsDecoding] the app hands to `OpdsClient`.
 */
class OpdsDocuments : OpdsDecoding {
    internal enum class Format { ATOM, JSON }

    override fun feed(data: ByteArray, contentType: String?, url: URI): OpdsFeed = when (format(data, contentType)) {
        Format.ATOM -> OpdsAtom.feed(data, url)
        Format.JSON -> Opds2.feed(data, url)
        null -> throw OpdsError.NotACatalog()
    }

    override fun searchTemplate(fromDescription: ByteArray): String? = OpenSearchDescription.template(fromDescription)

    companion object {
        /**
         * Which reader a body goes to: by its first byte where that settles
         * it, since catalogs serve Atom as `text/xml`, JSON as `text/plain`
         * and either as nothing at all; by the content type otherwise.
         */
        internal fun format(data: ByteArray, contentType: String?): Format? {
            var start = 0
            val end = minOf(data.size, 512)
            if (end >= 3 && data[0] == 0xEF.toByte() && data[1] == 0xBB.toByte() && data[2] == 0xBF.toByte()) start = 3
            val first = (start until end).firstOrNull { !isAsciiWhitespace(data[it]) }?.let { data[it] }
            when (first) {
                '<'.code.toByte() -> return Format.ATOM
                '{'.code.toByte() -> return Format.JSON
            }
            val type = contentType?.lowercase() ?: ""
            if (type.contains("json")) return Format.JSON
            if (type.contains("xml")) return Format.ATOM
            return null
        }

        private fun isAsciiWhitespace(byte: Byte): Boolean =
            byte == 0x20.toByte() || byte == 0x09.toByte() || byte == 0x0A.toByte() || byte == 0x0D.toByte()
    }
}
