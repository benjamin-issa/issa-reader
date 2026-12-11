package com.benjaminissa.issareader.epub

import com.benjaminissa.issareader.core.opds.OpdsAcquisitionLink
import com.benjaminissa.issareader.core.opds.OpdsEntry
import com.benjaminissa.issareader.core.opds.OpdsError
import com.benjaminissa.issareader.core.opds.OpdsFeed
import com.benjaminissa.issareader.core.opds.OpdsSearchLink
import com.benjaminissa.issareader.core.opds.OpdsText
import com.benjaminissa.issareader.testing.Fixtures
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test
import java.net.URI

/**
 * The hand-written catalog in `Fixtures/opds`, as the Swift tests,
 * `Tools/opds-fixture-server.py` and these all read it, in place.
 */
internal object OpdsFixture {
    /** Where the fixture catalog is taken to be served from. */
    val base = URI("https://catalog.example.org/opds/")

    fun data(name: String): ByteArray = Fixtures.epub("opds/$name").readBytes()

    /** A fixture feed, read as if served from [base] under its own name. */
    fun atom(name: String): OpdsFeed = OpdsAtom.feed(data(name), URI("$base$name"))
}

/** Asserts that [block] refuses what it was given as not a catalog. */
internal fun assertNotACatalog(message: String = "", block: () -> Unit) {
    try {
        block()
    } catch (error: OpdsError) {
        assertEquals(message, OpdsError.NotACatalog(), error)
        return
    }
    fail("read as a catalog: $message")
}

/** Reading an OPDS 1.2 catalog. Ported from `OPDSAtomTests.swift`. */
class OpdsAtomTest {
    // A navigation feed

    @Test
    fun `the first page is its title, its folders, and where to search`() {
        val feed = OpdsFixture.atom("root.xml")
        assertEquals("Maple Street Library", feed.title)
        assertEquals(OpdsFeed.Kind.NAVIGATION, feed.kind)
        assertEquals(listOf("All Books", "New Arrivals", "Shelves"), feed.entries.map { it.title })
        assertEquals("https://catalog.example.org/opds/root.xml", feed.start?.toString())
        assertNull(feed.next)
        assertNull(feed.up)
        assertEquals(OpdsSearchLink.Description(URI("https://catalog.example.org/opds/opensearch.xml")), feed.search)
    }

    /**
     * The three ways the fixture's folders say where they lead: a
     * subsection, a sort relation with a relative address, and a link with
     * no relation at all.
     */
    @Test
    fun `a folder leads where its link says, however it says it`() {
        val feed = OpdsFixture.atom("root.xml")
        val targets = feed.entries.map { (it.content as? OpdsEntry.Content.Navigation)?.url?.toString() }
        assertEquals(
            listOf(
                "https://catalog.example.org/opds/acquisition.xml",
                "https://catalog.example.org/opds/paged-1.xml",
                "https://catalog.example.org/opds/shelves.xml",
            ),
            targets,
        )
        assertEquals("Every book in the library, by title.", feed.entries[0].summary)
        assertTrue(feed.entries.all { !it.isPublication && it.download == null })
    }

    @Test
    fun `a page below the first says where up is`() {
        val feed = OpdsFixture.atom("shelves.xml")
        assertEquals("https://catalog.example.org/opds/root.xml", feed.up?.toString())
        assertEquals(listOf("Adventure", "Gothic"), feed.entries.map { it.title })
    }

    // An acquisition feed

    @Test
    fun `a page of books is an acquisition feed, with a search address of its own`() {
        val feed = OpdsFixture.atom("acquisition.xml")
        assertEquals("All Books", feed.title)
        assertEquals(OpdsFeed.Kind.ACQUISITION, feed.kind)
        assertEquals(6, feed.entries.size)
        assertTrue(feed.entries.all { it.isPublication })
        assertEquals("https://catalog.example.org/opds/root.xml", feed.up?.toString())
        assertEquals(
            OpdsSearchLink.Template("search?q={searchTerms}", URI("https://catalog.example.org/opds/acquisition.xml")),
            feed.search,
        )
    }

