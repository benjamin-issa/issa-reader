package com.benjaminissa.issareader.epub

/**
 * What the renderer and the note finder have to agree about a chapter's XHTML.
 *
 * The renderer turns a chapter into text and numbers its links as it goes; the
 * note finder, at the moment a link is tapped, reads the same file again and
 * has to find that link by its number, and to know a paragraph when it sees
 * one. Two lists of either would drift, and a drift here opens the wrong note.
 */
object ChapterMarkup {
    /** The elements that make a paragraph of their own. */
    private val blockElements = setOf(
        "p", "div", "section", "article", "h1", "h2", "h3", "h4", "h5", "h6",
        "blockquote", "li", "ul", "ol", "figure", "figcaption", "header",
        "footer", "main", "aside", "hr", "table", "tr", "dd", "dt", "dl",
    )

    fun isBlock(name: String): Boolean = name.lowercase() in blockElements

    private val headings = setOf("h1", "h2", "h3", "h4", "h5", "h6")

    internal fun isHeading(name: String): Boolean = name.lowercase() in headings

    /**
     * The elements the renderer never looks inside, so a link in one has no
     * place on the page and is given no number.
     */
    private val unreadElements = setOf("script", "style", "head", "title", "br", "img", "image")

    /**
     * The href of an element that is a link: an `<a>` that goes somewhere, as
     * opposed to the `<a id="page_12"/>` that only marks a place.
     */
    fun linkHref(node: EpubXmlNode): String? =
        if (node.name.lowercase() == "a") node["href"]?.nonEmpty else null

    /**
     * The name of a place marked as it was before an id could do it:
     * `<a name="_ftn1">`. Books made with a word processor still mark their
     * notes this way, and nothing else. An id of the same name is the one meant.
     */
    fun anchorName(node: EpubXmlNode): String? =
        if (node.name.lowercase() == "a") node["name"]?.nonEmpty else null

    /** Every link in a document's body, in the order the renderer numbers them. */
    fun links(root: EpubXmlNode): List<EpubXmlNode> {
        val found = ArrayList<EpubXmlNode>()
        fun walk(node: EpubXmlNode) {
            if (node.name.lowercase() in unreadElements) return
            if (linkHref(node) != null) found.add(node)
            for (child in node.children) walk(child)
        }
        walk(root.firstDescendant("body") ?: root)
        return found
    }

    /**
     * The words an element carries in one attribute, lowercased, with any
     * vocabulary prefix taken off: `epub:type="z3998:noteref"` says `noteref`.
     *
     * Both spellings of the attribute are read, because [EpubXml] indexes a
     * prefixed one under its local name too and books use other prefixes.
     */
    private fun words(node: EpubXmlNode, vararg attributes: String): Set<String> =
        attributes.mapNotNull { node[it] }
            .flatMap { declared -> declared.lowercase().swiftSplit { it.isSwiftWhitespace() } }
            .map { word -> word.swiftSplit(':').lastOrNull() ?: word }
            .toSet()

    /** Whether the publisher marked this link as the number of a note. */
    fun isMarkedNoteReference(node: EpubXmlNode): Boolean =
        "noteref" in words(node, "epub:type", "type") || "doc-noteref" in words(node, "role")

    /** Whether the publisher marked this link as the way back from a note. */
    internal fun isMarkedBackLink(node: EpubXmlNode): Boolean =
        "backlink" in words(node, "epub:type", "type") || "doc-backlink" in words(node, "role")

    private val noteTypes = setOf("footnote", "endnote", "rearnote", "note")
    private val noteRoles = setOf("doc-footnote", "doc-endnote")

    /**
     * Whether the publisher marked this element as one note.
     *
     * `endnote`, `rearnote` and `note` are deprecated in the EPUB vocabulary
     * and still occur. The plurals, `footnotes` and `endnotes`, are the lists
     * that hold them, and are not here.
     */
    internal fun isMarkedNote(node: EpubXmlNode): Boolean =
        words(node, "epub:type", "type").any { it in noteTypes } || words(node, "role").any { it in noteRoles }
}
