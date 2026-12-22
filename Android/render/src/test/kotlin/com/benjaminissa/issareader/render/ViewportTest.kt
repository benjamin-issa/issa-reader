package com.benjaminissa.issareader.render

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import kotlin.math.ceil

/**
 * The chapter as one column, on lines whose every number is known. The cases of
 * `ViewportTests.swift`; the laid-out chapter they run on there is
 * `ChapterLinkLayoutTest`'s in `:render-android`.
 */
class ViewportTest {
    /** Twenty headings, each with three lines of text under it and a gap round both. */
    private val lines: List<LineBox> = buildList {
        var y = 0.0
        var at = 0
        repeat(20) {
            add(LineBox(y, y + 31.4, at, at + 8))
            y += 31.4 + 10.45
            at += 8
            repeat(3) { index ->
                val length = if (index == 2) 17 else 42
                add(LineBox(y, y + 26.6, at, at + length))
                y += 26.6
                at += length
            }
            y += 5.7
        }
    }
    private val textLength = lines.last().end
    private val column = ChapterColumn(lines, textLength)

    @Test
    fun `a page's content ends where the next begins, and the last page's with its last line`() {
        val pages = Paginator.computePages(lines, pageHeight = 200.0, textLength = textLength)
        assertTrue(pages.size > 4)
        assertEquals(Double.POSITIVE_INFINITY, pages.last().contentBottom, 0.0)
        var y = 0.0
        for (page in pages) {
            assertEquals("page ${page.index} begins where the one before it ended", y, page.yOffset, 0.01)
            val height = column.contentHeight(page)
            assertTrue(height.isFinite() && height > 0)
            y += height
        }
        assertEquals(column.contentHeight, y, 0.01)
        assertEquals(lines.last().bottom, column.contentHeight, 0.0)
    }

    /**
     * Saved at one size of screen and opened at another: the same line is at
     * the top, however many times.
     */
    @Test
    fun `a place put back at the top is the same place, a middle line, the last, and all the rest`() {
        for (line in listOf(lines[lines.size / 2], lines.last(), lines.first()) + lines) {
            val y = column.offsetOfCharacter(line.start)
            assertEquals(line.top, y, 0.0)
            assertEquals(line.start, column.characterAtOrBelow(y))
            // From the middle of the line, and from its last character.
            assertEquals(line.top, column.offsetOfCharacter((line.start + line.end) / 2), 0.0)
            assertEquals(line.top, column.offsetOfCharacter(line.end - 1), 0.0)
            // A screen rounds where it stops to its own pixels.
            for (scale in listOf(2.0, 3.0)) {
                assertEquals(line.start, column.characterAtOrBelow(ceil(y * scale) / scale))
            }
        }
    }

    @Test
    fun `a line cut by the top edge is not the first whole one`() {
        val middle = lines.size / 2
        assertEquals(lines[middle + 1].start, column.characterAtOrBelow(lines[middle].top + 3))
        assertEquals(lines[middle].start, column.characterAtOrBelow(lines[middle].top - 3))
    }

    @Test
    fun `past either end there is still an answer`() {
        val last = lines.last()
        assertEquals(0, column.characterAtOrBelow(-500.0))
        assertEquals(last.start, column.characterAtOrBelow(last.top + 5))
        assertEquals(last.start, column.characterAtOrBelow(1e9))
        assertEquals(last.top, column.offsetOfCharacter(textLength), 0.0)
        assertEquals(last.top, column.offsetOfCharacter(1_000_000), 0.0)
        assertEquals(0.0, column.offsetOfCharacter(-1), 0.0)

        val empty = ChapterColumn(emptyList(), 0)
        assertEquals(0.0, empty.offsetOfCharacter(0), 0.0)
        assertEquals(0, empty.characterAtOrBelow(40.0))
        assertEquals(0, empty.page(0.0, 200.0).characterRange.length)
        assertEquals(0.0, empty.contentHeight, 0.0)
    }

    @Test
    fun `what is on screen is the whole lines on it and no half ones`() {
        for (index in listOf(0, lines.size / 2, lines.size - 6)) {
            // Cut through the line before and the one after.
            val top = if (index == 0) 0.0 else lines[index - 1].top + 4
            val bottom = lines[index + 4].bottom + 4
            val page = column.page(top, bottom - top)
            assertEquals(lines[index].start, page.characterRange.location)
            assertEquals(lines[index + 4].end, page.characterRange.end)
            assertEquals(lines[index].top, page.yOffset, 0.0)
            assertEquals(lines[index + 4].bottom, page.contentBottom, 0.0)
            assertEquals(bottom - top, page.height, 0.0)
            assertEquals(ChapterColumn.VIEWPORT_INDEX, page.index)
            assertFalse(page.index >= 0)
        }
    }

    @Test
    fun `a line exactly at either edge is whole`() {
        val middle = lines.size / 2
        val page = column.page(lines[middle].top, lines[middle + 2].bottom - lines[middle].top)
        assertEquals(lines[middle].start, page.characterRange.location)
        assertEquals(lines[middle + 2].end, page.characterRange.end)
    }

    @Test
    fun `the last lines are on screen when the column is scrolled to its end, and past it`() {
        val end = column.contentHeight
        for (over in listOf(0.0, 60.0)) {
            val page = column.page(end - 200 + over, 200.0)
            assertEquals(textLength, page.characterRange.end)
            assertEquals(end, page.contentBottom, 0.0)
        }
        assertEquals(TextRange(textLength, 0), column.page(end + 10, 200.0).characterRange)
    }

    @Test
    fun `a screen inside one tall line is showing that line`() {
        val tall = ChapterColumn(
            listOf(LineBox(0.0, 20.0, 0, 10), LineBox(20.0, 520.0, 10, 12), LineBox(520.0, 540.0, 12, 20)), 20,
        )
        assertEquals(TextRange(10, 2), tall.page(100.0, 300.0).characterRange)
        // Two cut lines and no whole one: the one there is more of.
        assertEquals(TextRange(10, 2), tall.page(15.0, 300.0).characterRange)
        assertEquals(TextRange(12, 8), tall.page(515.0, 18.0).characterRange)
    }
}
