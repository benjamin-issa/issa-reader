package com.benjaminissa.issareader.epub

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * Where a link in a book may lead. Ported from `BookLinkTests.swift`, row for
 * row: the two clients must not disagree about what a book may open.
 */
class BookLinkTest {
    private val spine = listOf("OEBPS/text/one.xhtml", "OEBPS/text/two.xhtml", "OEBPS/text/three \u00E9.xhtml")

    /** A book of three chapters and one file that is not in the reading order. */
    private fun resolve(href: String): BookLink? = BookLink.resolve(
        href,
        relativeTo = "OEBPS/text/two.xhtml",
        spineIndex = { path -> spine.indexOf(path).takeIf { it >= 0 } },
        exists = { it in spine || it == "OEBPS/notes.xhtml" },
    )

    private fun web(href: String): String? = (resolve(href) as? BookLink.Web)?.url

    @Test
    fun `a web address is opened as it is written`() {
        for ((written, opened) in listOf(
            "https://www.example.org/lamps?page=2#top" to "https://www.example.org/lamps?page=2#top",
            "http://example.org" to "http://example.org",
            "  HTTPS://Example.ORG/Path " to "https://example.org/Path",
            "https://example.org:8443/a" to "https://example.org:8443/a",
            "https://example.org:/a" to "https://example.org/a",
            "https://example.org?q=1" to "https://example.org?q=1",
            // Written as an address may not be, and meant all the same.
            "https://example.org/a b" to "https://example.org/a%20b",
            "https://example.org/caf\u00E9" to "https://example.org/caf%C3%A9",
            "https://example.org/100%" to "https://example.org/100%25",
            "https://example.org/a%20b" to "https://example.org/a%20b",
            "https://example.org/#a#b" to "https://example.org/#a%23b",
            "https://b\u00FCcher.example/" to "https://xn--bcher-kva.example/",
            "https://bu\u0308cher.example/" to "https://xn--bcher-kva.example/",
            "https://\u4F8B\u3048.example/" to "https://xn--r8jz45g.example/",
        )) {
            assertEquals(written, opened, web(written))
        }
    }

    @Test
    fun `a name before the host is not sent`() {
        for ((written, opened) in listOf(
            "https://reader:secret@example.org/a" to "https://example.org/a",
            "https://the-bank.example@elsewhere.example/" to "https://elsewhere.example/",
            "https://a@b@example.org/" to "https://example.org/",
        )) {
            assertEquals(written, opened, web(written))
        }
    }

    @Test
    fun `a web address with no real host is refused`() {
        for (href in listOf(
            "http://", "https:///path", "https:example.org", "https://?q", "http://localhost:8001/",
            "http://192.168.1.20/", "http://[::1]/", "http://127.1/", "https://example", "https://example..org/",
            "https://.example.org/", "https://exa mple.org/", "https://example.org\\@elsewhere.example/",
            "https://example.org:99999/", "https://example.org:80a/", "https://exam%70le.org/",
            "https://${"a".repeat(64)}.example/",
            // A browser reads each of these as an address on the reader's own
            // network, or their own phone.
            "http://192.168.1.0x1/", "http://127.0.0.0x1:8001/", "http://127.0.0.0X7F/", "http://1.0x/",
            "http://x.localhost:8001/", "http://X.LocalHost/", "http://router.local/",
        )) {
            assertNull(href, resolve(href))
        }
    }

    @Test
    fun `a name that only looks like a number or the reader's own is a name`() {
        for (href in listOf(
            "https://0x1.example/", "https://example.0xyz/", "https://localhost.example/", "https://local.example/",
            "https://example.x0/",
        )) {
            assertEquals(href, web(href))
        }
    }

