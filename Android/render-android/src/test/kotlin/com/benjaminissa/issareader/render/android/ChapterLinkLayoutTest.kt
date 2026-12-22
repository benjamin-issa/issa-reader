package com.benjaminissa.issareader.render.android

import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import com.benjaminissa.issareader.render.ChapterLink
import com.benjaminissa.issareader.render.ChapterParser
import com.benjaminissa.issareader.render.PageRect
import com.benjaminissa.issareader.render.ReaderStyle
import com.benjaminissa.issareader.render.ReaderTheme
import com.benjaminissa.issareader.render.RenderedPage
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

/**
 * Links and raised numbers on a laid-out page: `LinkLayoutTests.swift`, and the
 * cases of `ViewportTests.swift` and `ChapterLinkTests.swift` that need a real
 * layout. The arithmetic is `:render`'s `LinkHitsTest` and `ViewportTest`.
 */
@RunWith(RobolectricTestRunner::class)
@GraphicsMode(GraphicsMode.Mode.NATIVE)
@Config(sdk = [36])
class ChapterLinkLayoutTest {
    private val filler = "The harbour board paid for oil and for wicks and for a new bucket every second spring. "

    private fun laid(
        body: String,
        style: ReaderStyle = ReaderStyle(),
        width: Double = 320.0,
        height: Double = 480.0,
    ): ChapterLayout {
        val chapter = ChapterParser(style, isLiveLink = { true })
            .parse("<html><body>$body</body></html>".toByteArray(), "ch.xhtml")
        return laidOut(chapter, width, height, style)
    }

    /**
     * Three links to a paragraph and several pages of them, the last of each
     * three at the end of its paragraph.
     */
    private fun chapter(paragraphs: Int = 12, style: ReaderStyle = ReaderStyle()): ChapterLayout = laid(
        (0 until paragraphs).joinToString("") { index ->
            """<p id="p$index">$filler<a href="#a$index">quay $index</a> $filler""" +
                """word<sup><a href="#b$index">$index</a></sup> ${filler}end.<a href="#c$index">*</a></p>"""
        },
        style,
    )

    private fun ChapterLayout.link(point: Pair<Double, Double>, page: RenderedPage, reach: Double) =
        link(point.first, point.second, page, reach)

    private fun centre(rect: PageRect) = rect.midX to rect.midY

    // Hits

    @Test
    fun `a tap reaches the link that was tapped, every one on a middle page and the last`() {
        val layout = chapter()
        assertTrue(layout.pages.size > 3)
        for (page in listOf(layout.pages[layout.pages.size / 2], layout.pages.last())) {
            val links = layout.links(page)
            assertTrue("a page with one link proves nothing", links.size >= 2)
            for (link in links) {
                val point = centre(layout.rects(link, page).first())
                assertEquals(link, layout.link(point, page, 0.0))
                assertEquals(link, layout.link(point, page, 24.0))
            }
        }
        assertEquals(layout.links.last(), layout.links(layout.pages.last()).last())
    }

    /**
     * `characterIndex` answers with the line's last character for all of this
     * blank, so a rule built on it opened the note from half an inch away.
     */
    @Test
    fun `the blank after a line that ends in a note is not the note`() {
        val layout = chapter()
        var tried = 0
        for (page in layout.pages) {
            for (link in layout.links(page).filter { it.href.startsWith("#c") }) {
                val rect = layout.rects(link, page).last()
                if (rect.maxX >= 240) continue
                tried += 1
                assertTrue("the mark is one character wide, not the rest of the line: $rect", rect.width < 20)
                assertNull(layout.link(rect.maxX + 40, rect.midY, page, 24.0))
                assertNull(layout.link(rect.maxX + 40, rect.midY, page, 0.0))
                assertEquals(link, layout.link(rect.maxX + 5, rect.midY, page, 24.0))
            }
        }
        assertTrue(tried > 1)
    }

    @Test
    fun `a link that runs over the turn is on both pages, each with its own part`() {
        val layout = laid("""<p>start <a href="1">${"lamp and wick ".repeat(120)}</a></p>""", height = 200.0)
        assertTrue(layout.pages.size > 2)
        for (page in layout.pages) {
            val rects = layout.rects(layout.links(page).single(), page)
            assertTrue(rects.isNotEmpty())
            val height = layout.contentHeight(page)
            for (rect in rects) assertTrue("page ${page.index}: $rect", rect.minY > -1 && rect.maxY < height + 1)
        }
    }

