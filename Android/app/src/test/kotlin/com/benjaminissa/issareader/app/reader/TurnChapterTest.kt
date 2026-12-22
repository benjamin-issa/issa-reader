package com.benjaminissa.issareader.app.reader

import com.benjaminissa.issareader.app.AppSuite
import com.benjaminissa.issareader.app.ReaderOpening
import com.benjaminissa.issareader.app.TestEpub
import com.benjaminissa.issareader.app.close
import com.benjaminissa.issareader.app.mainTest
import com.benjaminissa.issareader.app.settle
import com.benjaminissa.issareader.app.testScope
import com.benjaminissa.issareader.core.sync.PositionOrigin
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.async
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * Going to the next chapter from anywhere in this one. The Android twin of
 * `TurnChapterTests` in `PageMoveTests.swift`.
 *
 * Nothing in the app asks for this yet; the scrolling page will. What it must
 * never do is arrive somewhere a turn off the chapter's edge would not, so
 * most of this compares the two on the same book.
 */
class TurnChapterTest : AppSuite() {
    private fun prose(name: String) =
        "<h1>$name</h1>" + "<p>The words of $name, set down at length so that the chapter runs across more than one page of the reader.</p>".repeat(40)

    private fun content(n: Int) = TestEpub.Chapter("ch$n", "Chapter $n", prose("chapter $n"))

    private fun empty(n: Int) = TestEpub.Chapter("ch$n", "Chapter $n", "<p> </p>")

    private fun broken(n: Int) = TestEpub.Chapter("ch$n", "Chapter $n", "<p>A <b>broken chapter</p>")

    private val openings = ArrayList<ReaderOpening>()

    private suspend fun open(scope: CoroutineScope, chapters: List<TestEpub.Chapter>): ReaderModel {
        val opening = ReaderOpening(TestEpub.data(chapters = chapters)).also { openings += it }
        val model = opening.model(scope)
        model.enqueuePosition = { _, _, _ -> true }
        model.open(PageSize(340.0, 560.0))
        assertEquals(ReaderModel.Phase.Ready, model.phase)
        model.keepsNeighbours = true
        model.setReaderVisible(true)
        return model
    }

    private fun run(body: suspend (CoroutineScope) -> Unit) = mainTest {
        val scope = testScope()
        try {
            body(scope)
        } finally {
            openings.forEach { it.tearDown() }
            scope.close()
        }
    }

    @Test
    fun `from the middle of a chapter it goes to the next, where a page turn would step one page`() = run { scope ->
        val model = open(scope, (0..2).map(::content))
        model.go(toChapter = 1)
        model.pageIndex = 2
        val before = checkNotNull(model.landing).serial

        assertTrue(model.turnChapter(forward = true))

        assertEquals(2, model.chapterIndex)
        assertEquals(0, model.pageIndex)
        assertEquals(PageMove.NEXT_CHAPTER, model.landing?.reason)
        assertEquals("one move is one landing", before + 1, model.landing?.serial)
    }

    @Test
    fun `back from the middle of a chapter it goes to the end of the one before`() = run { scope ->
        val model = open(scope, (0..2).map(::content))
        model.go(toChapter = 1)
        model.pageIndex = 2

        assertTrue(model.turnChapter(forward = false))

        assertEquals(0, model.chapterIndex)
        assertEquals(model.pageCount - 1, model.pageIndex)
        assertEquals(PageMove.PREVIOUS_CHAPTER, model.landing?.reason)
    }

    @Test
    fun `back in a spread it goes to the chapter's last two pages`() = run { scope ->
        val model = open(scope, (0..2).map(::content))
        model.pagesShown = 2
        model.go(toChapter = 1)
        model.pageIndex = 2

        assertTrue(model.turnChapter(forward = false))

        assertEquals(0, model.chapterIndex)
        assertEquals(model.pageCount - 2, model.pageIndex)
    }

    private class Shape(val name: String, val chapters: List<TestEpub.Chapter>, val start: Int, val forward: Boolean)

