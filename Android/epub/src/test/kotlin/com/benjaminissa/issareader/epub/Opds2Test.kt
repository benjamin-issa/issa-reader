package com.benjaminissa.issareader.epub

import com.benjaminissa.issareader.core.opds.OpdsEntry
import com.benjaminissa.issareader.core.opds.OpdsFeed
import com.benjaminissa.issareader.core.opds.OpdsSearchLink
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.net.URI

/** Reading an OPDS 2.0 catalog. Ported from `OPDS2Tests.swift`. */
class Opds2Test {
    private val url = URI("https://catalog.example.org/opds2/home.json")

    private fun fixture(): OpdsFeed = Opds2.feed(OpdsFixture.data("opds2.json"), url)

    private fun navigation(address: String) = OpdsEntry.Content.Navigation(URI(address))

    @Test
    fun `a JSON page reads into the same feed an Atom page does`() {
        val feed = fixture()
        assertEquals("Maple Street Library", feed.title)
        assertEquals(OpdsFeed.Kind.ACQUISITION, feed.kind)
        assertEquals("https://catalog.example.org/opds2/home.json?page=2", feed.next?.toString())
        assertEquals("https://catalog.example.org/opds2/home.json", feed.start?.toString())
        assertEquals(OpdsSearchLink.Template("/opds2/search{?query}", url), feed.search)
    }

    @Test
    fun `places come first, then books, then each group under its heading`() {
        val feed = fixture()
        assertEquals(
            listOf(
                "New Arrivals", "Shelves",
                "Alice's Adventures in Wonderland", "Dracula",
                "The Time Machine", "Peter and Wendy", "Authors",
            ),
            feed.entries.map { it.title },
        )
        assertEquals(listOf(null, null, null, null, "Staff Picks", "Staff Picks", "Browse"), feed.entries.map { it.group })
        assertEquals(navigation("https://catalog.example.org/opds2/new.json"), feed.entries[0].content)
        assertEquals(navigation("https://catalog.example.org/opds2/shelves.json"), feed.entries[1].content)
        assertEquals(navigation("https://catalog.example.org/opds2/authors.json"), feed.entries[6].content)
    }

    @Test
    fun `a book's fields are read from every shape the format allows`() {
        val feed = fixture()
        val alice = feed.entries[2]
        assertEquals("urn:maple:book:alice", alice.id)
        assertEquals(listOf("Lewis Carroll"), alice.authors)
        assertEquals("Alice follows a white rabbit down a hole.", alice.summary)
        // By width: the widest is the cover, the narrowest the thumbnail.
        assertEquals("https://catalog.example.org/opds2/covers/alice.png", alice.cover?.toString())
        assertEquals("https://catalog.example.org/opds2/covers/alice-thumb.png", alice.thumbnail?.toString())

        val dracula = feed.entries[3]
        assertEquals("a language map gives its English", "Dracula", dracula.title)
        assertEquals(listOf("Bram Stoker"), dracula.authors)
        assertEquals("https://catalog.example.org/opds2/covers/dracula.png", dracula.cover?.toString())
        assertNull(dracula.thumbnail)

        assertEquals(listOf("H. G. Wells", "A. Fixture"), feed.entries[4].authors)
        assertEquals(listOf("J. M. Barrie"), feed.entries[5].authors)
        // No identifier: known by the address its file is at.
        assertEquals("https://catalog.example.org/opds2/borrow/peter-and-wendy", feed.entries[5].id)
    }

    @Test
    fun `the format rule is the same one - an EPUB offered outright`() {
        val downloads = fixture().entries.filter { it.isPublication }.map { it.download?.url?.toString() }
        assertEquals(
            listOf(
                "https://catalog.example.org/opds2/books/alice.epub",
                null,
                "https://catalog.example.org/opds2/books/time-machine.epub",
                null,
            ),
            downloads,
        )
    }

