package com.benjaminissa.issareader.app.ui.history

import androidx.activity.ComponentActivity
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.semantics.getOrNull
import androidx.compose.ui.test.hasContentDescription
import androidx.compose.ui.test.hasTestTag
import androidx.compose.ui.test.junit4.createAndroidComposeRule
import androidx.compose.ui.test.onAllNodesWithTag
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onRoot
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollTo
import androidx.compose.ui.test.performScrollToNode
import com.benjaminissa.issareader.app.reader.ReaderModel
import com.benjaminissa.issareader.app.reader.ThreeNarratedChapters
import com.benjaminissa.issareader.app.ui.fixture.AppDriver
import com.benjaminissa.issareader.app.ui.fixture.FixtureLibrary
import com.benjaminissa.issareader.app.ui.reader.SEEN_COACH_KEY
import com.benjaminissa.issareader.app.ui.reader.SEEN_NARRATION_TIP_KEY
import com.benjaminissa.issareader.core.download.BookContentService
import com.benjaminissa.issareader.core.sync.HistoryEvent
import com.benjaminissa.issareader.core.sync.HistoryMode
import com.benjaminissa.issareader.core.sync.HistorySource
import com.benjaminissa.issareader.core.sync.ProgressService
import com.benjaminissa.issareader.playback.SleepTimer
import com.github.takahirom.roborazzi.captureRoboImage
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

/**
 * Sync history from the reader's own seat, the whole app under it: found in
 * the menu, a place chosen, the book moved there, and Undo.
 */
@RunWith(RobolectricTestRunner::class)
@GraphicsMode(GraphicsMode.Mode.NATIVE)
@Config(qualifiers = "w402dp-h874dp-xhdpi")
class HistoryFlowTest {
    @get:Rule val compose = createAndroidComposeRule<ComponentActivity>()

    @get:Rule val temp = TemporaryFolder()

    private val driver by lazy { AppDriver(compose, temp.root, "build/sweep/history-timed-out.png") }

    private val jumps = listOf(2, 0, 2, 0)

    /** The chapter each line was left in, newest first, and the one the server had the book at. */
    private val chaptersLeft = listOf(2, 0, 2, 1, 1)

    /** The read-along's reader open, and its chapters jumped between, a minute apart, the last of them left showing. */
    private fun readerThatHasBeenAbout(): ReaderModel {
        val environment = driver.launch(signedIn = true)
        val app = environment.app
        environment.readerEnvironment()?.defaults?.apply {
            putBoolean(SEEN_COACH_KEY, true)
            putBoolean(SEEN_NARRATION_TIP_KEY, true)
        }
        for (format in listOf(BookContentService.Format.EBOOK, BookContentService.Format.READALOUD)) {
            val target = BookContentService.localUrl(BookContentService.defaultDirectory(), FixtureLibrary.READALONG_UUID, format)
            target.writeBytes(ThreeNarratedChapters.epub())
        }
        val start = ProgressService.now() - 600_000
        var minutes = 0
        app.history.now = { start + minutes * 60_000 }
        assertTrue(app.open(java.net.URI("issareader://book/${FixtureLibrary.READALONG_UUID}")))
        driver.waitForNode(hasTestTag("screen.reader"))
        driver.waitFor { app.visibleReader?.hasNarration == true }
        driver.settle()
        val model = checkNotNull(app.visibleReader)
        for (chapter in jumps) {
            minutes += 1
            compose.runOnUiThread { runBlocking { model.go(toChapter = chapter) } }
            driver.settle()
        }
        minutes += 1
        driver.waitFor { events(model).count { it.kind == HistoryEvent.Kind.BEFORE_MOVE } == jumps.size }
        return model
    }

    private fun events(model: ReaderModel): List<HistoryEvent> = runBlocking { driver.app.history.events(model.book.uuid) }

    private fun openFromMenu() {
        compose.onNodeWithTag("reader.more").performClick()
        compose.waitForIdle()
        compose.onNodeWithTag("reader.menu.history").performClick()
        driver.waitForNode(hasTestTag("history.moment"))
        driver.settle()
    }

    private fun spoken(tag: String, index: Int): String =
        compose.onAllNodesWithTag(tag).fetchSemanticsNodes()[index].config.getOrNull(SemanticsProperties.ContentDescription)?.first().orEmpty()

    private fun ReaderModel.at() = chapterIndex to pageIndex

