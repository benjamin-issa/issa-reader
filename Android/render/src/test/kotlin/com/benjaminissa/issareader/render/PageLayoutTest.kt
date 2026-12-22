package com.benjaminissa.issareader.render

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/** The choice between pages and scrolling, and where the one column of a chapter that scrolls stands. */
class PageLayoutTest {
    @Test
    fun `a chapter is in pages unless scrolling was chosen, whatever was stored`() {
        assertEquals(PageLayout.PAGES, PageLayout.fromStored(null))
        assertEquals(PageLayout.PAGES, PageLayout.fromStored(""))
        assertEquals(PageLayout.PAGES, PageLayout.fromStored("spiral"))
        for (layout in PageLayout.entries) assertEquals(layout, PageLayout.fromStored(layout.rawValue))
        assertEquals(listOf("pages", "scroll"), PageLayout.entries.map { it.rawValue })
        assertEquals(listOf("Pages", "Scroll"), PageLayout.entries.map { it.title })
    }

    @Test
    fun `a phone's column is its page's, and a wide window's is set narrower and in the middle`() {
        val phone = ScrollColumn.resolve(ReaderLayout.STANDARD, width = 402.0, margin = 24.0, fontSize = 19.0)
        assertEquals(ScrollColumn(24.0, 354.0), phone)
        val tablet = ScrollColumn.resolve(ReaderLayout.STANDARD, width = 1280.0, margin = 24.0, fontSize = 19.0)
        assertEquals(684.0, tablet.width, 0.0)
        assertEquals("as much on either side", tablet.x, 1280 - tablet.x - tablet.width, 1.0)
        val large = ScrollColumn.resolve(ReaderLayout.STANDARD, width = 1280.0, margin = 24.0, fontSize = 30.0)
        assertTrue("larger type has a longer line", large.width > tablet.width)
    }

    @Test
    fun `open flat it lies across the fold, and bent like a book it keeps to the page after it`() {
        val spread = ReaderLayout.Spread(leftX = 24.0, rightX = 380.0, pageWidth = 300.0, divider = 352.0)
        val flat = ScrollColumn.resolve(ReaderLayout(spread, AdaptiveLayout.Pose.FLAT), width = 704.0, margin = 24.0, fontSize = 17.0)
        assertEquals(612.0, flat.width, 0.0)
        val book = ScrollColumn.resolve(ReaderLayout(spread, AdaptiveLayout.Pose.BOOK), width = 704.0, margin = 24.0, fontSize = 17.0)
        assertEquals(ScrollColumn(380.0, 300.0), book)
        assertTrue(book.x > spread.divider)
    }
}