    private val shapes = listOf(
        Shape("content, empty, empty, content", listOf(content(0), empty(1), empty(2), content(3)), 0, true),
        Shape("content, broken, content", listOf(content(0), broken(1), content(2)), 0, true),
        Shape("content and nine empty", listOf(content(0)) + (1..9).map(::empty) + listOf(content(10)), 0, true),
        Shape("content and eight broken", listOf(content(0)) + (1..8).map(::broken) + listOf(content(9)), 0, true),
        Shape("back over broken and empty", listOf(content(0), empty(1), broken(2), content(3)), 3, false),
        Shape("the next chapter, plainly", listOf(content(0), content(1)), 0, true),
    )

    /** What a turn came to, and what it said over the page. */
    private fun arrival(model: ReaderModel) = Triple(model.chapterIndex, model.pageIndex, model.chapterNotice?.message)

    @Test
    fun `it lands where a turn off the chapter's edge does`() = run { scope ->
        for (shape in shapes) {
            val turned = open(scope, shape.chapters)
            turned.go(toChapter = shape.start)
            turned.pageIndex = if (shape.forward) turned.pageCount - 1 else 0
            if (shape.forward) turned.nextPage() else turned.previousPage()

            for (prepared in listOf(false, true)) {
                val model = open(scope, shape.chapters)
                model.go(toChapter = shape.start)
                // The edge the turn crosses, so that a prefetch has a reason
                // to run; otherwise the other one, which no page turn could
                // cross from here.
                model.pageIndex = if (prepared == shape.forward) model.pageCount - 1 else 0
                if (prepared) {
                    model.prefetchNeighbours()
                    model.neighbourSettled(shape.forward)
                }
                val from = model.pageIndex

                val moved = model.turnChapter(shape.forward)

                val name = "${shape.name}, prepared $prepared"
                assertEquals(name, turned.chapterIndex != shape.start, moved)
                if (moved) {
                    assertEquals(name, arrival(turned), arrival(model))
                } else {
                    assertEquals("$name: nowhere to go leaves the page", shape.start to from, model.chapterIndex to model.pageIndex)
                    assertEquals(name, turned.chapterNotice?.message, model.chapterNotice?.message)
                }
            }
        }
    }

    @Test
    fun `either end of the book is not a turn, and says nothing`() = run { scope ->
        val model = open(scope, (0..1).map(::content))
        model.pageIndex = 2
        val here = model.pageKey
        assertFalse(model.turnChapter(forward = false))
        assertEquals(here, model.pageKey)

        model.go(toChapter = 1)
        model.pageIndex = 2
        val there = model.pageKey
        assertFalse(model.turnChapter(forward = true))
        assertEquals(there, model.pageKey)
        assertNull(model.chapterNotice)
    }

    @Test
    fun `a chapter still being laid out is waited for`() = run { scope ->
        val model = open(scope, (0..2).map(::content))
        model.pageIndex = model.pageCount - 1
        val gate = CompletableDeferred<Unit>()
        model.whilePreparingNeighbour = { gate.await() }
        model.prefetchNeighbours()
        settle()
        assertEquals(ReaderModel.NeighbourState.Pending, model.neighbours[true]?.state)

        val turn = scope.async { model.turnChapter(forward = true) }
        settle()
        assertEquals("it turned before the chapter was ready", 0, model.chapterIndex)
        gate.complete(Unit)

        assertTrue(turn.await())
        assertEquals(1, model.chapterIndex)
        assertEquals(0, model.pageIndex)
    }

    @Test
    fun `a jump made during the wait is the one that stands`() = run { scope ->
        val model = open(scope, (0..3).map(::content))
        model.pageIndex = model.pageCount - 1
        val gate = CompletableDeferred<Unit>()
        model.whilePreparingNeighbour = { gate.await() }
        model.prefetchNeighbours()
        settle()
        val turn = scope.async { model.turnChapter(forward = true) }
        settle()

        model.go(toChapter = 3)
        gate.complete(Unit)

        assertFalse(turn.await())
        assertEquals(3, model.chapterIndex)
        assertEquals(PageMove.CONTENTS, model.landing?.reason)
    }

    @Test
    fun `it is saved as a place the reader chose`() = run { scope ->
        val model = open(scope, (0..2).map(::content))
        val origins = ArrayList<PositionOrigin>()
        model.enqueuePosition = { _, _, origin ->
            origins.add(origin)
            true
        }

        assertTrue(model.turnChapter(forward = true))
        model.cancelPendingSave()
        model.saveProgress()

        assertEquals(listOf(PositionOrigin.CHOSEN), origins)
    }
}
