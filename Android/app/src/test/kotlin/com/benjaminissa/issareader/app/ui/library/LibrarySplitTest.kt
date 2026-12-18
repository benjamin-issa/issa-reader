package com.benjaminissa.issareader.app.ui.library

import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.toPixelMap
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.semantics.getOrNull
import androidx.compose.ui.test.ExperimentalTestApi
import androidx.compose.ui.test.SemanticsMatcher
import androidx.compose.ui.test.captureToImage
import androidx.compose.ui.test.hasAnyAncestor
import androidx.compose.ui.test.hasTestTag
import androidx.compose.ui.test.hasText
import androidx.compose.ui.test.junit4.ComposeContentTestRule
import androidx.compose.ui.test.junit4.createComposeRule
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollToNode
import androidx.compose.ui.unit.dp
import com.benjaminissa.issareader.app.model.AppModel
import com.benjaminissa.issareader.app.ui.book.SPLIT_SELECTION_RING_TAG
import com.benjaminissa.issareader.app.ui.fixture.AppDriver
import com.benjaminissa.issareader.app.ui.shell.FoldedDisplay
import com.benjaminissa.issareader.app.ui.shell.LocalAdaptiveSignals
import com.benjaminissa.issareader.core.model.Book
import com.benjaminissa.issareader.render.AdaptiveLayout
import com.benjaminissa.issareader.ui.IssaColors
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode
import kotlin.math.abs

/**
 * The Library on a foldable's inner display held like a book (1.12.1): the
 * shelf on one side of the hinge and the chosen book's page on the other,
 * and the page moving to the stack and back as the phone closes and opens.
 * The app whole, against the fixture library, on a Galaxy Z Fold 6's 707 by
 * 823; closing it is the hinge going away, as the cover display reports none.
 */
@RunWith(RobolectricTestRunner::class)
@GraphicsMode(GraphicsMode.Mode.NATIVE)
@Config(qualifiers = "w707dp-h823dp-xxhdpi")
class LibrarySplitTest {
    private var open by mutableStateOf(true)

    @get:Rule val compose: ComposeContentTestRule = Folding(createComposeRule()) { open }

    @get:Rule val temp = TemporaryFolder()

    private val driver by lazy { AppDriver(compose, temp.root, "build/sweep/split-timed-out.png") }

    private fun showing(tag: String): Boolean = driver.exists(hasTestTag(tag))

    private fun inPane(title: String) = hasText(title) and hasAnyAncestor(hasTestTag("split.detail"))

    /** Signed in, on the Library tab's flat shelf, where every book has one cover. */
    private fun launchToShelf(eink: Boolean = false): AppModel {
        val app = driver.launch(signedIn = true, eink = eink).app
        app.libraryMode = AppModel.LibraryMode.ALL
        driver.tab("Library")
        driver.waitForNode(hasTestTag("content.library"))
        return app
    }

    /** The book's own cell on the shelf, scrolled to: in half the display the last row is below the fold of the screen. */
    private fun tapCover(book: Book) {
        val cell = hasTestTag("cell.book.${book.uuid}")
        compose.onNodeWithTag("grid.library").performScrollToNode(cell)
        compose.onNode(cell).performClick()
        driver.settle()
    }

    /** By identity, on a middle book and the last: a cover that always opened the first would fail. */
    @Test
    fun `the chosen book stands beside the shelf, the middle one and the last`() {
        val app = launchToShelf()
        assertTrue(showing("split.detail"))
        assertTrue("the pane waits for a book", driver.exists(hasText("Choose a Book")))
        val books = app.arrangedBooks
        for (book in listOf(books[books.size / 2], books.last())) {
            tapCover(book)
            driver.waitForNode(inPane(book.title))
            assertTrue("${book.title}: the shelf stayed beside it", showing("screen.library"))
            assertFalse(driver.exists(hasText("Choose a Book")))
        }
    }

    /** Every book cell on the shelf that is composed now: the shelf's, not the pane's. */
    private val bookCell = SemanticsMatcher("a book's cell") {
        it.config.getOrNull(SemanticsProperties.TestTag)?.startsWith("cell.book.") == true
    } and hasAnyAncestor(hasTestTag("grid.library"))

    private fun cellTags(): List<String> =
        compose.onAllNodes(bookCell, useUnmergedTree = true).fetchSemanticsNodes().map { it.config[SemanticsProperties.TestTag] }

    /**
     * How much of a cover's edge is drawn in [colour], 2 dp in: inside the
     * ring's 3 and past the hairline every cover has. Along the middle half
     * of its top edge and down its left, clear of the marks in its corners.
     * The fixture's covers are the letter tiles, a pale tint (paper, in E-Ink
     * mode), which no ring colour is near.
     *
     * Null for a cell whose top the grid has scrolled out of sight: what is
     * left of it to capture starts lower down, in the title's ink.
     */
    private fun ringShare(cellTag: String, colour: Color): Double? {
        val cell = compose.onNode(hasTestTag(cellTag) and hasAnyAncestor(hasTestTag("grid.library")), useUnmergedTree = true)
        val node = cell.fetchSemanticsNode()
        if (node.boundsInRoot.top > node.positionInRoot.y + 0.5f) return null
        val pixels = cell.captureToImage().toPixelMap()
        val inset = with(compose.density) { 2.dp.roundToPx() }
        val width = pixels.width
        if (width <= inset || pixels.height <= width / 4) return null
        val top = (width / 4 until width * 3 / 4).map { pixels[it, inset] }
        val left = (width / 4 until minOf(width, pixels.height)).map { pixels[inset, it] }
        val samples = top + left
        return samples.count { near(it, colour) }.toDouble() / samples.size
    }

