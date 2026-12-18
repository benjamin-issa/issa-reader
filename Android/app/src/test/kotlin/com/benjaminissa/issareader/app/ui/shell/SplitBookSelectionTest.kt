package com.benjaminissa.issareader.app.ui.shell

import com.benjaminissa.issareader.app.SharedFixtures
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * A foldable's book page, moving between the pane beside the shelf on the
 * inner display and the stack on the cover display (1.12.1). Ported from
 * `SplitBookSelectionTests.swift`, test for test.
 *
 * The stack is the Library tab's pages above its shelf, as the shell keeps
 * them; a page opened from the collapsed one is modelled the way the shell
 * sees it, as in Swift: the stack unchanged, and the page reporting that it
 * left view.
 */
class SplitBookSelectionTest {
    private val dracula = SharedFixtures.book("Dracula", uuid = "dracula")
    private val emma = SharedFixtures.book("Emma", uuid = "emma")

    private fun closed(): Pair<SplitBookSelection, MutableList<Any>> {
        val selection = SplitBookSelection()
        selection.book = dracula
        val path = mutableListOf<Any>()
        selection.close(path)
        return selection to path
    }

    @Test
    fun `closing moves the page to the stack, and opening moves it back`() {
        val (selection, path) = closed()
        assertNull(selection.book)
        assertEquals(1, path.size)

        selection.open(path)

        assertEquals(dracula.uuid, selection.book?.uuid)
        assertTrue(path.isEmpty())
    }

    @Test
    fun `closing with no book chosen pushes nothing, and opening restores nothing`() {
        val selection = SplitBookSelection()
        val path = mutableListOf<Any>()
        selection.close(path)
        assertTrue(path.isEmpty())
        selection.open(path)
        assertNull(selection.book)
    }

    /** A page in the shelf's column that the stack cannot be told about: pushing the book would take it off. */
    @Test
    fun `closing leaves the stack alone while a page stands over the shelf`() {
        val selection = SplitBookSelection()
        selection.book = dracula
        selection.shelfDisappeared()
        val path = mutableListOf<Any>()

        selection.close(path)

        assertTrue("that page goes if the stack changes", path.isEmpty())
        assertEquals("still chosen for the pane", dracula.uuid, selection.book?.uuid)

        selection.open(path)

        assertTrue(path.isEmpty())
        assertEquals(dracula.uuid, selection.book?.uuid)
    }

    @Test
    fun `closing moves the page to the stack again once the shelf is uncovered`() {
        val selection = SplitBookSelection()
        selection.book = emma
        selection.shelfDisappeared()
        selection.shelfAppeared()
        val path = mutableListOf<Any>()

        selection.close(path)

        assertEquals(1, path.size)
        assertNull(selection.book)
    }

    /** Swift's reported bug: the stack alone said the page was free, and opening took it out from under what was opened from it. */
    @Test
    fun `a page opened over the collapsed one holds the split`() {
        val (selection, path) = closed()
        assertFalse(selection.holdsSplit(path))

        selection.pageDisappeared(dracula)

        assertTrue(selection.holdsSplit(path))
    }

    @Test
    fun `coming back to the collapsed page lets the split go on`() {
        val (selection, path) = closed()
        selection.pageDisappeared(dracula)

        selection.pageAppeared(dracula)

        assertFalse(selection.holdsSplit(path))
        selection.open(path)
        assertEquals(dracula.uuid, selection.book?.uuid)
        assertTrue(path.isEmpty())
    }

    @Test
    fun `another book's page coming and going says nothing about the collapsed one`() {
        val (selection, path) = closed()

        selection.pageDisappeared(emma)
        assertFalse(selection.holdsSplit(path))

        selection.pageDisappeared(dracula)
        selection.pageAppeared(emma)
        assertTrue(selection.holdsSplit(path))
    }

    /** Going Back makes the page disappear too, and nothing is over it then. */
    @Test
    fun `Back from the collapsed page holds nothing, and leaves it gone`() {
        val (selection, path) = closed()
        path.removeAt(path.lastIndex)
        selection.pageDisappeared(dracula)

        assertFalse(selection.holdsSplit(path))
        selection.open(path)

        assertNull("the reader left this page", selection.book)
        assertTrue(path.isEmpty())
    }

    @Test
    fun `a stack replaced at the same depth holds nothing, and stays`() {
        val (selection, path) = closed()
        selection.pageDisappeared(dracula)
        path.clear()
        path.add(emma)
        val linked = path.toList()

        assertFalse(selection.holdsSplit(path))
        selection.open(path)

        assertEquals("the page the reader is on stays where it is", linked, path)
        assertNull("and the one they left does not come back", selection.book)
    }

    @Test
    fun `a later open has nothing left to restore`() {
        val (selection, path) = closed()
        path.removeAt(path.lastIndex)
        selection.open(path)

        selection.open(path)

        assertNull(selection.book)
    }

    // A book asked for from outside

    @Test
    fun `a link goes in the pane where there is one, and clears the stack`() {
        val selection = SplitBookSelection()
        selection.isSplit = true
        val path = mutableListOf<Any>(dracula)

        selection.show(emma, path)

        assertEquals(emma.uuid, selection.book?.uuid)
        assertTrue("not in the shelf's half of the display", path.isEmpty())
    }

    /** Left on the stack, it sat in the shelf's half of the display when the phone opened, beside an empty pane. */
    @Test
    fun `a link on the cover display goes in the pane when the phone opens`() {
        val (selection, path) = closed()

        selection.show(emma, path)
        assertEquals(1, path.size)
        assertNull(selection.book)

        selection.open(path)

        assertEquals(emma.uuid, selection.book?.uuid)
        assertTrue(path.isEmpty())
    }

    @Test
    fun `a link to the book already in the pane builds its page again`() {
        val selection = SplitBookSelection()
        selection.isSplit = true
        selection.book = dracula
        val path = mutableListOf<Any>()
        val before = selection.requests

        selection.show(dracula, path)

        assertNotEquals("or a request to read it is never taken up", before, selection.requests)
    }
}
