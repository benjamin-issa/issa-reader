package com.benjaminissa.issareader.render

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import kotlin.math.ceil

/** A chapter cut into pieces to scroll, on lines whose every number is known. The cases of `ScrollGeometryTests.swift`. */
class ScrollGeometryTest {
    /** Twenty headings, each with three lines of text under it and a gap round both, none of them on a whole pixel. */
    private val lines: List<LineBox> = buildList {
        var y = 3.3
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
    private val pages = Paginator.computePages(lines, pageHeight = 200.0, textLength = textLength)
    private val content = ScrollContent(lines, pages, textLength)
    private val extent = ScrollExtent(content.contentHeight, tail = 80.0, viewport = 200.0)

    @Test
    fun `the pieces cover the chapter exactly, on whole pixels, with nothing between them and nothing twice`() {
        assertTrue(pages.size > 8)
        var bottom = 0
        for (index in pages.indices) {
            val tile = checkNotNull(content.tile(index))
            assertEquals("piece $index begins where the one before it ends", bottom, tile.top)
            assertTrue(tile.height > 0)
            bottom = tile.bottom
        }
        assertEquals(ceil(content.contentHeight).toInt(), bottom)
        assertNull(content.tile(-1))
        assertNull(content.tile(pages.size))
    }

    @Test
    fun `every line is whole in one piece`() {
        for (line in lines) {
            val tiles = pages.indices.map { checkNotNull(content.tile(it)) }
            val at = tiles.first { line.top >= it.top - 1 && line.top < it.bottom - 1 }
            assertTrue("$line is cut by $at", line.bottom <= at.bottom + 1)
        }
    }

    /** So that a mark, or a sentence being read, that runs over a join is one shape. */
    @Test
    fun `a piece draws the lines either side of its joins, and its own at the same height as the chapter's`() {
        for (index in pages.indices) {
            val tile = checkNotNull(content.tile(index))
            assertTrue(tile.overlap >= 0)
            assertEquals(tile.top.toDouble(), tile.page.yOffset + tile.overlap, 0.0)
            assertEquals(tile.page.yOffset + tile.page.height, tile.page.contentBottom, 0.0)
            assertTrue(tile.page.contentBottom >= tile.bottom)
            if (index > 0) assertTrue("two lines above", lines.count { it.top >= tile.page.yOffset - 0.01 && it.top < pages[index].yOffset - 0.01 } == 2)
            if (index < pages.lastIndex) {
                assertTrue("two lines below", lines.count { it.top >= pages[index + 1].yOffset - 0.01 && it.bottom <= tile.page.contentBottom + 0.01 } == 2)
            }
        }
    }

    @Test
    fun `the pieces in view are the ones with anything of them there`() {
        assertEquals(0..0, content.pageIndices(-50.0, 0.0))
        val second = checkNotNull(content.tile(1))
        assertEquals(1, content.pageIndex(second.top.toDouble()))
        assertEquals(0, content.pageIndex(second.top - 1.0))
        assertEquals(0..1, content.pageIndices(second.top - 1.0, second.top + 10.0))
        assertEquals(pages.lastIndex, content.pageIndex(1_000_000.0))
        assertTrue(ScrollContent(emptyList(), emptyList(), 0).pageIndices(0.0, 100.0).isEmpty())
    }

    @Test
    fun `what a finger can land on begins at the top of the view, and has the lines cut by its edges`() {
        val top = lines[10].top + 5
        val page = content.pageTouching(top, 200.0)
        assertEquals(top, page.yOffset, 0.0)
        assertEquals(top + 200, page.contentBottom, 0.0)
        assertEquals("the line the top edge cuts", lines[10].start, page.characterRange.location)
        assertEquals("and the one the bottom does", lines.last { it.top < top + 200 }.end, page.characterRange.end)
    }

    @Test
    fun `a stretch of text stands from its first line to its last`() {
        val range = TextRange(lines[5].start + 3, lines[7].start - lines[5].start)
        val heights = checkNotNull(content.heights(range))
        assertEquals(lines[5].top, heights.start, 0.0)
        assertEquals(lines[7].bottom, heights.endInclusive, 0.0)
        assertNull(content.heights(TextRange(4, 0)))
    }

    @Test
    fun `a chapter goes as far as its footer, and one shorter than the screen goes nowhere`() {
        assertEquals(ceil(content.contentHeight + 80) - 200, extent.furthest, 1.0)
        assertTrue(extent.isAtEnd(extent.furthest) && !extent.isAtStart(extent.furthest))
        assertEquals(0.0, extent.clamped(-4.0), 0.0)
        assertEquals(extent.furthest, extent.clamped(1_000_000.0), 0.0)
        val short = ScrollExtent(content = 90.0, tail = 40.0, viewport = 200.0)
        assertEquals(0.0, short.furthest, 0.0)
        assertTrue(short.isAtStart(0.0) && short.isAtEnd(0.0))
    }

    @Test
    fun `a screen on begins with the last line seen, and going all the way there and back ends at either end`() {
        var top = 0.0
        val stops = arrayListOf(top)
        while (true) {
            val next = content.topStepping(top, forward = true, extent) ?: break
            assertTrue("it went on", next > top)
            val lastSeen = lines.last { it.bottom <= top + extent.viewport + 0.5 }
            assertTrue("no line is passed over", next <= lastSeen.top + 0.01)
            top = next
            stops += top
            assertTrue(stops.size < 100)
        }
        assertEquals(extent.furthest, top, 0.0)
        while (true) {
            val back = content.topStepping(top, forward = false, extent) ?: break
            assertTrue("it went back", back < top)
            top = back
            stops += top
            assertTrue(stops.size < 200)
        }
        assertEquals(0.0, top, 0.0)
    }

    @Test
    fun `a line taller than the screen is still got past`() {
        val tall = listOf(LineBox(0.0, 20.0, 0, 5), LineBox(20.0, 920.0, 5, 6), LineBox(920.0, 940.0, 6, 12))
        val content = ScrollContent(tall, Paginator.computePages(tall, 200.0, 12), 12)
        val extent = ScrollExtent(content.contentHeight, 0.0, 200.0)
        var top = 0.0
        var steps = 0
        while (true) {
            top = content.topStepping(top, forward = true, extent) ?: break
            steps += 1
            assertTrue(steps < 20)
        }
        assertEquals(extent.furthest, top, 0.0)
        while (true) {
            top = content.topStepping(top, forward = false, extent) ?: break
            steps += 1
            assertTrue(steps < 60)
        }
        assertEquals(0.0, top, 0.0)
    }

    @Test
    fun `a sentence in view is followed where it is, and one that is not is put a third down`() {
        assertNull(extent.topFollowing(300.0..340.0, top = 250.0))
        val top = checkNotNull(extent.topFollowing(500.0..530.0, top = 250.0))
        assertEquals(500 - 200.0 / 3, top, 0.01)
        assertEquals("one too tall for that, to its end", 700.0 - 200, checkNotNull(extent.topFollowing(520.0..700.0, top = 0.0)), 0.01)
        assertEquals("one taller than the screen, from its start", 520.0, checkNotNull(extent.topFollowing(520.0..900.0, top = 0.0)), 0.01)
        assertNull("nothing to move at the very top", extent.topFollowing(0.0..500.0, top = 0.0))
        assertNotNull(extent.topFollowing(0.0..20.0, top = 300.0))
    }

    @Test
    fun `any of it, or all of it`() {
        assertTrue(extent.isInView(240.0..260.0, top = 250.0))
        assertTrue(!extent.isWhole(240.0..260.0, top = 250.0))
        assertTrue(!extent.isInView(200.0..250.5, top = 250.0))
    }
}