    private fun near(a: Color, b: Color): Boolean =
        abs(a.red - b.red) < 0.08f && abs(a.green - b.green) < 0.08f && abs(a.blue - b.blue) < 0.08f

    /** The one ringed cover is [book]'s, by its cell, and it is drawn; no other cover composed now is. */
    private fun assertRingOnlyOn(book: Book, colour: Color) {
        val ringed = compose.onAllNodes(hasTestTag(SPLIT_SELECTION_RING_TAG), useUnmergedTree = true).fetchSemanticsNodes()
        assertEquals("${book.title}: one cover ringed", 1, ringed.size)
        assertTrue(
            "${book.title}: the ring is on another book's cover",
            driver.exists(hasTestTag(SPLIT_SELECTION_RING_TAG) and hasAnyAncestor(hasTestTag("cell.book.${book.uuid}"))),
        )
        val chosen = "cell.book.${book.uuid}"
        val share = ringShare(chosen, colour)
        assertTrue("${book.title}: the ring is not drawn ($share)", share != null && share > 0.9)
        val others = (cellTags() - chosen).mapNotNull { other -> ringShare(other, colour)?.let { other to it } }
        assertTrue("no other cover is on screen to compare", others.isNotEmpty())
        for ((other, otherShare) in others) assertTrue("$other: drawn with a ring ($otherShare)", otherShare < 0.1)
    }

    /**
     * The iPhone Duo's `MacSelectionRing`: the cover of the book in the pane
     * carries a ring, by identity on a middle book and then the last, and
     * the ring leaves the cover chosen before.
     */
    @Test
    fun `the chosen book's cover carries the ring, the middle one and then the last, and no other cover does`() {
        val app = launchToShelf()
        assertFalse("no ring before a book is chosen", driver.exists(hasTestTag(SPLIT_SELECTION_RING_TAG)))
        val books = app.arrangedBooks
        val middle = books[books.size / 2]
        val last = books.last()
        val tangerine = IssaColors.Light.tangerine
        for (book in listOf(middle, last)) {
            tapCover(book)
            driver.waitForNode(inPane(book.title))
            assertRingOnlyOn(book, tangerine)
        }
        // Back to the middle book's cover, which lost its ring to the last.
        compose.onNodeWithTag("grid.library").performScrollToNode(hasTestTag("cell.book.${middle.uuid}"))
        driver.settle()
        val share = ringShare("cell.book.${middle.uuid}", tangerine)
        assertTrue("the middle cover still ringed ($share)", share != null && share < 0.1)
    }

    @Test
    fun `in E-Ink mode the ring is an ink outline, not a colour`() {
        val app = launchToShelf(eink = true)
        val book = app.arrangedBooks.last()
        tapCover(book)
        driver.waitForNode(inPane(book.title))
        assertRingOnlyOn(book, IssaColors.EInk.ink)
    }

    @Test
    fun `closing the phone puts the chosen book's page on the stack, and opening puts it back beside the shelf`() {
        val app = launchToShelf()
        val book = app.arrangedBooks.last()
        tapCover(book)
        driver.waitForNode(inPane(book.title))

        open = false
        driver.settle()
        driver.waitForNode(hasText(book.title) and hasAnyAncestor(hasTestTag("screen.bookDetail")))
        assertFalse("no pane on the cover display", showing("split.detail"))
        assertFalse("the page is over the shelf", showing("screen.library"))

        open = true
        driver.settle()
        driver.waitForNode(inPane(book.title))
        assertTrue("the shelf is back beside it", showing("screen.library"))
    }

    @Test
    fun `with no hinge a cover pushes the book's page, as it always has`() {
        open = false
        val app = launchToShelf()
        assertFalse(showing("split.detail"))
        val book = app.arrangedBooks[app.arrangedBooks.size / 2]
        tapCover(book)
        driver.waitForNode(hasText(book.title) and hasAnyAncestor(hasTestTag("screen.bookDetail")))
        assertFalse(showing("screen.library"))
    }

    /** The test's rule, its compositions on a foldable display that is open while [open] says so. */
    @OptIn(ExperimentalTestApi::class)
    private class Folding(private val rule: ComposeContentTestRule, private val open: () -> Boolean) : ComposeContentTestRule by rule {
        override fun setContent(composable: @Composable () -> Unit) = rule.setContent {
            BoxWithConstraints(Modifier.fillMaxSize(), propagateMinConstraints = true) {
                val window = AdaptiveLayout.Size(maxWidth.value.toDouble(), maxHeight.value.toDouble())
                val signals = if (open()) FoldedDisplay.signals(window) else AdaptiveLayout.Signals.of(window)
                CompositionLocalProvider(LocalAdaptiveSignals provides signals) { composable() }
            }
        }
    }
}
