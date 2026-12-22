package com.benjaminissa.issareader.render

import com.benjaminissa.issareader.epub.ChapterMarkup
import com.benjaminissa.issareader.epub.EpubStyleSheet
import com.benjaminissa.issareader.epub.EpubXml
import com.benjaminissa.issareader.epub.NoteFinder
import com.benjaminissa.issareader.epub.link
import com.benjaminissa.issareader.testing.NotesBook
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.lang.management.ManagementFactory

/**
 * Links and raised numbers, as the parser marks them. Ported from
 * `ChapterLinkTests.swift`; what a line's height does is in `:render-android`'s
 * `ChapterLinkLayoutTest`, where there are fonts to measure.
 */
class ChapterLinkTest {
    private fun parse(body: String, css: String = "", isLive: ((String) -> Boolean)? = { true }): StyledChapter =
        ChapterParser(ReaderStyle(), isLiveLink = isLive).parse(
            "<html><head><style>$css</style></head><body>$body</body></html>".toByteArray(), "ch.xhtml",
        )

    private fun StyledChapter.words(link: ChapterLink): String = text.substring(link.range.location, link.range.end)

    /** The style over the first place some words occur. */
    private fun StyledChapter.styleOf(words: String): RunStyle {
        val index = text.indexOf(words)
        assertTrue("no $words in $text", index >= 0)
        return style(index)
    }

    // Links

    /** The rule everything else rests on: a saved place is an offset into this string. */
    @Test
    fun `marking links changes no character and moves no id`() {
        for ((key, path) in ParserParityTest.books()) {
            val book = runCatching { openBook(path) }.getOrNull() ?: continue
            for (item in book.spine) {
                val data = runCatching { book.archive.read(item.href) }.getOrNull() ?: continue
                val plain = runCatching { ChapterParser(ReaderStyle()).parse(data, item.href) }.getOrNull() ?: continue
                val marked = ChapterParser(ReaderStyle(), isLiveLink = { true }).parse(data, item.href)
                assertEquals("$key ${item.href}", plain.text, marked.text)
                assertEquals("$key ${item.href}", plain.fragmentRanges, marked.fragmentRanges)
                assertEquals("a link is beside the runs, not in them", plain.runs, marked.runs)
                assertTrue(plain.links.isEmpty())
            }
        }
    }

    @Test
    fun `a live link is listed with its words, its href and its number`() {
        val chapter = parse("""<p>The <a href="#quay">old quay</a> at noon.</p>""")
        val link = chapter.links.single()
        assertEquals("old quay", chapter.words(link))
        assertEquals("#quay", link.href)
        assertEquals(0, link.ordinal)
        assertEquals(false, link.isMarkedNote)
        assertTrue(parse("""<p>The <a href="#quay">old quay</a>.</p>""", isLive = null).links.isEmpty())
    }

    /**
     * In a book that is one file with a note to most of its paragraphs, a copy
     * of the chapter for each link was gigabytes each time it was opened.
     */
    @Test
    fun `a chapter's links cost no copy of the chapter each`() {
        val threads = ManagementFactory.getThreadMXBean() as com.sun.management.ThreadMXBean
        val body = (0 until 500).joinToString("") { """<p>${"lamp ".repeat(100)}<a href="#n$it">$it</a></p>""" }
        fun allocated(isLive: ((String) -> Boolean)?): Pair<Long, StyledChapter> {
            val before = threads.getThreadAllocatedBytes(Thread.currentThread().id)
            val chapter = parse(body, isLive = isLive)
            return threads.getThreadAllocatedBytes(Thread.currentThread().id) - before to chapter
        }
        allocated { true }
        val (plain, _) = allocated(null)
        val (linked, chapter) = allocated { true }
        assertEquals(500, chapter.links.size)
        assertEquals("499", chapter.words(chapter.links.last()))
        val copies = (linked - plain) / chapter.text.length
        assertTrue("500 links cost what $copies copies of the text would", copies < 50)
    }

