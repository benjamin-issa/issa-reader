package com.benjaminissa.issareader.app.ui.player

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.test.center
import androidx.compose.ui.test.hasContentDescription
import androidx.compose.ui.test.hasText
import androidx.compose.ui.test.junit4.v2.createComposeRule
import androidx.compose.ui.test.performTouchInput
import com.benjaminissa.issareader.app.ScriptedBackend
import com.benjaminissa.issareader.app.ui.SettingsFixture
import com.benjaminissa.issareader.app.ui.shell.LocalAppEnvironment
import com.benjaminissa.issareader.playback.AudioPlayer
import com.benjaminissa.issareader.playback.ChapterSpan
import com.benjaminissa.issareader.playback.CommandMap
import com.benjaminissa.issareader.playback.ListenerMove
import com.benjaminissa.issareader.playback.PlaybackAction
import com.benjaminissa.issareader.playback.PlaybackDriving
import com.benjaminissa.issareader.playback.SleepTimer
import com.benjaminissa.issareader.ui.IssaTheme
import com.benjaminissa.issareader.ui.Palette
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

/**
 * The player's two menus, the sleep timer's and the speed's, pressed while the
 * book's place moves.
 *
 * On an iPhone neither took a press during a read-along: the open menu was
 * built anew at every tick, under the finger. Compose keeps a row across a
 * recomposition, so a press here has always held; this keeps it so. The place
 * moves while the finger is down, as it does five times a second there.
 */
@RunWith(RobolectricTestRunner::class)
@GraphicsMode(GraphicsMode.Mode.NATIVE)
@Config(qualifiers = "w402dp-h874dp-xxhdpi")
class PlayerMenusTest {
    @get:Rule
    val compose = createComposeRule()

    private val fixture = SettingsFixture()

    @After
    fun tearDown() {
        fixture.environment.nowPlaying.sleepTimer?.cancel()
        fixture.close()
    }

    /** A book whose place is where the test puts it. */
    private class MovingCoordinator : PlaybackDriving {
        override val player: AudioPlayer = AudioPlayer(ScriptedBackend())
        override var bookProgress: Double by mutableStateOf(0.1)
        override val totalDuration: Double = 3_600.0
        override val currentChapterTitle: String = ""
        override val chapterSpan: ChapterSpan? = null
        override var onBeforeMove: ((ListenerMove) -> Unit)? = null
        override suspend fun seekToBookProgress(progress: Double) = Unit
        override suspend fun perform(action: PlaybackAction, map: CommandMap) = Unit
    }

    private val coordinator = MovingCoordinator()

    private fun show() {
        fixture.environment.nowPlaying.attach(coordinator, SettingsFixture.peterAndWendy)
        compose.setContent {
            IssaTheme(darkTheme = false) {
                CompositionLocalProvider(LocalAppEnvironment provides fixture.environment) {
                    Box(Modifier.fillMaxSize().background(Palette.paper)) {
                        NowPlayingSheetContent(
                            book = SettingsFixture.peterAndWendy,
                            session = null,
                            coordinator = coordinator,
                            chapterTitle = null,
                            environment = fixture.environment,
                            onDone = {},
                            onReadAlong = {},
                            modifier = Modifier.fillMaxSize(),
                            fromPage = null,
                        )
                    }
                }
            }
        }
        compose.waitForIdle()
    }

    /** Opens the menu, puts a finger on the row, moves the book under it, and lifts. */
    private fun choose(row: String, menu: String) {
        compose.onNode(hasContentDescription(menu, substring = true)).performTouchInput { down(center); up() }
        compose.waitForIdle()
        // Not the control itself, which wears the chosen speed.
        val node = compose.onNode(hasText(row) and !hasContentDescription(menu, substring = true))
        node.performTouchInput { down(center) }
        repeat(3) {
            coordinator.bookProgress += 0.01
            compose.waitForIdle()
        }
        node.performTouchInput { up() }
        compose.waitForIdle()
        node.assertDoesNotExist()
    }

    private fun timer(): SleepTimer = checkNotNull(fixture.environment.nowPlaying.sleepTimer)

    /** A middle row, the last time offered, and the last row there is, which only a running timer has. */
    @Test
    fun `the sleep timer takes a press while the place moves`() {
        show()
        assertNotNull("Now Playing has no timer for the book", fixture.environment.nowPlaying.sleepTimer)

        choose("30 min", menu = "Sleep timer")
        assertEquals(SleepTimer.Mode.Duration(30.0 * 60), timer().mode)

        choose("End of chapter", menu = "Sleep timer")
        assertEquals(SleepTimer.Mode.EndOfChapter, timer().mode)

        choose("Cancel timer", menu = "Sleep timer")
        assertEquals(SleepTimer.Mode.Off, timer().mode)
    }

    @Test
    fun `the speed takes a press while the place moves`() {
        show()
        for ((row, rate) in listOf("1.75×" to 1.75, "3×" to 3.0)) {
            choose(row, menu = "Playback speed")
            assertEquals(rate, coordinator.player.rate.toDouble(), 0.001)
            assertEquals(rate, fixture.settings.playbackRate, 0.001)
        }
        assertTrue("the place never moved", coordinator.bookProgress > 0.15)
    }
}
