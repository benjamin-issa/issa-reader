package com.benjaminissa.issareader.render

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

/**
 * Finding a link under a finger, on rectangles whose every number is known. The
 * laid-out half of `LinkLayoutTests.swift` is in `:render-android`'s
 * `ChapterLinkLayoutTest`.
 */
class LinkHitsTest {
    private fun link(ordinal: Int, location: Int, length: Int) =
        ChapterLink(TextRange(location, length), "#$ordinal", ordinal, isMarkedNote = false)

    private val first = link(0, 10, 2)
    private val middle = link(1, 40, 2)
    private val last = link(2, 90, 12)
    private val links = listOf(first, middle, last)

    /** The last one wraps, and ends in the middle of its second line. */
    private val rects = mapOf(
        first to listOf(PageRect(60.0, 0.0, 8.0, 20.0)),
        middle to listOf(PageRect(90.0, 0.0, 8.0, 20.0)),
        last to listOf(PageRect(280.0, 40.0, 40.0, 20.0), PageRect(0.0, 60.0, 50.0, 20.0)),
    )

    private fun hit(x: Double, y: Double, reach: Double) = LinkHits.link(x, y, reach, links) { rects.getValue(it) }

    @Test
    fun `a tap reaches the link that was tapped, the first, the middle one and the last`() {
        assertEquals(first, hit(64.0, 10.0, 0.0))
        assertEquals(middle, hit(94.0, 10.0, 0.0))
        assertEquals(last, hit(300.0, 50.0, 0.0))
        assertEquals("on its second line", last, hit(20.0, 70.0, 0.0))
        assertEquals(middle, hit(94.0, 10.0, 24.0))
    }

    @Test
    fun `between two links in reach the nearer one is meant`() {
        assertEquals(first, hit(78.0, 10.0, 48.0))
        assertEquals(middle, hit(80.0, 10.0, 48.0))
    }

    @Test
    fun `out of reach is no link, on any side`() {
        assertNull(hit(110.0, 10.0, 8.0))
        assertNull(hit(94.0, 29.0, 8.0))
        assertNull("the blank after a line-end link", hit(90.0, 70.0, 24.0))
        assertNull("the gap between its two lines' ends", hit(150.0, 60.0, 24.0))
        assertNull(hit(94.0, 10.0, -1.0))
    }

    @Test
    fun `a page lists the links with any of their words on it`() {
        fun page(location: Int, length: Int) = RenderedPage(0, 0.0, 100.0, 100.0, TextRange(location, length))
        assertEquals(listOf(first, middle), LinkHits.links(links, page(0, 90)))
        assertEquals("one that runs over the turn is on both", listOf(middle, last), LinkHits.links(links, page(41, 50)))
        assertEquals(listOf(last), LinkHits.links(links, page(91, 50)))
        assertEquals(emptyList<ChapterLink>(), LinkHits.links(links, page(42, 48)))
    }
}
