package com.benjaminissa.issareader.app.ui.catalogs

import androidx.compose.runtime.saveable.SaverScope
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * The small stack of pages over the list: what a tap pushes and what Back
 * and a finished sign-in take away.
 */
class CatalogPagesTest {
    private val shelf = "https://catalog.example.org/opds/all"

    /**
     * A second tap lands while the first one's page slides in: the row, or
     * Search, pressed twice is one page, and one Back leaves it.
     */
    @Test
    fun `a page pushed twice is on the stack once`() {
        val pages = CatalogPages()
        val first = CatalogPage.Browser("c", shelf, "All Books")
        pages.push(first)
        pages.push(CatalogPage.Browser("c", shelf, "All Books"))
        assertEquals(listOf(first), pages.stack)

        // Another page, and the same one under it again, are pages of their own.
        val next = CatalogPage.Browser("c", "$shelf?page=2", "All Books")
        pages.push(next)
        pages.push(CatalogPage.Browser("c", shelf, "All Books"))
        assertEquals(3, pages.stack.size)
        pages.pop()
        pages.pop()
        assertEquals(listOf(first), pages.stack)
    }

    /**
     * "Add an OPDS catalog" tapped twice is one page: two, sharing what
     * their fields are kept under, could take the app down as one left.
     */
    @Test
    fun `Add a catalog tapped twice is one page`() {
        val pages = CatalogPages()
        pages.push(CatalogPage.AddCatalog())
        pages.push(CatalogPage.AddCatalog())
        assertEquals(1, pages.stack.size)
        assertTrue(pages.stack.single() is CatalogPage.AddCatalog)
    }

    /**
     * A sign-in that finishes after the reader has gone back closes the page
     * it was pressed on, if that is still on top, and nothing else: not the
     * catalog they opened since, and not a fresh "Add a catalog".
     */
    @Test
    fun `a sign-in that finishes closes its own page and no other`() {
        val pages = CatalogPages()
        val adding = CatalogPage.AddCatalog()
        pages.push(adding)
        pages.pop()
        val browsing = CatalogPage.Browser("c", shelf, "All Books")
        pages.push(browsing)
        pages.pop(adding)
        assertEquals(listOf(browsing), pages.stack)

        pages.pop()
        val again = CatalogPage.AddCatalog()
        pages.push(again)
        pages.pop(adding)
        assertEquals(listOf(again), pages.stack)

        pages.pop(again)
        assertTrue(pages.stack.isEmpty())
    }

    /** A rotation or a restart brings back a search's page as a search's, keys and all. */
    @Test
    fun `the stack comes back as it was saved`() {
        val pages = CatalogPages(
            listOf(
                CatalogPage.Browser("c", "https://catalog.example.org/opds", "Maple Street Library"),
                CatalogPage.Browser("c", "https://catalog.example.org/opds/search?q=time", "time", isSearch = true),
            ),
        )
        val scope = object : SaverScope {
            override fun canBeSaved(value: Any): Boolean = true
        }
        val saved = checkNotNull(with(CatalogPages.Saver) { scope.save(pages) })
        assertEquals(pages.stack, checkNotNull(CatalogPages.Saver.restore(saved)).stack)

        val adding = CatalogPages(listOf(CatalogPage.AddCatalog()))
        val savedAdd = checkNotNull(with(CatalogPages.Saver) { scope.save(adding) })
        assertEquals(adding.stack, checkNotNull(CatalogPages.Saver.restore(savedAdd)).stack)
    }
}