    @Test
    fun `a page lists its own links in reading order and nobody else's`() {
        val layout = chapter()
        val seen = layout.pages.flatMap { page -> layout.links(page).map { it.ordinal } }
        assertEquals(seen.sorted(), seen)
        assertEquals(layout.links.map { it.ordinal }, seen.distinct())
    }

    // Raised numbers

    /**
     * The reason the shift is capped. Every face the app ships, at every
     * spacing: a page with notes on it is spaced like a page without.
     */
    @Test
    fun `a raised or lowered mark makes no line taller`() {
        for (family in listOf("Literata", "Source Serif 4", "Atkinson Hyperlegible Next", "OpenDyslexic")) {
            for (spacing in ReaderStyle.LineSpacing.entries) {
                val style = ReaderStyle(typeface = ReaderStyle.Typeface.Bundled(family), lineSpacing = spacing)
                fun heights(mark: String) =
                    laid("<p>$filler${filler}board$mark $filler</p>", style).lines.map { it.bottom - it.top }
                val plain = heights("")
                assertTrue(plain.size > 3)
                for (tag in listOf("sup", "sub")) {
                    for (height in heights("<$tag>12</$tag>")) assertEquals("$family $spacing $tag", plain.first(), height, 0.0)
                }
            }
        }
    }

    /**
     * The only test that draws the shift. Beside a letter of the body's own size,
     * which is what gives the line its height, so all three stand on one line at
     * one place, and what is measured is the mark and not the letter.
     */
    @Test
    fun `a raised mark is drawn above where the same mark stands on the line, and a lowered one below`() {
        val style = ReaderStyle(fontSize = 32.0)
        fun drawn(body: String): Bitmap {
            val layout = laid("<p>$body</p>", style)
            return render(layout, layout.pages.first(), 120, 80)
        }
        fun hasInk(bitmap: Bitmap, x: Int, y: Int) = Color.red(bitmap.getPixel(x, y)) < 128
        val letter = drawn("H")
        val edge = (0 until 120).last { x -> (0 until 80).any { y -> hasInk(letter, x, y) } }
        fun inkRows(mark: String): IntRange {
            val bitmap = drawn("H$mark")
            val rows = (0 until 80).filter { y -> (edge + 1 until 120).any { x -> hasInk(bitmap, x, y) } }
            return rows.first()..rows.last()
        }
        // Small type each time, so that only the shift is being compared.
        val level = inkRows("""<span style="font-size: 70%">1</span>""")
        val raised = inkRows("<sup>1</sup>")
        val lowered = inkRows("<sub>1</sub>")
        assertTrue("raised $raised, level $level", raised.last <= level.last - 2)
        assertTrue("lowered $lowered, level $level", lowered.last > level.last)
        for (mark in listOf(raised, lowered)) {
            assertEquals("a mark is one size, wherever it stands", level.last - level.first, mark.last - mark.first)
        }
    }

    @Test
    fun `a raised number does not break the mark over its sentence`() {
        fun rows(mark: String): Int {
            val layout = laid("""<p><span id="s">${filler}word$mark and $filler</span></p>""")
            return layout.highlightLines("s", layout.pages.first()).size
        }
        for (tag in listOf("sup", "sub")) assertEquals(tag, rows("12"), rows("<$tag>12</$tag>"))
    }

    // Ink

    private fun pixels(layout: ChapterLayout, page: RenderedPage): IntArray {
        val bitmap = render(layout, page, 320, 480)
        return IntArray(320 * 480).also { bitmap.getPixels(it, 0, 320, 0, 0, 320, 480) }
    }

    @Test
    fun `a link is drawn in its own ink, and a new page colour gives it the new one`() {
        val layout = chapter(paragraphs = 3)
        val page = layout.pages.first()
        assertTrue(pixels(layout, page).any { it == ReaderTheme.PAPER.link.argb })

        val before = layout.pages
        layout.recolour(ReaderTheme.SLATE.text, ReaderTheme.SLATE.link)
        val after = pixels(layout, page)
        assertTrue(after.any { it == ReaderTheme.SLATE.link.argb })
        assertTrue(after.any { it == ReaderTheme.SLATE.text.argb })
        assertTrue("a link kept the old page's ink", after.none { it == ReaderTheme.PAPER.link.argb })
        assertEquals("a colour moves nothing", before, layout.pages)
    }

