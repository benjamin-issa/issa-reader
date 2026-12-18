package com.benjaminissa.issareader.app.ui

import androidx.compose.ui.test.hasTestTag
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollToNode
import androidx.compose.ui.unit.dp
import com.benjaminissa.issareader.app.model.PlaybackSettings
import com.benjaminissa.issareader.app.reader.ReaderModel
import com.benjaminissa.issareader.app.ui.fixture.AppDriver
import com.benjaminissa.issareader.app.ui.fixture.Sweep
import com.benjaminissa.issareader.app.ui.reader.ReaderEnvironment
import com.benjaminissa.issareader.app.ui.reader.ReaderInsets
import com.benjaminissa.issareader.app.ui.reader.ReaderOpening
import com.benjaminissa.issareader.app.ui.reader.ReaderView
import com.benjaminissa.issareader.app.ui.reader.SEEN_COACH_KEY
import com.benjaminissa.issareader.app.ui.reader.SEEN_NARRATION_TIP_KEY
import com.benjaminissa.issareader.app.ui.reader.testFonts
import com.benjaminissa.issareader.app.ui.shell.FoldedDisplay
import com.benjaminissa.issareader.core.InMemoryKeyValueStore
import com.benjaminissa.issareader.ui.IssaTheme
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.runBlocking
import org.junit.Test
import org.robolectric.annotation.Config

/**
 * The sweep on a foldable's inner display, open flat with its hinge down the
 * middle (1.12.1): every screen the phones draw, at 707 dp, as a Galaxy Z
 * Fold's is, and the screens only a foldable has. Written to
 * `build/sweep/707/`, beside the phones' widths.
 */
@Config(qualifiers = "w707dp-h823dp-xxhdpi")
class SweepFold707ScreenshotTest : SweepScreenshotTest(Sweep.FOLD, fold = true) {
    /** The reader: two pages either side of the hinge, turning together. */
    @Test
    fun readerSpread() {
        val opening = showPrintedBook()
        try {
            driver.waitForNode(hasTestTag("reader.spread"))
            capture("readerSpread")
        } finally {
            opening.tearDown()
        }
    }

    /**
     * The Library with a book chosen: the shelf on one side of the hinge and
     * the book's page on the other.
     */
    @Test
    fun librarySplit() {
        val app = driver.launch(signedIn = true).app
        app.libraryMode = com.benjaminissa.issareader.app.model.AppModel.LibraryMode.ALL
        driver.tab("Library")
        driver.waitForNode(hasTestTag("split.detail"))
        val book = app.arrangedBooks[app.arrangedBooks.size / 2]
        compose.onNode(hasTestTag("grid.library")).performScrollToNode(hasTestTag("cell.book.${book.uuid}"))
        compose.onNode(hasTestTag("cell.book.${book.uuid}")).performClick()
        driver.waitForNode(androidx.compose.ui.test.hasText(book.title) and androidx.compose.ui.test.hasAnyAncestor(hasTestTag("split.detail")))
        capture("librarySplit")
    }

    /**
     * A narrated book with the fold across the window and partly folded, as
     * a foldable propped open like a laptop: the sentence being read above
     * the fold, the player in a row below it.
     */
    @Test
    fun readerTablePose() {
        val ids = (0 until 40).map { "s$it" }
        val body = ids.joinToString("") { id ->
            "<p><span id=\"$id\">Sentence ${id.drop(1)} of the chapter, long enough to take a line or two of the page.</span></p>"
        }
        val epub = com.benjaminissa.issareader.app.TestEpub.data(
            title = "A Read-Along",
            chapters = listOf(com.benjaminissa.issareader.app.TestEpub.Chapter("one", "Chapter One", body, narrated = ids)),
            audio = com.benjaminissa.issareader.app.SilentAudio.wav(60),
        )
        val opening = ReaderOpening(epub, narrated = true, title = "A Read-Along")
        val model = opening.model(deviceScope, Dispatchers.Main, scale = compose.density.density.toDouble())
        val defaults = InMemoryKeyValueStore().apply {
            putBoolean(SEEN_COACH_KEY, true)
            putBoolean(SEEN_NARRATION_TIP_KEY, true)
        }
        val settings = PlaybackSettings(InMemoryKeyValueStore())
        try {
            compose.setContent {
                IssaTheme(darkTheme = false) {
                    // The display turned and half open: its hinge across the middle, in force.
                    FoldedDisplay(halfOpened = true, across = true) {
                        ReaderView(
                            model, ReaderEnvironment(settings, testFonts, defaults, appScope = deviceScope),
                            onClose = {},
                            insets = ReaderInsets.Edges(AppDriver.STATUS_BAR, 24.dp),
                        )
                    }
                }
            }
            driver.waitFor { model.phase == ReaderModel.Phase.Ready && model.readalong != null }
            // A sentence part way into the chapter, lit and paused.
            val layout = checkNotNull(model.layout)
            val entries = checkNotNull(model.timeline).entries.filter { layout.fragmentRange(it.fragmentId) != null }
            val entry = entries[entries.size / 3]
            runBlocking { model.resumeNarration(entry, playing = false) }
            driver.waitForNode(hasTestTag("reader.tablePose"))
            capture("readerTablePose")
        } finally {
            opening.tearDown()
        }
    }
}
