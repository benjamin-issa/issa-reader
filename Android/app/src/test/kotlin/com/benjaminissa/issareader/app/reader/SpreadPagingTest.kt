package com.benjaminissa.issareader.app.reader

import com.benjaminissa.issareader.app.Answer
import com.benjaminissa.issareader.app.AppSuite
import com.benjaminissa.issareader.app.ReaderOpening
import com.benjaminissa.issareader.app.SharedFixtures
import com.benjaminissa.issareader.app.SilentAudio
import com.benjaminissa.issareader.app.StubServer
import com.benjaminissa.issareader.app.TestEpub
import com.benjaminissa.issareader.app.close
import com.benjaminissa.issareader.app.mainTest
import com.benjaminissa.issareader.app.temporaryDirectory
import com.benjaminissa.issareader.app.testScope
import com.benjaminissa.issareader.app.testServices
import com.benjaminissa.issareader.app.waitUntil
import com.benjaminissa.issareader.core.model.ReadiumLocator
import com.benjaminissa.issareader.epub.SmilParser
import com.benjaminissa.issareader.playback.AudioExtraction
import com.benjaminissa.issareader.render.ReaderStyle
import kotlinx.coroutines.CoroutineScope
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

/**
 * Two pages side by side: a foldable's inner display held like a book
 * (1.12.1). Ported from `SpreadPagingTests.swift`, iPhone Duo's suite.
 *
 * The left page is the position, as the one page is everywhere else, so a
 * spread moves the reader exactly as far as the pages it shows and saves what
 * one page would. With one page shown every path here is 1.12.0's.
 *
 * Four of the Swift suite's cases are one page only, and were ported to
 * `ReflowPlaceTest` in 1.10.0 (the anchor at a chapter's end, a reload not
 * inheriting the held place, a same-numbered layout redrawing the page, and
 * Ask numbering a sentence across a break), and a fifth to
 * `BookPagesReaderTest` (the progress toggle not relaying out); they are not
 * repeated here.
 */
class SpreadPagingTest : AppSuite() {
    private val pageSize = PageSize(320.0, 300.0)
    private val href = TestEpub.href(TestEpub.Chapter("one", "", ""))

    private val cleanups = ArrayList<() -> Unit>()

    @After
    fun tearDown() = cleanups.forEach { it() }

    private fun run(body: suspend (CoroutineScope) -> Unit) = mainTest {
        val scope = testScope()
        try {
            body(scope)
        } finally {
            scope.close()
        }
    }

    private fun paragraphs(prefix: String, narrated: Boolean, sentenceLength: Int = 1): String =
        (0 until 40).joinToString("") { index ->
            val sentence = "Sentence $index of the $prefix chapter, long enough to take a line or two of the page. "
            val text = sentence.repeat(sentenceLength)
            if (narrated) "<p><span id=\"$prefix$index\">$text</span></p>" else "<p>$text</p>"
        }

    /**
     * Forty narrated sentences, one to a paragraph, then a plain chapter of
     * the same length: several pages each at this size. As Swift's, laid out
     * with [pagesShown] set first, as the view sets it.
     */
    private suspend fun opened(scope: CoroutineScope, pagesShown: Int, sentenceLength: Int = 1): ReaderModel {
        val server = StubServer { Answer(404) }
        val directory = temporaryDirectory("issa-spread")
        cleanups += {
            directory.deleteRecursively()
            server.close()
        }
        val model = ReaderModel(SharedFixtures.book("Spread", uuid = "spread-paging-uuid"), server.session(), testServices(scope))
        model.enqueuePosition = { _, _, _ -> true }
        model.epubPackage = TestEpub.epubPackage(
            chapters = listOf(
                TestEpub.Chapter("one", "One", paragraphs("a", narrated = true, sentenceLength), narrated = (0 until 40).map { "a$it" }),
                TestEpub.Chapter("two", "Two", paragraphs("b", narrated = false, sentenceLength)),
            ),
            audio = SilentAudio.wav(40),
        )
        val epubPackage = checkNotNull(model.epubPackage)
        val timeline = SmilParser.timeline(epubPackage)
        model.pagesShown = pagesShown
        model.resize(pageSize)
        model.go(toChapter = 0)
        model.attachNarration(timeline, AudioExtraction.extractAudio(epubPackage, timeline, "spread-paging", directory))
        val readalong = checkNotNull(model.readalong)
        readalong.player.onTimeUpdate = null
        readalong.player.onFinishedFile = null
        cleanups += { model.readalong?.player?.pause() }
        return model
    }

