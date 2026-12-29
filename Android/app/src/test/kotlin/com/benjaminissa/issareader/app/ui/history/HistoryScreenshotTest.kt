package com.benjaminissa.issareader.app.ui.history

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.padding
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import com.benjaminissa.issareader.app.model.BookHistory
import com.benjaminissa.issareader.app.ui.FixturePlayback
import com.benjaminissa.issareader.app.ui.SettingsFixture
import com.benjaminissa.issareader.app.ui.player.PlayerArrangement
import com.benjaminissa.issareader.app.ui.player.PlayerView
import com.benjaminissa.issareader.app.ui.reader.SheetLargeTitle
import com.benjaminissa.issareader.app.ui.settings.HistorySettingsScreen
import com.benjaminissa.issareader.app.ui.shell.LocalAppEnvironment
import com.benjaminissa.issareader.core.store.LibraryStore
import com.benjaminissa.issareader.core.sync.HistoryEvent
import com.benjaminissa.issareader.core.sync.HistorySessions
import com.benjaminissa.issareader.ui.IssaTheme
import com.benjaminissa.issareader.ui.Palette
import com.github.takahirom.roborazzi.captureRoboImage
import kotlinx.coroutines.runBlocking
import org.junit.After
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

/**
 * Sync history as it is drawn, for comparing by eye with the design. The
 * pictures land in `app/build/history-shots/` when the suite runs with
 * `-Proborazzi.test.record=true`.
 */
@RunWith(RobolectricTestRunner::class)
@GraphicsMode(GraphicsMode.Mode.NATIVE)
@Config(qualifiers = "w402dp-h1500dp-xhdpi")
class HistoryScreenshotTest {
    private val fixture = SettingsFixture()

    @After
    fun tearDown() = fixture.close()

    private fun shot(name: String, dark: Boolean = false, eink: Boolean = false, content: @Composable () -> Unit) {
        captureRoboImage("build/history-shots/$name.png") {
            IssaTheme(darkTheme = dark, eink = eink) {
                CompositionLocalProvider(LocalAppEnvironment provides fixture.environment) {
                    Box(Modifier.fillMaxSize().background(Palette.paper).padding(top = 24.dp)) { content() }
                }
            }
        }
    }

    @Composable
    private fun Page(events: List<HistoryEvent>, standing: BookHistory.Standing) {
        Column {
            SheetLargeTitle("Sync history")
            HistoryList(HistorySessions.of(events), standing, HistorySamples.now, onGoBack = {}, onSettings = {})
        }
    }

    private val upToDate = BookHistory.Standing.UpToDate(HistorySamples.time(28, 23, 27))
    private val waiting = BookHistory.Standing.Waiting(HistorySamples.time(28, 18, 0))

    @Test
    fun upToDateLight() = shot("history-402") { Page(HistorySamples.events, upToDate) }

    @Test
    fun upToDateDark() = shot("history-402-dark", dark = true) { Page(HistorySamples.events, upToDate) }

    @Test
    fun onEInk() = shot("history-402-eink", eink = true) { Page(HistorySamples.events, waiting) }

    @Test
    fun waitingToSend() = shot("history-waiting-402") { Page(HistorySamples.events.filter { it.at > HistorySamples.time(28, 19, 0) } + HistorySamples.kept, waiting) }

    @Test
    fun waitingToSendDark() = shot("history-waiting-402-dark", dark = true) { Page(HistorySamples.events, waiting) }

    @Test
    @Config(qualifiers = "w320dp-h1500dp-xhdpi", fontScale = 1.5f)
    fun narrowAndLargeType() = shot("history-320-large-type") { Page(HistorySamples.events, waiting) }

    @Test
    @Config(qualifiers = "w800dp-h1200dp-xhdpi")
    fun onATablet() = shot("history-800") { Page(HistorySamples.events, upToDate) }

    @Test
    @Config(qualifiers = "w402dp-h500dp-xhdpi")
    fun empty() = shot("history-empty-402") { Page(emptyList(), BookHistory.Standing.NoServer) }

    @Test
    @Config(qualifiers = "w402dp-h874dp-xhdpi")
    fun settings() = shot("history-settings-402") { HistorySettingsScreen(fixture.settings, fixture.app.history, onBack = {}) }

    @Test
    @Config(qualifiers = "w402dp-h874dp-xhdpi")
    fun settingsOff() {
        fixture.settings.keepsHistory = false
        shot("history-settings-off-402-dark", dark = true) { HistorySettingsScreen(fixture.settings, fixture.app.history, onBack = {}) }
    }

    /** The player with the way back to where the timer was set. */
    private fun playerShot(name: String, arrangement: PlayerArrangement = PlayerArrangement.STACKED) {
        val store = LibraryStore("history", fixture.root)
        fixture.app.useStore(store)
        fixture.app.history.now = { HistorySamples.now }
        fixture.nowPlaying.history = fixture.app.history
        val book = SettingsFixture.peterAndWendy
        runBlocking { for (event in HistorySamples.events) store.addHistory(event.copy(bookUuid = book.uuid, id = 0)) }
        shot(name) {
            PlayerView(
                book = book, session = null, coordinator = FixturePlayback(playing = false), chapterTitle = null,
                settings = fixture.settings, nowPlaying = fixture.nowPlaying, modifier = Modifier.fillMaxSize(),
                arrangement = arrangement,
            )
        }
    }

    /** The flat half of a foldable propped open, where the player is a row across. */
    @Test
    @Config(qualifiers = "w823dp-h340dp-xhdpi")
    fun theTimersWayBackBelowAFold() = playerShot("player-fold-timer", PlayerArrangement.LANDSCAPE)

    /** A small phone, less its bars and the sheet's handle: everything under the cover still has its room. */
    @Test
    @Config(qualifiers = "w360dp-h640dp-xhdpi")
    fun theTimersWayBackOnASmallPhone() = playerShot("player-360-timer")

    @Test
    @Config(qualifiers = "w360dp-h640dp-xhdpi", fontScale = 1.3f)
    fun theTimersWayBackInLargeType() = playerShot("player-360-timer-large-type")
}