    /**
     * Every link is resolved as its chapter is opened, so what one costs is what
     * a book can make the reader wait.
     */
    @Test
    fun `a host too long to be one is refused before it is spelled out`() {
        val long = String(IntArray(20_000) { 0x4E00 + it }, 0, 20_000)
        val began = System.nanoTime()
        repeat(5) { assertNull(resolve("http://$long.com/")) }
        val took = (System.nanoTime() - began) / 1_000_000
        assertTrue("five links took $took ms", took < 2_000)
        // The longest there is room for is still followed.
        assertTrue(web("https://${"\u00E9".repeat(50)}.example/").orEmpty().startsWith("https://xn--"))
    }

    @Test
    fun `an address too long to have been printed is refused`() {
        val room = BookLink.LONGEST_ADDRESS - "https://example.org/".length
        assertNotNull(web("https://example.org/" + "a".repeat(room)))
        assertNull(resolve("https://example.org/" + "a".repeat(room + 1)))
    }

    @Test
    fun `mail keeps the address and nothing else`() {
        for ((written, address) in listOf(
            "mailto:keeper@example.org" to "keeper@example.org",
            "mailto:keeper@example.org?subject=Lamps&body=Hello" to "keeper@example.org",
            "MAILTO:keeper%40example.org" to "keeper@example.org",
            "mailto:first.last+lamps@Example.org" to "first.last+lamps@example.org",
        )) {
            assertEquals(written, BookLink.Mail(address), resolve(written))
        }
    }

    @Test
    fun `mail to nobody, to several, or with something hidden in it is refused`() {
        for (href in listOf(
            "mailto:", "mailto:?subject=x", "mailto:keeper", "mailto:@example.org", "mailto:keeper@localhost",
            "mailto:a@example.org,b@example.org", "mailto:a@example.org%0ABcc:b@example.org",
            "mailto:a%26cc=b@example.org",
        )) {
            assertNull(href, resolve(href))
        }
    }

    @Test
    fun `every other scheme is refused, and the app's own first`() {
        for (href in listOf(
            "issareader:", "issareader://open", "issareader://book/1", "ISSAREADER:x", " issareader:x",
            "javascript:void(0)", "JavaScript:alert(1)", "data:text/html,x", "file:///etc/passwd",
            "tel:5550100", "sms:5550100", "ftp://example.org/x", "intent://x#Intent;end", "content://x/y",
            "blob:x", "about:blank", "x-safari-https://example.org", "kindle:embed:0001", "epub:x",
            "//example.org/x", "", "   ", "#",
        )) {
            assertNull(href, resolve(href))
        }
    }

    @Test
    fun `a link inside the book is a chapter and an id`() {
        assertEquals(BookLink.Place(0, null), resolve("one.xhtml"))
        assertEquals(BookLink.Place(0, "n1"), resolve("one.xhtml#n1"))
        assertEquals(BookLink.Place(1, "n1"), resolve("#n1"))
        assertEquals(BookLink.Place(2, "end"), resolve("three%20%C3%A9.xhtml#end"))
        assertEquals(BookLink.Place(0, null), resolve("../text/one.xhtml#"))
    }

    @Test
    fun `a file that is not in the reading order is told apart from one that is not there`() {
        assertEquals(BookLink.OffSpine("OEBPS/notes.xhtml", "x1"), resolve("../notes.xhtml#x1"))
        assertNull(resolve("gone.xhtml#x1"))
        // With no id there is no note to show, and no page to turn to either.
        assertNull(resolve("../notes.xhtml"))
        // Climbing out of the book finds nothing either.
        assertNull(resolve("../../../../etc/passwd"))
        // A path with a colon in it is a scheme nobody allowed.
        assertNull(resolve("one:two.xhtml"))
    }

    @Test
    fun `an id is looked for as written, and only then decoded`() {
        assertEquals("caf\u00E9", BookLink.identifier("caf%C3%A9") { it == "caf\u00E9" })
        assertEquals("a%20b", BookLink.identifier("a%20b") { it == "a%20b" || it == "a b" })
        assertNull(BookLink.identifier("100%") { it == "100" })
        assertNull(BookLink.identifier("gone") { false })
    }
}