    @Test
    fun `JSON that is not a catalog page is refused`() {
        val bodies = listOf(
            """{"error": "not found"}""",
            """{"metadata": {"title": "No collections"}}""",
            """[1, 2, 3]""",
            """{"metadata": "wrong shape", "links": []}""",
            "{",
        )
        for (body in bodies) assertNotACatalog(body) { Opds2.feed(body.encodeToByteArray(), url) }
    }

    @Test
    fun `fields in a shape nobody expected lose the field, not the page`() {
        val json = """
            {"metadata": {"title": 7},
             "links": [{"rel": 3, "href": "next.json"}, "junk", {"rel": "next"}, {"rel": "next", "href": "javascript:alert(1)"}],
             "navigation": [{"title": "No address"}, {"href": "ok.json"}],
             "publications": [
               {"metadata": {"author": 12}, "links": "nope"},
               {"metadata": {"title": "Kept", "author": [null, 4, "A. Fixture"]},
                "links": [{"rel": "http://opds-spec.org/acquisition", "href": "kept.epub", "type": "application/epub+zip"}],
                "images": [{"href": "data:image/png;base64,AA=="}]}
             ]}
        """.trimIndent()
        val feed = Opds2.feed(json.encodeToByteArray(), url)
        assertTrue(feed.title.isEmpty())
        assertNull(feed.next)
        assertEquals(listOf("Untitled", "Kept"), feed.entries.map { it.title })
        assertEquals(navigation("https://catalog.example.org/opds2/ok.json"), feed.entries[0].content)
        assertEquals(listOf("A. Fixture"), feed.entries[1].authors)
        assertNull(feed.entries[1].cover)
        assertEquals("https://catalog.example.org/opds2/kept.epub", feed.entries[1].download?.url?.toString())
    }
}

/** Telling a catalog's documents apart. */
class OpdsDocumentsTest {
    private val documents = OpdsDocuments()
    private val url = URI("https://catalog.example.org/opds/root.xml")

    @Test
    fun `the first byte decides, whatever the server called it`() {
        val atom = OpdsFixture.data("root.xml")
        val json = OpdsFixture.data("opds2.json")
        // Named right, named wrong, and not named at all.
        for (type in listOf("application/atom+xml;profile=opds-catalog", "text/plain", "application/json", null)) {
            assertEquals(3, documents.feed(atom, type, url).entries.size)
            assertEquals(7, documents.feed(json, type, url).entries.size)
        }
    }

    @Test
    fun `a byte-order mark and leading space do not hide what a document is`() {
        val bom = byteArrayOf(0xEF.toByte(), 0xBB.toByte(), 0xBF.toByte())
        val json = bom + "\n  ".encodeToByteArray() + OpdsFixture.data("opds2.json")
        assertEquals(OpdsDocuments.Format.JSON, OpdsDocuments.format(json, null))
        assertEquals(OpdsDocuments.Format.ATOM, OpdsDocuments.format("  \r\n<feed/>".encodeToByteArray(), "application/json"))
        assertEquals(OpdsDocuments.Format.JSON, OpdsDocuments.format(ByteArray(0), "application/opds+json"))
        assertEquals(OpdsDocuments.Format.ATOM, OpdsDocuments.format(ByteArray(0), "text/xml"))
        assertNull(OpdsDocuments.format("hello".encodeToByteArray(), "text/plain"))
        // Android's own: a document that is told apart is also read.
        assertEquals(7, documents.feed(json, null, url).entries.size)
        assertEquals(3, documents.feed(bom + OpdsFixture.data("root.xml"), null, url).entries.size)
    }

    @Test
    fun `what is neither is not a catalog`() {
        for (body in listOf("Not Found", "", "<html><body>Sign in</body></html>", """{"message": "Unauthorized"}""")) {
            assertNotACatalog(body) { documents.feed(body.encodeToByteArray(), "text/html", url) }
        }
    }

    @Test
    fun `the search template comes from the description the client was handed`() {
        assertEquals(
            "/opds/search?q={searchTerms}&page={startPage?}",
            documents.searchTemplate(OpdsFixture.data("opensearch.xml")),
        )
    }
}