    /**
     * What closing a foldable does to the page: a run of layouts in under a
     * second, none of them the reader's, while the window, the insets and the
     * pages shown arrive one at a time. Ending where it began, so that the
     * place can be asked for exactly. Swift's numbers.
     */
    private val settling = listOf(
        PageSize(640.0, 300.0) to 1,
        PageSize(250.0, 310.0) to 1,
        PageSize(300.0, 290.0) to 1,
        PageSize(660.0, 280.0) to 1,
        PageSize(660.0, 240.0) to 1,
        PageSize(280.0, 260.0) to 2,
        pageSize to 2,
    )

    private suspend fun settle(model: ReaderModel) {
        for ((size, shown) in settling) {
            model.pagesShown = shown
            model.resize(size)
        }
    }

    /** The first of the narrated chapter's sentences to start on [page]. */
    private fun sentence(model: ReaderModel, page: Int): String? {
        val layout = checkNotNull(model.layout)
        return (0 until 40).map { "a$it" }.firstOrNull { layout.pageContainingFragment(it)?.index == page }
    }

    @Test
    fun `a page size settling through several layouts keeps the place`() = run { scope ->
        val model = opened(scope, pagesShown = 2)
        assertTrue("the chapter has to run to several spreads", model.pageCount >= 5)
        model.nextPage()
        model.nextPage()
        val page = checkNotNull(model.currentPage)

        settle(model)

        assertEquals(page.index, model.pageIndex)
        assertEquals(page.characterRange.location, model.currentPage?.characterRange?.location)
    }

    @Test
    fun `a turn after a layout settled is the place the next one keeps`() = run { scope ->
        val model = opened(scope, pagesShown = 2)
        assertTrue("the chapter has to run to several spreads", model.pageCount >= 5)
        model.nextPage()
        settle(model)
        model.nextPage()
        val page = checkNotNull(model.currentPage)

        settle(model)

        assertEquals(page.index, model.pageIndex)
    }

    @Test
    fun `another chapter does not inherit the place held in the last one`() = run { scope ->
        val model = opened(scope, pagesShown = 2)
        model.nextPage()
        settle(model)
        model.go(toChapter = 1)
        assertEquals(0, model.pageIndex)

        settle(model)

        assertEquals(0, model.pageIndex)
        assertEquals(1, model.chapterIndex)
    }

    /**
     * The page drawn after a layout that kept the page number was the one
     * from before it, short of its last lines on the spread. No accessibility
     * query can see a canvas, so this asks what Compose asks: is each page's
     * snapshot equal to the last. One page is `ReflowPlaceTest`'s.
     */
    @Test
    fun `a layout that keeps the page number still redraws both pages of a spread`() = run { scope ->
        val model = opened(scope, pagesShown = 2)
        assertEquals(0, model.pageIndex)
        val left = checkNotNull(model.currentSnapshot())
        val right = checkNotNull(model.facingSnapshot())

        model.resize(PageSize(pageSize.width, pageSize.height - 20))

        assertEquals("the page number has to be what stayed the same", 0, model.pageIndex)
        assertNotEquals(left.revision, model.currentSnapshot()?.revision)
        assertNotEquals(right.revision, model.facingSnapshot()?.revision)
    }

    /**
     * With no voice to bound it, Ask stops at the end of what is on screen.
     * It stopped at the left page, so the right page's text was out of every
     * answer on a spread, however long the reader had been looking at it.
     */
    @Test
    fun `Ask reads as far as the right page of a spread`() = run { scope ->
        val model = opened(scope, pagesShown = 2)
        val layout = checkNotNull(model.layout)
        val left = checkNotNull(model.currentPage)
        val right = checkNotNull(model.facingPage)

        val boundary = checkNotNull(model.readingBoundary())

        assertEquals(layout.paintedCharacterRange(right).end, boundary.charOffset)
        assertTrue(boundary.charOffset > layout.paintedCharacterRange(left).end)
        assertEquals(2, boundary.pageNumber)
        assertEquals("a selection may reach as far", layout.paintedCharacterRange(right).end, model.visiblePageEnd())
    }

