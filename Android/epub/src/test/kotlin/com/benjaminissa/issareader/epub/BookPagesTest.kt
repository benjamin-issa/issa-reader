package com.benjaminissa.issareader.epub

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assume.assumeTrue
import org.junit.Test

// Ported from `BookPagesTests.swift` (PR #28): one class per Swift suite, every
// test kept. The tests after "The review's findings" are Android's own, one
// for each confirmed finding of the 11 Dec review that the port avoids; each
// fails on what the Swift does.

/** Real and simulated book pages. */
class BookPagesTest {
    // Synthetic EPUB builder

    private data class Chapter(val name: String, val body: String)

    private fun makeEpub(
        navExtra: String = "",
        ncxPageList: String? = null,
        toc: String? = null,
        chapters: List<Chapter>,
    ): EpubPackage {
        val container = """
            <?xml version="1.0"?>
            <container version="1.0"><rootfiles>
            <rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/>
            </rootfiles></container>
        """.trimIndent()
        val ncxItem = if (ncxPageList == null) "" else """<item id="ncx" href="toc.ncx" media-type="application/x-dtbncx+xml"/>"""
        val items = chapters.joinToString("\n") {
            "<item id=\"${it.name}\" href=\"xhtml/${it.name}.xhtml\" media-type=\"application/xhtml+xml\"/>"
        }
        val opf = "<?xml version=\"1.0\"?>\n<package version=\"3.0\">\n<metadata><title>Sample</title></metadata>\n<manifest>\n" +
            "<item id=\"nav\" href=\"xhtml/nav.xhtml\" media-type=\"application/xhtml+xml\" properties=\"nav\"/>\n" +
            "$ncxItem\n$items\n</manifest>\n<spine>${chapters.joinToString("") { "<itemref idref=\"${it.name}\"/>" }}</spine>\n</package>"
        val contents = toc ?: "<nav epub:type=\"toc\"><ol>\n<li><a href=\"${chapters[0].name}.xhtml\">Start</a></li>\n</ol></nav>"
        val nav = "<?xml version=\"1.0\"?>\n<html xmlns:epub=\"http://www.idpf.org/2007/ops\"><body>\n$contents\n$navExtra\n</body></html>"
        val entries = mutableListOf(
            ZipBytes.Entry("mimetype", utf8("application/epub+zip")),
            ZipBytes.Entry("META-INF/container.xml", utf8(container)),
            ZipBytes.Entry("OEBPS/content.opf", utf8(opf)),
            ZipBytes.Entry("OEBPS/xhtml/nav.xhtml", utf8(nav)),
        )
        if (ncxPageList != null) {
            val ncx = "<?xml version=\"1.0\"?>\n<ncx>\n" +
                "<navMap><navPoint id=\"n1\"><navLabel><text>Start</text></navLabel>" +
                "<content src=\"xhtml/${chapters[0].name}.xhtml\"/></navPoint></navMap>\n" +
                "<pageList>\n<navLabel><text>Pages</text></navLabel>\n$ncxPageList\n</pageList>\n</ncx>"
            entries.add(ZipBytes.Entry("OEBPS/toc.ncx", utf8(ncx)))
        }
        for (chapter in chapters) {
            val html = "<?xml version=\"1.0\"?><html><head><title>${chapter.name}</title></head><body>${chapter.body}</body></html>"
            entries.add(ZipBytes.Entry("OEBPS/xhtml/${chapter.name}.xhtml", utf8(html)))
        }
        return EpubPackage.open(EpubArchive(ZipBytes.archive(entries)))
    }

    /** Exactly `chars` visible characters of prose, in one paragraph. */
    private fun prose(chars: Int): String {
        val sentence = "The quick brown fox jumps over the lazy dog. "
        val repeats = maxOf(1, (chars + sentence.length - 1) / sentence.length)
        return "<p>" + sentence.repeat(repeats).take(chars) + "</p>"
    }

    /** Prose with no paragraph break, for pasting markers into: `chars` visible characters. */
    private fun words(chars: Int): String {
        val sentence = "The quick brown fox jumps over the lazy dog. "
        return sentence.repeat(maxOf(1, (chars + sentence.length - 1) / sentence.length)).take(chars)
    }

    private fun none(): (String) -> Int? = { null }

    // EPUB 3 nav and EPUB 2 NCX parsing

    @Test
    fun `parses EPUB 3 nav page-list and ignores TOC`() {
        val navPageList = """
            <nav epub:type="page-list"><ol>
            <li><a href="ch1.xhtml#p_iv">iv</a></li>
            <li><a href="ch1.xhtml#p1">1</a></li>
            <li><a href="ch1.xhtml#p2">2</a></li>
            </ol></nav>
        """.trimIndent()
        val pkg = makeEpub(navExtra = navPageList, chapters = listOf(Chapter("ch1", prose(3600))))
        assertEquals(listOf("iv", "1", "2"), pkg.pageList.map { it.title })
        assertEquals(listOf("p_iv", "p1", "p2"), pkg.pageList.map { it.fragment })
    }

    @Test
    fun `hybrid EPUB 3 with TOC in nav falls back to NCX pageList and skips Pages header`() {
        val ncxTargets = """
            <pageTarget id="pt0" type="front"><navLabel><text>iii</text></navLabel><content src="xhtml/ch1.xhtml#p_iii"/></pageTarget>
            <pageTarget id="pt1" type="normal"><navLabel><text>1</text></navLabel><content src="xhtml/ch1.xhtml#p1"/></pageTarget>
            <pageTarget id="pt2" type="normal"><navLabel><text>2</text></navLabel><content src="xhtml/ch1.xhtml#p2"/></pageTarget>
        """.trimIndent()
        val pkg = makeEpub(ncxPageList = ncxTargets, chapters = listOf(Chapter("ch1", prose(3600))))
        assertEquals(listOf("iii", "1", "2"), pkg.pageList.map { it.title })
        assertFalse(pkg.pageList.any { it.title == "Pages" })
    }

    // Non-number / moved front-matter UX

    @Test
    fun `moved front matter at end of book never produces of-iv or of-6 totals`() {
        // Real-world quirk: copyright/dedication pages (iv, 4) moved to the end
        // of the spine after the final body page (5).
        val ncxTargets = """
            <pageTarget type="front"><navLabel><text>iii</text></navLabel><content src="xhtml/front.xhtml"/></pageTarget>
            <pageTarget type="normal"><navLabel><text>1</text></navLabel><content src="xhtml/ch1.xhtml#p1"/></pageTarget>
            <pageTarget type="normal"><navLabel><text>2</text></navLabel><content src="xhtml/ch1.xhtml#p2"/></pageTarget>
            <pageTarget type="normal"><navLabel><text>3</text></navLabel><content src="xhtml/ch1.xhtml#p3"/></pageTarget>
            <pageTarget type="normal"><navLabel><text>5</text></navLabel><content src="xhtml/ch1.xhtml#p5"/></pageTarget>
            <pageTarget type="front"><navLabel><text>iv</text></navLabel><content src="xhtml/back_roman.xhtml"/></pageTarget>
            <pageTarget type="normal"><navLabel><text>4</text></navLabel><content src="xhtml/back_arabic.xhtml"/></pageTarget>
        """.trimIndent()
        val pkg = makeEpub(
            ncxPageList = ncxTargets,
            chapters = listOf(
                Chapter("cover", "<p>Cover</p>"),
                Chapter("front", prose(400)),
                Chapter("ch1", prose(9000)),
                Chapter("back_roman", prose(400)),
                Chapter("back_arabic", prose(400)),
                Chapter("preview", prose(5000)),
            ),
        )
        val pages = checkNotNull(BookPages.build(pkg))
        assertEquals(BookPages.Source.REAL, pages.source)
        assertEquals(5, pages.totalPages)

        // Cover before first marker -> null (percentage fallback)
        assertNull(pages.display(0, 0, 100, 100, none()))

        // Front-matter Roman -> bare "iii", never "iii / 5"
        val frontDisplay = pages.display(1, 0, 400, 400, none())
        assertEquals("iii", frontDisplay?.footerText)
        assertEquals("Page iii", frontDisplay?.spokenText)

        // Body page -> "3 / 5", never "3 / iv" or "3 / 4"
        val offsets = mapOf("p1" to 40, "p2" to 2000, "p3" to 4000, "p5" to 7000)
        val bodyDisplay = pages.display(2, 3800, 4500, 9000) { offsets[it] }
        assertEquals("3 / 5", bodyDisplay?.footerText)
        assertEquals("Page 3 of 5", bodyDisplay?.spokenText)

        // Chapter opening with marker right after heading -> picks first marker on screen ("1 / 5")
        assertEquals("1 / 5", pages.display(2, 0, 900, 9000) { offsets[it] }?.footerText)

        // Moved Roman page at back -> bare "iv"
        assertEquals("iv", pages.display(3, 0, 400, 400, none())?.footerText)

        // Moved Arabic page at back -> "4 / 5"
        assertEquals("4 / 5", pages.display(4, 0, 400, 400, none())?.footerText)

        // Unnumbered bonus preview after last marked spine -> null (percentage fallback)
        assertNull(pages.display(5, 0, 1000, 5000, none()))
    }

    @Test
    fun `stacked blank-page markers at one spot collapse to the last one`() {
        val navPageList = """
            <nav epub:type="page-list"><ol>
            <li><a href="ch1.xhtml#p1">1</a></li>
            <li><a href="ch1.xhtml#p2">2</a></li>
            <li><a href="ch1.xhtml#p3">3</a></li>
            </ol></nav>
        """.trimIndent()
        val pkg = makeEpub(navExtra = navPageList, chapters = listOf(Chapter("ch1", prose(5400))))
        val pages = checkNotNull(BookPages.build(pkg))
        // p1 and p2 share offset 0 (blank page 1); p3 starts later.
        val offsets = mapOf("p1" to 0, "p2" to 0, "p3" to 2000)
        assertEquals("2 / 3", pages.display(0, 0, 900, 5400) { offsets[it] }?.footerText)
    }

    @Test
    fun `cleans decorated publisher labels without breaking titled labels`() {
        assertEquals("12", BookPages.cleanLabel("[Pg 12]"))
        assertEquals("xiv", BookPages.cleanLabel("{xiv}"))
        assertEquals("5", BookPages.cleanLabel("p. 5"))
        assertEquals("i", BookPages.cleanLabel("Page i"))
        assertEquals("Cover Page", BookPages.cleanLabel("Cover Page"))
        assertEquals("-12", BookPages.cleanLabel("-12"))
    }

    // Validity and simulated fallback

    @Test
    fun `stub closing-excerpt page list falls back to simulated pages`() {
        val ncxTargets = """
            <pageTarget type="normal"><navLabel><text>1</text></navLabel><content src="xhtml/preview.xhtml#p1"/></pageTarget>
            <pageTarget type="normal"><navLabel><text>2</text></navLabel><content src="xhtml/preview.xhtml#p2"/></pageTarget>
        """.trimIndent()
        val pkg = makeEpub(
            ncxPageList = ncxTargets,
            chapters = listOf(Chapter("ch1", prose(20000)), Chapter("preview", prose(1000))),
        )
        val pages = checkNotNull(BookPages.build(pkg))
        assertEquals(BookPages.Source.SIMULATED, pages.source)
        assertTrue(pages.totalPages >= 11)
    }

    @Test
    fun `read-along span markup does not inflate simulated page counts`() {
        val plain = "<p>" + "Hello world again. ".repeat(200) + "</p>"
        val aligned = "<p>" + "<span id=\"sentence-000123\">Hello world again. </span>".repeat(200) + "</p>"
        assertEquals(BookPages.visibleTextLength(utf8(plain)), BookPages.visibleTextLength(utf8(aligned)))
    }

    @Test
    fun `simulated Go to Page round-trips back to the requested page number`() {
        val pkg = makeEpub(chapters = listOf(Chapter("ch1", prose(5400)), Chapter("ch2", prose(5400))))
        val pages = checkNotNull(BookPages.build(pkg))
        assertEquals(BookPages.Source.SIMULATED, pages.source)
        assertEquals(6, pages.totalPages)

        for (requested in 1..pages.totalPages) {
            val target = pages.target("$requested") as BookPages.Target.Progression
            val chapterLength = 5400
            val start = (target.progression * chapterLength).toInt()
            val end = minOf(chapterLength, start + 900)
            val shown = pages.display(target.spineIndex, start, end, chapterLength, none())
            assertEquals("${requested} / ${pages.totalPages}", shown?.footerText)
        }
    }

    @Test
    fun `real Go to Page matches Roman labels and skipped blank Arabic pages`() {
        val navPageList = """
            <nav epub:type="page-list"><ol>
            <li><a href="front.xhtml#p_iv">iv</a></li>
            <li><a href="ch1.xhtml#p1">1</a></li>
            <li><a href="ch1.xhtml#p2">2</a></li>
            <li><a href="ch1.xhtml#p4">4</a></li>
            </ol></nav>
        """.trimIndent()
        val pkg = makeEpub(navExtra = navPageList, chapters = listOf(Chapter("front", prose(400)), Chapter("ch1", prose(7200))))
        val pages = checkNotNull(BookPages.build(pkg))
        assertEquals(BookPages.Target.Fragment(0, "p_iv"), pages.target("IV"))
        assertEquals(BookPages.Target.Fragment(1, "p2"), pages.target("p. 2"))
        // Page 3 was skipped (blank in print) -> lands on nearest lower page (2).
        assertEquals(BookPages.Target.Fragment(1, "p2"), pages.target("3"))
        assertNull(pages.target("999"))
        // And says so: the readout there is the page it landed on.
        assertEquals("2 / 4", pages.jump("3")?.display?.footerText)
        assertEquals("iv", pages.jump("IV")?.display?.footerText)
    }

    @Test
    fun `image-only book builds no simulated pages`() {
        val pkg = makeEpub(chapters = listOf(Chapter("p1", "<img src=\"cover.jpg\"/>")))
        assertNull(BookPages.build(pkg))
    }

    // The real book in the repository

    /**
     * Gutenberg's *Pride and Prejudice* keeps its page list in a nav that
     * calls itself landmarks and is labelled "Page List". Swift's rule reads
     * it as the page list, and so does this one; the contents are untouched.
     */
    @Test
    fun `the Gutenberg page list labelled as landmarks is the book's page list`() {
        val book = FrontMatterTest.prideAndPrejudice
        assumeTrue("${book.path} is not in this checkout", book.exists())
        val pkg = EpubPackage.open(book)
        assertEquals(453, pkg.pageList.size)
        assertEquals("{vii}", pkg.pageList.first().title)
        assertEquals(63, pkg.navigation.size)
        val pages = checkNotNull(BookPages.build(pkg))
        assertEquals(BookPages.Source.REAL, pages.source)
        assertEquals(476, pages.totalPages)
        assertEquals("vii", pages.jump("{vii}")?.display?.footerText)
    }

    // The review's findings, avoided

    /**
     * Finding 3: a nav of `<li><span><a>…</a></span><ul>…</ul></li>` kept its
     * parts and lost every chapter under them, and no longer fell back to the
     * NCX that had them. Both shapes of nesting — the list beside the wrapper
     * and the list inside it — keep their children.
     */
    @Test
    fun `nested chapters under a wrapped anchor are kept`() {
        val toc = """
            <nav epub:type="toc"><ul>
            <li><span><a href="p1.xhtml">Part One</a></span><ul>
              <li><a href="c1.xhtml">Chapter 1</a></li>
              <li><a href="c2.xhtml">Chapter 2</a></li>
            </ul></li>
            <li><div><a href="p2.xhtml">Part Two</a><ul>
              <li><span><a href="c3.xhtml">Chapter 3</a></span></li>
            </ul></div></li>
            </ul></nav>
        """.trimIndent()
        val chapters = listOf("p1", "c1", "c2", "p2", "c3").map { Chapter(it, prose(300)) }
        val pkg = makeEpub(toc = toc, chapters = chapters)
        assertEquals(listOf("Part One", "Chapter 1", "Chapter 2", "Part Two", "Chapter 3"), pkg.navigation.map { it.title })
        assertEquals(listOf(0, 1, 1, 0, 1), pkg.navigation.map { it.depth })

        // A `<ul>` under an item of an `<ol>` contents, beside a plain anchor:
        // Swift followed only a direct `<ol>` there as well.
        val mixed = makeEpub(
            toc = "<nav epub:type=\"toc\"><ol><li><a href=\"p1.xhtml\">Part One</a><ul>" +
                "<li><a href=\"c1.xhtml\">Chapter 1</a></li></ul></li></ol></nav>",
            chapters = chapters,
        )
        assertEquals(listOf("Part One", "Chapter 1"), mixed.navigation.map { it.title })
        assertEquals(listOf(0, 1), mixed.navigation.map { it.depth })
    }

    /** A nav that yields no contents still reads the NCX's, with a page list beside it. */
    @Test
    fun `a nav with no contents falls back to the NCX`() {
        val ncxTargets = """<pageTarget type="normal"><navLabel><text>1</text></navLabel><content src="xhtml/ch1.xhtml"/></pageTarget>"""
        val pkg = makeEpub(
            toc = "<nav epub:type=\"toc\"><ol><li><span>No anchor here</span></li></ol></nav>",
            ncxPageList = ncxTargets,
            chapters = listOf(Chapter("ch1", prose(300))),
        )
        assertEquals(listOf("Start"), pkg.navigation.map { it.title })
        assertEquals(listOf("1"), pkg.pageList.map { it.title })
    }

    /**
     * Finding 8: a page that ends a long way into its document is not carried
     * into the next one. Swift counted only the unmarked documents between,
     * never the text after the marker in its own, so a 5,000-character
     * interlude after a 25,000-character chapter whose one marker sits at
     * 2,000 showed that page again, 23,000 characters on. Where the marker
     * really is near the end, the page still carries.
     */
    @Test
    fun `a page is not carried past the end of its own document's text`() {
        fun book(markerAt: Int): EpubPackage {
            val first = (1..9).joinToString("") { "<p><span id=\"p$it\"/>${words(999)}</p>" }
            val last = (11..20).joinToString("") { "<p><span id=\"p$it\"/>${words(999)}</p>" }
            val list = (1..20).joinToString("\n") { n ->
                val file = when (n) {
                    in 1..9 -> "ch1"
                    10 -> "ch2"
                    else -> "ch3"
                }
                "<li><a href=\"$file.xhtml#p$n\">$n</a></li>"
            }
            return makeEpub(
                navExtra = "<nav epub:type=\"page-list\"><ol>$list</ol></nav>",
                chapters = listOf(
                    Chapter("ch1", first),
                    Chapter("ch2", "<p>${words(markerAt)}<span id=\"p10\"/>${words(25_000 - markerAt)}</p>"),
                    Chapter("interlude", prose(5000)),
                    Chapter("ch3", last),
                ),
            )
        }
        val far = checkNotNull(BookPages.build(book(markerAt = 2000)))
        assertEquals(BookPages.Source.REAL, far.source)
        assertEquals(20, far.totalPages)
        // Mid-chapter, rule 2 lets page 10 go, on both platforms.
        assertNull(far.display(1, 12_000, 13_000, 25_000) { if (it == "p10") 2000 else null })
        // The interlude's first screen: Swift said "10 / 20" here.
        assertNull(far.display(2, 0, 1000, 5000, none()))

        val near = checkNotNull(BookPages.build(book(markerAt = 24_500)))
        assertEquals("10 / 20", near.display(2, 0, 1000, 5000, none())?.footerText)
    }

    /**
     * Finding 9: a page moved out of sequence to the very end does not make
     * the unnumbered previews before it numbered. Swift took the last spine
     * item holding any marker as the end of the run and carried the last body
     * page into both previews.
     */
    @Test
    fun `previews before a page moved to the end are not numbered`() {
        val body = (1..30).joinToString("") { "<p><span id=\"p$it\"/>${words(999)}</p>" }
        val list = (1..30).joinToString("\n") { "<li><a href=\"ch1.xhtml#p$it\">$it</a></li>" } +
            "\n<li><a href=\"copyright.xhtml\">iv</a></li>"
        val pkg = makeEpub(
            navExtra = "<nav epub:type=\"page-list\"><ol>$list</ol></nav>",
            chapters = listOf(
                Chapter("ch1", body),
                Chapter("alsoBy", prose(2000)),
                Chapter("excerpt", prose(2000)),
                Chapter("copyright", prose(400)),
            ),
        )
        val pages = checkNotNull(BookPages.build(pkg))
        assertEquals(30, pages.totalPages)
        assertNull("the first preview falls back to the percentage", pages.display(1, 0, 900, 2000, none()))
        assertNull("and so does the second", pages.display(2, 0, 900, 2000, none()))
        assertEquals("the moved page still shows itself", "iv", pages.display(3, 0, 400, 400, none())?.footerText)
    }

    /**
     * The Android review's finding 15: an omnibus whose second volume starts
     * its numbering again at 1. The numbered stretch ended at the item that
     * last set a new highest page, the first volume's end, so a screen of
     * the second volume before its first page marker lost the page carried
     * in and fell back to the percentage.
     */
    @Test
    fun `an omnibus whose numbering starts again carries its pages through the second volume`() {
        fun pages(prefix: String, range: IntRange) = range.joinToString("") { "<p><span id=\"$prefix$it\"/>${words(999)}</p>" }
        val list = ((1..10).map { "v1a.xhtml#a$it" to it } + (11..20).map { "v1b.xhtml#a$it" to it } +
            (1..10).map { "v2a.xhtml#b$it" to it } + (11..18).map { "v2b.xhtml#b$it" to it })
            .joinToString("\n") { (href, n) -> "<li><a href=\"$href\">$n</a></li>" }
        val pkg = makeEpub(
            navExtra = "<nav epub:type=\"page-list\"><ol>$list</ol></nav>",
            chapters = listOf(
                Chapter("v1a", pages("a", 1..10)),
                Chapter("v1b", pages("a", 11..20)),
                Chapter("v2a", pages("b", 1..10)),
                Chapter("v2b", "<p>${words(400)}</p>" + pages("b", 11..18)),
            ),
        )
        val book = checkNotNull(BookPages.build(pkg))
        assertEquals(BookPages.Source.REAL, book.source)
        assertEquals(20, book.totalPages)
        // The second volume's last document, above its first marker: its page carries in from the one before.
        assertEquals("10 / 20", book.display(3, 0, 300, 8_400) { if (it == "b11") 400 else null }?.footerText)
    }

    /**
     * The Android review's finding 16: a stray label below the run — prelims
     * numbered 1–4 in a volume numbered 601–900 — shows bare, as one past
     * the run's end does, not "1 / 900".
     */
    @Test
    fun `a stray label below the run shows bare, and a page below it is not offered`() {
        val pages = checkNotNull(BookPages.build(pageListBook((1..4).toList() + (601..900).toList())))
        assertEquals(601, pages.firstPage)
        assertEquals(900, pages.totalPages)
        val stray = pages.display(0, 0, 10, 90_000) { if (it == "p2") 0 else null }
        assertEquals("2", stray?.footerText)
        assertEquals("Page 2", stray?.spokenText)
        assertEquals("650 / 900", pages.display(0, 0, 10, 90_000) { if (it == "p650") 0 else null }?.footerText)
        assertEquals("a stray's own label still goes to it", BookPages.Target.Fragment(0, "p3"), pages.target("3"))
        assertNull("a page between the strays and the run is not there", pages.target("5"))
    }

    private fun pageListBook(numbers: List<Int>): EpubPackage {
        val body = numbers.joinToString("") { "<p><span id=\"p$it\"/>${words(299)}</p>" }
        val list = numbers.joinToString("\n") { "<li><a href=\"ch1.xhtml#p$it\">$it</a></li>" }
        return makeEpub(navExtra = "<nav epub:type=\"page-list\"><ol>$list</ol></nav>", chapters = listOf(Chapter("ch1", body)))
    }

    /**
     * Finding 11, first half: a volume continuing another's numbering, 601 to
     * 900, is a page list. Swift measured density against the largest label
     * alone (300 labels against 900) and fell back to estimated pages, so a
     * printed page like 650 could not be found.
     */
    @Test
    fun `a page list that starts at 601 is a page list`() {
        val pages = checkNotNull(BookPages.build(pageListBook((601..900).toList())))
        assertEquals(BookPages.Source.REAL, pages.source)
        assertEquals(900, pages.totalPages)
        assertEquals(BookPages.Target.Fragment(0, "p650"), pages.target("650"))
        assertEquals("650 / 900", pages.display(0, 0, 10, 90_000) { if (it == "p650") 0 else null }?.footerText)
        assertNull("below the run there is no page", pages.target("5"))
    }

    /**
     * Finding 11, second half: one stray label does not set every total.
     * Swift's labels 1–300 plus a stray 550 read "N / 550" everywhere.
     */
    @Test
    fun `one stray label does not set the total`() {
        val pages = checkNotNull(BookPages.build(pageListBook((1..300).toList() + 550)))
        assertEquals(BookPages.Source.REAL, pages.source)
        assertEquals(300, pages.totalPages)
        assertEquals("12 / 300", pages.display(0, 0, 10, 90_000) { if (it == "p12") 0 else null }?.footerText)
        // The stray is still a page of the book, with no total to misstate.
        assertEquals("550", pages.display(0, 0, 10, 90_000) { if (it == "p550") 0 else null }?.footerText)
        assertEquals(BookPages.Target.Fragment(0, "p550"), pages.target("550"))
    }

    /** A sparse list of chapter starts is still refused, by the same measure. */
    @Test
    fun `a sparse list of chapter starts is still not a page list`() {
        assertEquals(BookPages.Source.SIMULATED, BookPages.build(pageListBook(listOf(1, 15, 32, 47, 61)))?.source)
        assertEquals(BookPages.Source.SIMULATED, BookPages.build(pageListBook((0 until 12).map { 1 + it * 30 }))?.source)
    }

    /** Finding 14: "Page" goes before a number, never before a titled label. */
    @Test
    fun `a titled page is spoken by its own name`() {
        assertEquals("Cover Page", BookPages.Display("Cover Page", null).spokenText)
        assertEquals("Half Title", BookPages.Display("Half Title", null).spokenText)
        assertEquals("Page iv", BookPages.Display("iv", null).spokenText)
        assertEquals("Page XIV", BookPages.Display("XIV", null).spokenText)
        assertEquals("Page 3 of 5", BookPages.Display("3", 5).spokenText)
    }

    /**
     * Finding 15: a UTF-16 chapter counts as many characters as the same
     * chapter in UTF-8. Swift scanned the bytes as UTF-8 and counted every NUL.
     */
    @Test
    fun `a UTF-16 chapter counts the same as its UTF-8 twin`() {
        val html = "<?xml version=\"1.0\" encoding=\"UTF-16\"?><html><head><style>p { margin: 0 }</style></head>" +
            "<body><p>Café au lait, s’il vous plaît. 📖</p><p>A second paragraph.</p></body></html>"
        val utf8 = BookPages.visibleTextLength(html.replace("UTF-16", "UTF-8").toByteArray(Charsets.UTF_8))
        val littleEndian = byteArrayOf(0xFF.toByte(), 0xFE.toByte()) + html.toByteArray(Charsets.UTF_16LE)
        val bigEndian = html.toByteArray(Charsets.UTF_16BE)
        val expected = "Café au lait, s’il vous plaît. 📖 A second paragraph."
        assertEquals(expected.codePointCount(0, expected.length), utf8)
        assertEquals(utf8, BookPages.visibleTextLength(littleEndian))
        assertEquals(utf8, BookPages.visibleTextLength(bigEndian))
    }

    /**
     * Finding 2, the half that lives here: a page whose anchor the chapter has
     * no place for lands inside that page, not at the top of the chapter.
     * The page break that ends a chapter file lands on its last character;
     * one on a `<br>` mid-chapter lands just before the next page that does
     * resolve.
     */
    @Test
    fun `a page whose anchor is not in the laid-out chapter lands inside that page`() {
        val list = (1..4).joinToString("\n") { "<li><a href=\"ch1.xhtml#p$it\">$it</a></li>" } +
            "\n<li><a href=\"ch2.xhtml#p5\">5</a></li>"
        val pkg = makeEpub(
            navExtra = "<nav epub:type=\"page-list\"><ol>$list</ol></nav>",
            chapters = listOf(Chapter("ch1", prose(8000)), Chapter("ch2", prose(2000))),
        )
        val pages = checkNotNull(BookPages.build(pkg))
        // The chapter's parser kept p1 and p3, not p2 (on a <br>) or p4 (past the end).
        val kept = mapOf("p1" to 0, "p3" to 4000)
        val chapterLength = 8000
        assertEquals(0, pages.landingOffset(checkNotNull(pages.target("1")), chapterLength) { kept[it] })
        assertEquals(4000, pages.landingOffset(checkNotNull(pages.target("3")), chapterLength) { kept[it] })
        assertEquals("before page 3's start: page 2's last character", 3999, pages.landingOffset(checkNotNull(pages.target("2")), chapterLength) { kept[it] })
        assertEquals("the chapter's last character", 7999, pages.landingOffset(checkNotNull(pages.target("4")), chapterLength) { kept[it] })
    }

    /** Ids are found where they stand, in the same count as the length. */
    @Test
    fun `the scan finds where an anchor stands in the visible text`() {
        val scan = BookPages.scan(utf8("<html><head><title id=\"t\">x</title></head><body><p>Hello <span id=\"a\"/>world</p><p id='b'>Again</p></body></html>"), setOf("a", "b", "t"))
        assertEquals("Hello world Again".length, scan.length)
        assertEquals(6, scan.idOffsets["a"])
        assertEquals(12, scan.idOffsets["b"])
        assertNull("nothing in <head> is visible", scan.idOffsets["t"])
    }
}
