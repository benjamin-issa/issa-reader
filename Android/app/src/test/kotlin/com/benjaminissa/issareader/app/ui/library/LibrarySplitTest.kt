package com.benjaminissa.issareader.app.ui.library

import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.test.ExperimentalTestApi
import androidx.compose.ui.test.hasAnyAncestor
import androidx.compose.ui.test.hasTestTag
import androidx.compose.ui.test.hasText
import androidx.compose.ui.test.junit4.ComposeContentTestRule
import androidx.compose.ui.test.junit4.createComposeRule
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollToNode
import com.benjaminissa.issareader.app.model.AppModel
import com.benjaminissa.issareader.app.ui.fixture.AppDriver
import com.benjaminissa.issareader.app.ui.shell.FoldedDisplay
import com.benjaminissa.issareader.app.ui.shell.LocalAdaptiveSignals
import com.benjaminissa.issareader.core.model.Book
import com.benjaminissa.issareader.render.AdaptiveLayout
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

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
    private fun launchToShelf(): AppModel {
        val app = driver.launch(signedIn = true).app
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