    /**
     * The one way this could go wrong unseen: the page turns dark and the links
     * keep the brown they had on paper.
     */
    @Test
    fun `a caller that names no link ink leaves none of the old page's behind`() {
        val layout = chapter(paragraphs = 3)
        layout.recolour(ReaderTheme.SLATE.text)
        val after = pixels(layout, layout.pages.first())
        assertTrue(after.none { it == ReaderTheme.PAPER.link.argb })
        assertTrue(after.any { it == ReaderTheme.SLATE.text.argb })
    }

    @Test
    fun `marking links moves no line`() {
        val body = "<p>$filler<a href=\"#a\">quay and harbour</a> $filler</p>".repeat(8)
        val plain = ChapterParser(ReaderStyle()).parse("<html><body>$body</body></html>".toByteArray(), "c")
        assertEquals(laidOut(plain, 320.0, 480.0).lines, laid(body).lines)
    }

    /**
     * On an E Ink page the narrated sentence is a black block with the words
     * drawn again in white. A link that kept its own black would be a hole in
     * the sentence, and one that stayed white afterwards would be missing from
     * the page.
     */
    @Test
    fun `a link in an inverted mark is drawn in the mark's ink, and in its own again after`() {
        val layout = chapter(paragraphs = 1, style = ReaderStyle(theme = ReaderTheme.EINK))
        val page = layout.pages.first()
        val link: ChapterLink = layout.links.first()
        val rect = layout.rects(link, page).first()
        fun inked(ink: Int?): Int {
            val bitmap = Bitmap.createBitmap(320, 480, Bitmap.Config.ARGB_8888)
            val canvas = Canvas(bitmap)
            canvas.drawColor(if (ink == Color.WHITE) Color.BLACK else Color.WHITE)
            layout.draw(page, canvas, ink)
            var count = 0
            for (y in rect.minY.toInt() until rect.maxY.toInt()) {
                for (x in rect.minX.toInt() until rect.maxX.toInt()) {
                    val bright = Color.red(bitmap.getPixel(x, y)) > 128
                    if (bright == (ink == Color.WHITE)) count += 1
                }
            }
            return count
        }
        val own = inked(null)
        assertTrue("the words and the line under them", own > 40)
        assertEquals(own.toDouble(), inked(Color.WHITE).toDouble(), own * 0.25)
        assertEquals("its own ink again", own, inked(null))
    }

    // One tall column

    @Test
    fun `a laid-out chapter's lines tile its text, and a place put back at the top is the same place`() {
        val layout = chapter()
        val lines = layout.lines
        assertEquals(0, lines.first().start)
        assertEquals(layout.text.length, lines.last().end)
        for ((line, next) in lines.zipWithNext()) {
            assertEquals(line.end, next.start)
            assertTrue(line.bottom <= next.top + 0.01)
        }
        for (line in listOf(lines[lines.size / 2], lines.last())) {
            assertEquals(line.top, layout.offsetOfCharacter(line.start), 0.0)
            assertEquals(line.start, layout.characterAtOrBelow(line.top))
        }
        assertEquals(lines.last().bottom, layout.contentHeight, 0.0)
        assertTrue(layout.contentHeight(layout.pages.last()).isFinite())
    }

    @Test
    fun `what is on screen answers what a page does`() {
        val layout = laid(
            (0 until 20).joinToString("") { """<p id="p$it">Lamp $it was for the <a href="#$it">evening $it</a>.</p>""" },
        )
        val top = layout.lines[10].top - 5
        val page = layout.pageForViewport(top, 100.0)
        val first = layout.links(page).first()
        assertEquals("#10", first.href)
        val rect = layout.rects(first, page).first()
        assertEquals(first, layout.link(rect.midX, rect.midY, page, 0.0))
        assertTrue(layout.spokenText(page).startsWith("Lamp 10 was"))
        assertFalse(layout.pages.any { it.index == page.index })
    }
}
