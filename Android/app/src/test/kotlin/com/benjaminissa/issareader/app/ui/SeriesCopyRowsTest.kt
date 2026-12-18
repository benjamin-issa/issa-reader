package com.benjaminissa.issareader.app.ui

import androidx.activity.ComponentActivity
import androidx.compose.ui.test.hasTestTag
import androidx.compose.ui.test.hasText
import androidx.compose.ui.test.junit4.createAndroidComposeRule
import androidx.compose.ui.test.performClick
import com.benjaminissa.issareader.app.model.AppModel
import com.benjaminissa.issareader.app.ui.fixture.AppDriver
import com.benjaminissa.issareader.app.ui.settings.SERIES_COPIES_HEADER
import com.benjaminissa.issareader.core.download.BookContentService
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

/**
 * The hidden copies for Ask across a series on Downloads & storage (1.12.1):
 * listed under their own heading and nowhere a reader reads from, and each
 * row's Remove removes that row's book. Pressed on the middle row and on the
 * last, and asserted by identity, as `PerRowMenuTest` does for the rows above
 * them (the rules file, "Tests that act on one item of many").
 *
 * The fixture library over the whole app, with three of its downloaded
 * ebooks made hidden copies: Dracula, Frankenstein and The Ballad of
 * Songbirds and Snakes, each 40 MB, so they are listed by title.
 */
@RunWith(RobolectricTestRunner::class)
@GraphicsMode(GraphicsMode.Mode.NATIVE)
@Config(qualifiers = "w402dp-h3200dp-xxhdpi")
class SeriesCopyRowsTest {
    @get:Rule val compose = createAndroidComposeRule<ComponentActivity>()

    @get:Rule val temp = TemporaryFolder()

    private val driver by lazy { AppDriver(compose, temp.root, "build/sweep/series-copies-timed-out.png") }

    private val dracula = "44444444-4444-4444-8444-444444444444"
    private val frankenstein = "22222222-2222-4222-8222-222222222222"
    private val songbirds = "66666666-6666-4666-8666-666666666666"

    /** In the order the section lists them: the same size, so by title. */
    private val hidden = listOf(dracula, frankenstein, songbirds)

    private fun rowTag(uuid: String) = "downloads.seriesCopy.$uuid"

    private fun shown(uuid: String) = driver.exists(hasTestTag(rowTag(uuid)))

    /** The app on the Downloads screen, the three ebooks hidden copies. */
    private fun downloadsScreen(): AppModel {
        val app = driver.launch(signedIn = true).app
        for (uuid in hidden) assertTrue(BookContentService.markSeriesHidden(uuid))
        app.refreshDownloadedSet()
        driver.settle()
        compose.onNode(hasText("Manage")).performClick()
        driver.waitFor { hidden.all(::shown) }
        driver.settle()
        return app
    }

    private fun removeRow(pick: (Int) -> Int) {
        val app = downloadsScreen()
        assertTrue(driver.exists(hasText(SERIES_COPIES_HEADER)))
        // Listed by title, top to bottom.
        val tops = hidden.map { compose.onNode(hasTestTag(rowTag(it)), useUnmergedTree = true).fetchSemanticsNode().boundsInRoot.top }
        assertEquals("listed by title", tops.sorted(), tops)
        // Not in the shelf's downloaded set, so no row of the Reading tab or the library offers them.
        for (uuid in hidden) assertFalse(uuid in app.downloadedUuids)

        val index = pick(hidden.size)
        val expected = hidden[index]
        assertNotEquals("the row pressed is not the first", hidden.first(), expected)
        compose.onNode(hasTestTag("${rowTag(expected)}.remove"), useUnmergedTree = true).performClick()
        driver.waitFor { app.pendingRemoval != null }
        assertEquals("row $index's Remove removed that row's book", expected, app.pendingRemoval?.bookUuid)
        assertEquals(BookContentService.Format.EBOOK, app.pendingRemoval?.format)
        assertTrue("as a hidden copy, which is remembered", app.pendingRemoval?.seriesCopy == true)
        // That row goes, and only that row.
        driver.waitFor { !shown(expected) }
        for (uuid in hidden - expected) assertTrue("$uuid's row stays", shown(uuid))

        // Carried out when the window closes: that book's copy is gone, file
        // and marker. (The others go too, at the same moment, by the clean-up
        // at commit: here no downloaded book a reader can see needs them,
        // which is `SeriesEbooksTest`'s to hold.)
        app.commitPendingRemoval()
        val directory = BookContentService.defaultDirectory()
        assertFalse(BookContentService.localUrl(directory, expected, BookContentService.Format.EBOOK).exists())
        assertFalse(BookContentService.isSeriesHidden(expected))
    }

    @Test
    fun `the middle hidden copy's Remove removes its own book`() = removeRow { it / 2 }

    @Test
    fun `the last hidden copy's Remove removes its own book`() = removeRow { it - 1 }
}