    @Test
    fun `a book is its id, title, authors, plain-text summary and pictures`() {
        val feed = OpdsFixture.atom("acquisition.xml")
        val alice = feed.entries.first()
        assertEquals("urn:maple:book:alice", alice.id)
        assertEquals("Alice's Adventures in Wonderland", alice.title)
        assertEquals(listOf("Lewis Carroll"), alice.authors)
        assertEquals("Alice follows a white rabbit down a hole & into Wonderland.\n\nFirst published in 1865.", alice.summary)
        assertEquals("https://catalog.example.org/opds/covers/alice.png", alice.cover?.toString())
        assertEquals("https://catalog.example.org/opds/covers/alice-thumb.png", alice.thumbnail?.toString())
        assertEquals(alice.thumbnail, alice.listImage)

        val lighthouse = feed.entries.last()
        assertEquals(listOf("A. Fixture", "B. Fixture"), lighthouse.authors)
        assertEquals("A. Fixture, B. Fixture", lighthouse.byline)
        assertNull(lighthouse.summary)
        assertNull(lighthouse.cover)
    }

    /**
     * `content type="xhtml"` arrives as elements; its paragraphs must not
     * run together.
     */
    @Test
    fun `an XHTML summary keeps its paragraphs`() {
        val feed = OpdsFixture.atom("acquisition.xml")
        val book = feed.entries.first { it.id == "urn:maple:book:time-machine" }
        assertEquals("A Victorian inventor travels to the year 802,701.\n\nHe finds the Eloi and the Morlocks.", book.summary)
        // A root-relative cover among relative ones.
        assertEquals("https://catalog.example.org/opds/covers/time-machine.png", book.cover?.toString())
        assertEquals(book.cover, book.listImage)
    }

    // The format rule

    /**
     * By identity, entry by entry: which books can be downloaded and through
     * which link, and which are "Not supported".
     */
    @Test
    fun `only an EPUB offered outright can be downloaded`() {
        val feed = OpdsFixture.atom("acquisition.xml")
        val downloads = feed.entries.associate { it.id to it.download?.url?.toString() }
        assertEquals(
            mapOf(
                // An EPUB beside a PDF: the EPUB is taken.
                "urn:maple:book:alice" to "https://catalog.example.org/opds/books/alice.epub",
                // The plain acquisition relation, and a type with a parameter.
                "urn:maple:book:time-machine" to "https://catalog.example.org/opds/books/time-machine.epub",
                // A PDF alone.
                "urn:maple:book:dracula" to null,
                // An EPUB, but only lent.
                "urn:maple:book:peter-and-wendy" to null,
                // kepub and MOBI.
                "urn:maple:book:frankenstein" to null,
                // Sold, with a sample: neither is the book.
                "urn:maple:book:lighthouse" to null,
            ),
            downloads,
        )
    }

    @Test
    fun `every way a catalog offers a book is kept, with its type, relation and size`() {
        val feed = OpdsFixture.atom("acquisition.xml")
        val links = (feed.entries[0].content as OpdsEntry.Content.Publication).links
        assertEquals(listOf("application/epub+zip", "application/pdf"), links.map { it.type })
        assertEquals(listOf(OpdsAcquisitionLink.OPEN_ACCESS, OpdsAcquisitionLink.OPEN_ACCESS), links.map { it.rel })
        assertEquals(listOf(189_231L, null), links.map { it.size })

        val sold = (feed.entries.last().content as OpdsEntry.Content.Publication).links
        assertEquals(
            listOf("http://opds-spec.org/acquisition/buy", "http://opds-spec.org/acquisition/sample"),
            sold.map { it.rel },
        )
        // The shop is on another host; the address is kept as written.
        assertEquals("https://shop.example.org/buy/lighthouse", sold[0].url.toString())
    }

    // Pages

    @Test
    fun `a paged feed names its next page, and the last page names none`() {
        val first = OpdsFixture.atom("paged-1.xml")
        assertEquals("https://catalog.example.org/opds/paged-2.xml", first.next?.toString())
        assertEquals(listOf("urn:maple:book:alice", "urn:maple:book:dracula"), first.entries.map { it.id })

        val second = OpdsFixture.atom("paged-2.xml")
        assertNull(second.next)
        assertEquals(listOf("urn:maple:book:time-machine", "urn:maple:book:peter-and-wendy"), second.entries.map { it.id })
    }