    @Test
    fun `the middle place and the last are gone back to, each to its own, and undone`() {
        val model = readerThatHasBeenAbout()
        val moments = events(model).sortedByDescending { it.at }
        val here = model.at()

        for (index in listOf(moments.size / 2, moments.lastIndex)) {
            openFromMenu()
            val rows = compose.onAllNodesWithTag("history.moment")
            assertEquals("one row a moment, the newest session open", moments.size, rows.fetchSemanticsNodes().size)
            rows[index].performScrollTo().performClick()
            driver.waitFor { driver.app.history.returned != null }
            driver.settle()
            assertEquals("row $index", moments[index].place, driver.app.history.returned?.to)
            assertFalse("the sheet is gone", driver.exists(hasTestTag("history.list")))
            assertEquals("the page of row $index", chaptersLeft[index], model.chapterIndex)
            compose.onRoot().captureRoboImage("build/history-shots/reader-returned-$index.png")

            compose.onNodeWithTag("toast.action", useUnmergedTree = true).performClick()
            driver.waitFor { model.at() == here }
            assertNull(driver.app.history.returned)
            driver.settle()
            assertFalse(driver.exists(hasTestTag("toast.action")))
        }
    }

    @Test
    fun `what is kept is chosen from its last line, and Back is the list again`() {
        val model = readerThatHasBeenAbout()
        openFromMenu()
        compose.onNodeWithTag("history.list").performScrollToNode(hasTestTag("history.settings"))
        compose.onNodeWithTag("history.settings", useUnmergedTree = true).performClick()
        driver.waitForNode(hasTestTag("history.keep"))
        compose.onNodeWithTag("history.keep").performClick()
        driver.settle()
        assertFalse(driver.environment.settings.keepsHistory)
        val before = events(model).size
        compose.runOnUiThread { runBlocking { model.go(toChapter = 1) } }
        driver.settle()
        assertEquals("nothing more is kept", before, events(model).size)

        compose.onNodeWithTag("history.keep").performClick()
        compose.onNode(hasContentDescription("Back"), useUnmergedTree = true).performClick()
        driver.waitForNode(hasTestTag("history.moment"))
    }

    @Test
    fun `turned off, it is not in the menu`() {
        readerThatHasBeenAbout()
        compose.runOnUiThread { driver.environment.settings.keepsHistory = false }
        driver.settle()
        compose.onNodeWithTag("reader.more").performClick()
        compose.waitForIdle()
        compose.onNodeWithTag("reader.menu.stop_narration").assertExists()
        compose.onNodeWithTag("reader.menu.history").assertDoesNotExist()
    }

    @Test
    fun `the player has it beside the moon, and the way back to the sleep timer`() {
        val model = readerThatHasBeenAbout()
        compose.onNode(hasContentDescription("Open player"), useUnmergedTree = true).performClick()
        driver.waitForNode(hasTestTag("player.history"))
        assertFalse("no timer has run out", driver.exists(hasTestTag("player.backToTimer")))
        compose.onRoot().captureRoboImage("build/history-shots/player.png")

        // The timer set, and run out twenty minutes on.
        val app = driver.app
        val place = events(model).last().place.copy(clock = 252.0, page = null)
        val now = app.history.now()
        val mode = HistoryMode.LISTENING
        val source = HistorySource.DEVICE
        compose.runOnUiThread {
            app.history.now = { now + 60_000 }
            app.history.recorder.sleepTimerSet(model.book.uuid, SleepTimer.Mode.Duration(1_200.0).seconds, mode, source, place)
            app.history.now = { now + 1_260_000 }
            app.history.recorder.sleepTimerEnded(model.book.uuid, mode, source, place.copy(progress = 0.9))
        }
        driver.waitForNode(hasTestTag("player.backToTimer"))
        driver.settle()
        compose.onRoot().captureRoboImage("build/history-shots/player-timer.png")
        compose.onNodeWithTag("player.backToTimer").performClick()
        driver.waitFor { app.history.returned?.to == place }
        driver.settle()
        compose.onRoot().captureRoboImage("build/history-shots/player-returned.png")
        assertFalse("taken, it is not offered again", driver.exists(hasTestTag("player.backToTimer")))

        compose.onNodeWithTag("player.history").performClick()
        driver.waitForNode(hasTestTag("history.moment"))
        driver.settle()
        assertTrue(spoken("history.session", 0).startsWith("You went back"))
    }
}