    /** `<a name="_ftn1">` is how a book made with a word processor marks a note. */
    @Test
    fun `a place with a name and no id can be led to, and claims no characters`() {
        val chapter = parse(
            """
                <p>One<a href="#_ftn1" name="_ftnref1">[1]</a>.</p><p id="p"><a href="#_ftnref1" name="_ftn1">[1]</a> Two.</p>
                <p><a name="last"/>Three.</p><p name="no">Four.</p>
            """,
        )
        val text = chapter.text
        assertEquals(TextRange(text.indexOf("[1]"), 3), chapter.fragmentRanges["_ftnref1"])
        assertEquals(TextRange(text.indexOf("[1] Two"), 3), chapter.fragmentRanges["_ftn1"])
        assertEquals(TextRange(text.indexOf("Three"), 0), chapter.fragmentRanges["last"])
        assertNull(chapter.fragmentRanges["no"])
        assertEquals(setOf("p"), chapter.runs.mapNotNull { it.fragmentId }.toSet())
    }

    @Test
    fun `an id is the place meant when a name is the same, before it or after`() {
        for (body in listOf(
            """<p><a name="n">One</a></p><p id="n">Two</p>""", """<p id="n">Two</p><p><a name="n">One</a></p>""",
        )) {
            val chapter = parse(body)
            val range = chapter.fragmentRanges.getValue("n")
            assertTrue(body, chapter.text.substring(range.location, range.end).startsWith("Two"))
        }
    }

    @Test
    fun `a refused link is plain words, and the ones after it keep their numbers`() {
        val chapter = parse(
            """<p><a id="page_1"/><a href="one">one</a> <a href="bad">two</a> <a href="">three</a> <a href="four">four</a></p>""",
            isLive = { it != "bad" },
        )
        assertEquals(listOf("one", "four"), chapter.links.map { it.href })
        assertEquals(listOf(0, 2), chapter.links.map { it.ordinal })
        assertEquals(listOf("one", "four"), chapter.links.map { chapter.words(it) })
    }

    /** The note finder reads the file again and counts for itself. */
    @Test
    fun `the renderer and the note finder number a chapter's links alike`() {
        val body = """
            <p><a href="a">a</a><script><a href="x">x</a></script><sup><a href="b">b</a></sup></p>
            <ul><li><a href="c"><b>c</b></a></li></ul><p><a href="d"> </a><a href="e">e</a></p>
        """
        val chapter = parse(body)
        val counted = ChapterMarkup.links(EpubXml.parse("<html><body>$body</body></html>".toByteArray())).map { it["href"] }
        assertEquals(listOf("a", "b", "c", "d", "e"), counted)
        for (link in chapter.links) assertEquals(link.href, counted[link.ordinal])
        // The one round a space can be neither seen nor aimed at.
        assertEquals(listOf("a", "b", "c", "e"), chapter.links.map { it.href })
    }

    @Test
    fun `a link is its words, without the spaces round them`() {
        val chapter = parse("""  <p> <a href="a"> first </a> and <a href="b">${'\u00A0'}last${'\u00A0'}</a> </p>""")
        assertEquals(listOf("first", "last"), chapter.links.map { chapter.words(it) })
    }

    @Test
    fun `a link round a whole paragraph ends with its last word`() {
        val chapter = parse("""<p>x</p><a href="a"><p>The Ferry</p></a><p>y</p>""")
        assertEquals(listOf("The Ferry"), chapter.links.map { chapter.words(it) })
    }

    @Test
    fun `the publisher's own mark for a note is passed on`() {
        val chapter = parse(
            """
                <p xmlns:epub="e">a<a epub:type="noteref" href="1">1</a> b<a role="doc-noteref" href="2">2</a> c<a href="3">3</a></p>
            """,
        )
        assertEquals(listOf(true, true, false), chapter.links.map { it.isMarkedNote })
    }

    // Raised and lowered

    @Test
    fun `a raised mark is smaller and higher, a lowered one smaller and lower`() {
        val chapter = parse("<p>H<sub>2</sub>O on the 3<sup>rd</sup> day</p>", isLive = null)
        assertEquals("H2O on the 3rd day", chapter.text)
        assertNull(chapter.styleOf("O on").script)
        assertEquals(Script(isRaised = true, bodyScale = 1.0), chapter.styleOf("rd").script)
        assertEquals(0.7, chapter.styleOf("rd").sizeScale, 1e-9)
        assertEquals(Script(isRaised = false, bodyScale = 1.0), chapter.styleOf("2").script)
        assertEquals(0.7, chapter.styleOf("2").sizeScale, 1e-9)
    }