    // Relative links

    @Test
    fun `links are read against the address the feed was served from`() {
        val data = OpdsFixture.data("acquisition.xml")
        val elsewhere = OpdsAtom.feed(data, URI("http://192.168.1.10:8080/library/opds/acquisition.xml?key=abc"))
        val alice = elsewhere.entries.first()
        assertEquals("http://192.168.1.10:8080/library/opds/books/alice.epub", alice.download?.url?.toString())
        assertEquals("http://192.168.1.10:8080/library/opds/covers/alice.png", alice.cover?.toString())
        assertEquals("http://192.168.1.10:8080/opds/root.xml", elsewhere.start?.toString())
    }

    @Test
    fun `xml base moves the address a feed's and an entry's links are read against`() {
        val xml = """
            <feed xmlns="http://www.w3.org/2005/Atom" xml:base="https://mirror.example.org/catalog/">
              <title>Mirror</title>
              <link rel="next" href="page2.xml"/>
              <entry xml:base="shelf/">
                <id>a</id><title>A</title>
                <link rel="http://opds-spec.org/acquisition" href="a.epub" type="application/epub+zip"/>
              </entry>
            </feed>
        """.trimIndent()
        val feed = OpdsAtom.feed(xml.encodeToByteArray(), OpdsFixture.base)
        assertEquals("https://mirror.example.org/catalog/page2.xml", feed.next?.toString())
        assertEquals("https://mirror.example.org/catalog/shelf/a.epub", feed.entries.firstOrNull()?.download?.url?.toString())
    }

    // A sloppy feed

    @Test
    fun `a careless feed is read for what it has, and never fails`() {
        val feed = OpdsFixture.atom("sloppy.xml")
        assertTrue(feed.title.isEmpty())
        assertEquals(OpdsFeed.Kind.ACQUISITION, feed.kind)
        assertEquals("https://catalog.example.org/opds/sloppy.xml?page=2", feed.next?.toString())
        // A description at a `javascript:` address is no search at all.
        assertNull(feed.search)
        assertEquals(
            listOf(
                "A Folder With Spaces",
                "Untitled",
                "Kept: first of two with one id",
                "Kept as a book with no way to get it",
                "Type in capitals",
            ),
            feed.entries.map { it.title },
        )
    }

    @Test
    fun `an entry with no id is known by the address it points at`() {
        val feed = OpdsFixture.atom("sloppy.xml")
        assertEquals("https://catalog.example.org/opds/folder/one", feed.entries[0].id)
        assertEquals(
            OpdsEntry.Content.Navigation(URI("https://catalog.example.org/opds/folder/one")), feed.entries[0].content,
        )
        assertEquals("https://catalog.example.org/opds/books/untitled.epub", feed.entries[1].id)
        assertNotNull(feed.entries[1].download)
        assertEquals("ids are unique within a page", feed.entries.size, feed.entries.map { it.id }.toSet().size)
    }

    @Test
    fun `markup, scripts and entities in a feed's text come out as plain text`() {
        val feed = OpdsFixture.atom("sloppy.xml")
        val entry = feed.entries.first { it.id == "dup" }
        assertEquals("Café & crème — 2 < 3\nSecond line", entry.summary)
        assertEquals(listOf("Mary Shelley"), entry.authors)
    }

    @Test
    fun `links that are not web addresses are dropped, and a link with no type is not an EPUB`() {
        val feed = OpdsFixture.atom("sloppy.xml")
        val entry = feed.entries.first { it.id == "dup" }
        assertNull("a data: cover is not fetched", entry.cover)
        assertNull("nor a javascript: one", entry.thumbnail)
        // An acquisition link that only looks like an EPUB by its file name.
        assertTrue(entry.isPublication)
        assertNull(entry.download)

        val unreachable = feed.entries.first { it.id == "bad-scheme" }
        assertEquals("file: and ftp: links are not kept", OpdsEntry.Content.Publication(emptyList()), unreachable.content)
        assertNull(unreachable.download)

        val upper = feed.entries.first { it.id == "upper" }
        assertEquals("HTTP://Books.Example.ORG/Upper.EPUB", upper.download?.url?.toString())
    }