    /** The footer names the page the boundary is on, and with the voice on the right page of a spread that is not the left one. */
    @Test
    fun `Ask numbers the voice's page on a spread`() = run { scope ->
        val model = opened(scope, pagesShown = 2)
        val readalong = checkNotNull(model.readalong)
        val right = checkNotNull(model.facingPage)
        val onRight = checkNotNull(sentence(model, right.index))
        readalong.seekToFragment(onRight, href)
        readalong.player.play()

        val boundary = checkNotNull(model.readingBoundary())

        assertEquals(ReadingBoundary.Kind.NARRATED_SENTENCE, boundary.kind)
        assertEquals(right.index + 1, boundary.pageNumber)
        readalong.player.pause()
    }

    @Test
    fun `Ask stops at the end of a single page when one is shown`() = run { scope ->
        val model = opened(scope, pagesShown = 1)
        val layout = checkNotNull(model.layout)
        val page = checkNotNull(model.currentPage)

        val boundary = checkNotNull(model.readingBoundary())

        assertEquals(layout.paintedCharacterRange(page).end, boundary.charOffset)
        assertEquals(1, boundary.pageNumber)
    }

    @Test
    fun `a spread turns two pages, and back two`() = run { scope ->
        val model = opened(scope, pagesShown = 2)
        assertTrue("the chapter has to run to several spreads", model.pageCount >= 5)
        assertEquals(1, model.facingPage?.index)

        model.nextPage()
        assertEquals(2, model.pageIndex)
        assertEquals(3, model.facingPage?.index)
        model.previousPage()
        assertEquals(0, model.pageIndex)
        assertEquals(0, model.chapterIndex)
    }

    @Test
    fun `one page shown turns one page, as it always has`() = run { scope ->
        val model = opened(scope, pagesShown = 1)
        assertNull(model.facingPage)
        model.nextPage()
        assertEquals(1, model.pageIndex)
        model.previousPage()
        assertEquals(0, model.pageIndex)
        assertFalse(model.progressText.contains("–"))
    }

    @Test
    fun `the last spread of a chapter turns into the next, and back onto that spread`() = run { scope ->
        val model = opened(scope, pagesShown = 2)
        val count = model.pageCount
        while (model.chapterIndex == 0) model.nextPage()
        assertEquals(1, model.chapterIndex)
        assertEquals(0, model.pageIndex)

        model.previousPage()
        assertEquals(0, model.chapterIndex)
        assertEquals("back onto the chapter's last two pages", maxOf(count - 2, 0), model.pageIndex)
        assertEquals(count - 1, model.facingPage?.index)
    }

    @Test
    fun `the footer counts both pages, and the left alone where it stands alone`() = run { scope ->
        val model = opened(scope, pagesShown = 2)
        model.style = model.style.copy(progressDisplay = ReaderStyle.ProgressDisplay.CHAPTER_PAGE)
        val count = model.pageCount
        assertEquals("1–2 / $count", model.progressText)
        assertTrue(model.spokenPagePosition, model.spokenPagePosition.startsWith("Pages 1 and 2 of $count"))
        model.pageIndex = count - 1
        assertNull(model.facingPage)
        assertEquals("$count / $count", model.progressText)
        assertTrue(model.spokenPagePosition, model.spokenPagePosition.startsWith("Page $count of $count"))
    }

    @Test
    fun `a spread saves the left page, as one page would`() = run { scope ->
        val saved = HashMap<Int, ReadiumLocator>()
        for (shown in listOf(1, 2)) {
            val model = opened(scope, pagesShown = shown)
            model.enqueuePosition = { locator, _, _ ->
                saved[shown] = locator
                true
            }
            model.pageIndex = 2
            model.cancelPendingSave()
            model.saveProgress()
            model.readalong?.player?.pause()
        }
        val one = checkNotNull(saved[1])
        val two = checkNotNull(saved[2])
        assertEquals(one.href, two.href)
        assertEquals(one.locations?.charOffset, two.locations?.charOffset)
        assertEquals(one.locations?.fragments, two.locations?.fragments)
    }