    @Test
    fun `a class raises a mark as a tag does`() {
        for ((markup, scale, isRaised) in listOf(
            Triple("<span class=\"up\">7</span>", 0.7, true),
            Triple("<a class=\"up\" href=\"x\">7</a>", 0.7, true),
            // The book's own size stands when it is smaller, and not when it is
            // too large to be lifted without pushing the line apart.
            Triple("<span class=\"up tiny\">7</span>", 0.5, true),
            Triple("<span class=\"up most\">7</span>", 0.7, true),
            // One step, however it is nested.
            Triple("<sup><span class=\"up\">7</span></sup>", 0.7, true),
            Triple("<span class=\"up\"><sup><small>7</small></sup></span>", 0.7, true),
            // A reset says baseline and then lifts the mark by other means.
            Triple("<sup class=\"flat\">7</sup>", 0.7, true),
            Triple("<span class=\"flat\">7</span>", 1.0, false),
        )) {
            val found = parse(
                "<p>quay$markup and on</p>",
                css = ".up {vertical-align: super} .flat {vertical-align: baseline} .tiny {font-size: 50%} .most {font-size: 90%}",
            ).styleOf("7")
            assertEquals(markup, scale, found.sizeScale, 1e-9)
            assertEquals(markup, isRaised, found.script?.isRaised ?: false)
        }
    }

    @Test
    fun `a paragraph or a table's cell said to be super is set as it always was`() {
        val chapter = parse(
            """<p class="up">words</p><table><tr><td class="up">cell</td></tr></table>""",
            css = ".up {vertical-align: super}",
        )
        for (words in listOf("words", "cell")) {
            assertNull(chapter.styleOf(words).script)
            assertEquals(1.0, chapter.styleOf(words).sizeScale, 0.0)
        }
    }

    @Test
    fun `a raised mark in a heading is measured against the heading`() {
        val chapter = parse("<h1>The Ferry<sup>1</sup></h1>")
        assertEquals(Script(isRaised = true, bodyScale = 1.9), chapter.styleOf("1").script)
        assertEquals(1.9 * 0.7, chapter.styleOf("1").sizeScale, 1e-9)
    }

    /** The reason the shift is capped: a line is as tall as the tallest thing on it. */
    @Test
    fun `a mark is never moved past the room its smaller size leaves`() {
        val raised = Script(isRaised = true, bodyScale = 1.0)
        assertEquals("a third of the size, when there is room", 6.8, raised.shift(20.0, 20.0, 5.0, 11.0, 3.5), 1e-9)
        assertEquals("the room there is, when there is less", 6.0, raised.shift(20.0, 20.0, 5.0, 14.0, 3.5), 1e-9)
        assertEquals("and none", 0.0, raised.shift(20.0, 14.0, 5.0, 14.5, 3.5), 0.0)

        val lowered = Script(isRaised = false, bodyScale = 1.0)
        assertEquals(-1.5, lowered.shift(20.0, 20.0, 5.0, 14.0, 3.5), 1e-9)
        assertEquals(-3.2, lowered.shift(20.0, 20.0, 9.0, 14.0, 3.5), 1e-9)
        assertEquals(0.0, lowered.shift(20.0, 20.0, 3.0, 14.0, 3.5), 0.0)
    }

    // A note by itself

    @Test
    fun `a note is set as the chapter sets it, with its picture and its class`() {
        val book = openBook(NotesBook.PATH)
        val href = "OEBPS/ch1.xhtml"
        val images = ArchiveImageSource(book.archive)
        val parser = ChapterParser(
            ReaderStyle(),
            loadImage = { images.image(it) },
            loadStyleSheet = { path ->
                runCatching { EpubStyleSheet().adding(book.archive.read(path).decodeToString()) }.getOrNull()
            },
            isLiveLink = { book.link(it, base = href) != null },
        )
        val chapter = parser.parse(book.archive.read(href), href)

        val second = chapter.links.first { it.href == "#n2" }
        val note = NoteFinder.note(second.ordinal, href, book)!!
        val shown = parser.parse(note.elements, note.document, note.href)
        assertTrue(shown.text.startsWith("The board met on the first Tuesday"))
        assertTrue(shown.text.endsWith("Nobody else would sit in it."))
        assertEquals("A plan of the board's room", shown.plates.single().alt)

        val first = chapter.links.first { it.href == "#n1" }
        val short = NoteFinder.note(first.ordinal, href, book)!!
        val set = parser.parse(short.elements, short.document, short.href)
        assertEquals("Forty by her own count. The board counted thirty-eight.", set.text)
        assertTrue(set.styleOf("board").italic)
        assertTrue(set.links.isEmpty())
    }
}