    @Test
    fun `a page is cut off at the most entries a list will take`() {
        val entries = (0 until OpdsAtom.MAXIMUM_ENTRIES + 50).joinToString("") {
            "<entry><id>e$it</id><title>T</title><link href=\"f/$it\"/></entry>"
        }
        val xml = "<feed xmlns=\"http://www.w3.org/2005/Atom\"><title>Big</title>$entries</feed>"
        val feed = OpdsAtom.feed(xml.encodeToByteArray(), OpdsFixture.base)
        assertEquals(OpdsAtom.MAXIMUM_ENTRIES, feed.entries.size)
    }

    @Test
    fun `very long text is cut to a length a row can draw`() {
        val long = "word ".repeat(5000)
        val xml = """
            <feed xmlns="http://www.w3.org/2005/Atom"><title>$long</title>
            <entry><id>a</id><title>$long</title><summary>$long</summary><link href="x"/></entry></feed>
        """.trimIndent()
        val feed = OpdsAtom.feed(xml.encodeToByteArray(), OpdsFixture.base)
        assertTrue(feed.title.length <= OpdsText.LINE_LIMIT + 1)
        val entry = feed.entries.first()
        assertTrue(entry.title.length <= OpdsText.LINE_LIMIT + 1)
        assertTrue((entry.summary ?: "").length <= OpdsText.SUMMARY_LIMIT + 1)
    }

    // What is not a feed

    @Test
    fun `a web page, an empty body and another XML document are not a catalog`() {
        val bodies = listOf(
            "<!DOCTYPE html><html><body><p>Sign in</p></body></html>",
            "",
            "<rss version=\"2.0\"><channel><title>News</title></channel></rss>",
            "<entry xmlns=\"http://www.w3.org/2005/Atom\"><title>One entry</title></entry>",
            "<feed><entry>",
        )
        for (body in bodies) assertNotACatalog(body) { OpdsAtom.feed(body.encodeToByteArray(), OpdsFixture.base) }
    }

    // What catalogs in the wild write, and is still a feed

    /**
     * The two inputs `OPDSAtomTests.swift` reads from `leading-whitespace.xml`
     * and `html-entities.xml`: a small acquisition feed of two books, with
     * [summary] as the first one's.
     */
    private fun twoBooks(summary: String): String = """
        <?xml version="1.0" encoding="UTF-8"?>
        <feed xmlns="http://www.w3.org/2005/Atom">
          <id>urn:example:catalog</id>
          <title>Maple Street Library</title>
          <entry>
            <id>urn:example:alice</id>
            <title>Alice's Adventures in Wonderland</title>
            <author><name>Lewis Carroll</name></author>
            <summary>$summary</summary>
            <link rel="http://opds-spec.org/acquisition/open-access" type="application/epub+zip" href="books/alice.epub"/>
          </entry>
          <entry>
            <id>urn:example:time-machine</id>
            <title>The Time Machine</title>
            <author><name>H. G. Wells</name></author>
            <link rel="http://opds-spec.org/acquisition/open-access" type="application/epub+zip" href="books/time-machine.epub"/>
          </entry>
        </feed>
    """.trimIndent()

    private fun assertTwoBooks(feed: OpdsFeed, message: String) {
        assertEquals(message, "Maple Street Library", feed.title)
        assertEquals(message, listOf("Alice's Adventures in Wonderland", "The Time Machine"), feed.entries.map { it.title })
        assertEquals(message, listOf(listOf("Lewis Carroll"), listOf("H. G. Wells")), feed.entries.map { it.authors })
        assertEquals(message, "https://catalog.example.org/opds/books/alice.epub", feed.entries[0].download?.url?.toString())
    }