    @Test
    fun `narration on the right page leaves the spread, and past it the voice's page becomes the left`() = run { scope ->
        val model = opened(scope, pagesShown = 2)
        val readalong = checkNotNull(model.readalong)

        val onRight = checkNotNull(sentence(model, 1))
        readalong.seekToFragment(onRight, href)
        assertEquals("the spread turned for a sentence already on screen", 0, model.pageIndex)

        val beyond = checkNotNull(sentence(model, 3))
        readalong.seekToFragment(beyond, href)
        assertEquals("the voice's page did not come to the left", 3, model.pageIndex)
        readalong.player.pause()
    }

    @Test
    fun `a selection made on the right page is that page's text`() = run { scope ->
        val model = opened(scope, pagesShown = 2)
        val facing = checkNotNull(model.facingPage)
        model.beginSelection(40.0, 12.0, facing = true)
        val selection = checkNotNull(model.selection)
        assertTrue(selection.intersection(facing.characterRange).length > 0)
        assertEquals(0, model.currentPage?.let { selection.intersection(it.characterRange).length })
        // And it is still the reader's on screen, so a turn's tidy-up keeps it.
        model.clearSelectionIfStale()
        assertNotNull(model.selection)
    }

    // Android's own

    /** TalkBack's label for the page is both pages' words, left then right, as VoiceOver's is. */
    @Test
    fun `TalkBack reads both pages of a spread`() = run { scope ->
        val model = opened(scope, pagesShown = 2)
        val layout = checkNotNull(model.layout)
        val left = layout.spokenText(checkNotNull(model.currentPage))
        val right = layout.spokenText(checkNotNull(model.facingPage))
        assertEquals("$left\n\n$right", model.currentPageText)
        assertEquals(model.currentPageText, model.spokenPageText)
        // One page, its words alone.
        model.pagesShown = 1
        assertEquals(left, model.currentPageText)
    }

    /** A spread is one screen, so Book page counts from its left page's start to what its right page paints. */
    @Test
    fun `the book's page on a spread runs to the end of the right page`() = run { scope ->
        val opening = ReaderOpening(
            TestEpub.data(
                chapters = listOf(
                    TestEpub.Chapter("one", "One", paragraphs("a", narrated = false)),
                    TestEpub.Chapter("two", "Two", paragraphs("b", narrated = false)),
                ),
            ),
        )
        cleanups += { opening.tearDown() }
        val model = opening.model(scope, style = ReaderStyle(progressDisplay = ReaderStyle.ProgressDisplay.BOOK_PAGE))
        model.enqueuePosition = { _, _, _ -> true }
        model.pagesShown = 2
        model.open(pageSize)
        assertEquals(ReaderModel.Phase.Ready, model.phase)
        assertTrue("the book's pages are built", waitUntil { model.bookPages != null })
        val spread = checkNotNull(model.currentBookPage)
        model.pagesShown = 1
        val single = checkNotNull(model.currentBookPage)
        // The same first page either way, so the label leads the same.
        assertEquals(single.label, spread.label)
        model.pagesShown = 2
        model.nextPage()
        assertEquals(2, model.pageIndex)
        assertNotNull(model.currentBookPage)
    }

    /**
     * The voice already on the right page: putting the page on it leaves the
     * spread where it is, and the play button plays on rather than starting
     * again at the left page's first sentence.
     */
    @Test
    fun `the voice already on the right page leaves the spread where it is`() = run { scope ->
        val model = opened(scope, pagesShown = 2)
        val readalong = checkNotNull(model.readalong)
        val timeline = checkNotNull(model.timeline)
        val onRight = checkNotNull(sentence(model, 1))
        val entry = checkNotNull(timeline.exactEntryForFragment(onRight, href))

        assertTrue(model.resumeNarration(entry, playing = false))
        assertEquals("the spread turned for a voice already on screen", 0, model.pageIndex)

        model.playFromVisiblePage()
        assertEquals("the play button went back to the left page", onRight, readalong.activeEntry?.fragmentId)
        assertEquals(0, model.pageIndex)
        readalong.player.pause()
    }
}