    /**
     * XML allows its declaration only at the very start; a catalog that
     * writes a newline before it, or a byte-order mark and a newline, is
     * read all the same, by the parser and by the decoder that picks it.
     */
    @Test
    fun `a newline or a byte-order mark before the declaration does not stop a feed being read`() {
        val url = URI("${OpdsFixture.base}lead.xml")
        for (lead in listOf("\n", "\r\n  \t", "﻿\n", "\n﻿")) {
            val data = (lead + twoBooks("A girl falls down a rabbit hole.")).encodeToByteArray()
            val shown = lead.map { "U+%04X".format(it.code) }.toString()
            assertTwoBooks(OpdsAtom.feed(data, url), shown)
            assertTwoBooks(OpdsDocuments().feed(data, null, url), shown)
            assertTwoBooks(OpdsDocuments().feed(data, "application/atom+xml", url), shown)
        }
    }

    /** HTML's names for characters, which XML does not define, in a summary. */
    @Test
    fun `an HTML entity in a summary is read as the character it names`() {
        val url = URI("${OpdsFixture.base}entities.xml")
        val data = twoBooks("Tea at the Caf&eacute;&nbsp;Royal, &amp; after.").encodeToByteArray()
        val feed = OpdsAtom.feed(data, url)
        assertTwoBooks(feed, "entities")
        val summary = checkNotNull(feed.entries[0].summary)
        assertTrue(summary, summary.startsWith("Tea at the Café") && summary.endsWith("Royal, & after."))
        assertTwoBooks(OpdsDocuments().feed(data, null, url), "entities, decoded")
    }

    /** The same forgiveness for a catalog's search description. */
    @Test
    fun `an OpenSearch description with a newline first, or an HTML entity, still gives its template`() {
        val xml = """
            <?xml version="1.0" encoding="UTF-8"?>
            <OpenSearchDescription xmlns="http://a9.com/-/spec/opensearch/1.1/">
              <Description>Maple Street&nbsp;Library</Description>
              <Url type="application/atom+xml;profile=opds-catalog" template="https://books.example.org/s/{searchTerms}"/>
            </OpenSearchDescription>
        """.trimIndent()
        assertEquals(
            "https://books.example.org/s/{searchTerms}",
            OpenSearchDescription.template(("﻿\n" + xml).encodeToByteArray()),
        )
    }

    /** The XML reader's own depth limit, reached through a feed. */
    @Test
    fun `a feed nested deeper than any feed is refused, not walked`() {
        val depth = 5000
        val xml = "<feed>" + "<a>".repeat(depth) + "</a>".repeat(depth) + "</feed>"
        assertNotACatalog { OpdsAtom.feed(xml.encodeToByteArray(), OpdsFixture.base) }
    }

    // OpenSearch

    @Test
    fun `an OpenSearch description gives the catalog's own template, not the web page's`() {
        assertEquals(
            "/opds/search?q={searchTerms}&page={startPage?}",
            OpenSearchDescription.template(OpdsFixture.data("opensearch.xml")),
        )
    }

    @Test
    fun `a description with no catalog results offers no search`() {
        val html = """
            <OpenSearchDescription xmlns="http://a9.com/-/spec/opensearch/1.1/">
              <Url type="text/html" template="https://www.example.org/?q={searchTerms}"/>
              <Url type="application/atom+xml" template="https://www.example.org/feed"/>
            </OpenSearchDescription>
        """.trimIndent()
        assertNull(OpenSearchDescription.template(html.encodeToByteArray()))
        assertNull(OpenSearchDescription.template("<html/>".encodeToByteArray()))
        assertNull(OpenSearchDescription.template(ByteArray(0)))
    }

    @Test
    fun `a plain Atom template is taken when it is all a description offers`() {
        val xml = """
            <OpenSearchDescription xmlns="http://a9.com/-/spec/opensearch/1.1/">
              <Url type="application/atom+xml" template="https://books.example.org/s/{searchTerms}"/>
            </OpenSearchDescription>
        """.trimIndent()
        assertEquals("https://books.example.org/s/{searchTerms}", OpenSearchDescription.template(xml.encodeToByteArray()))
    }
}
