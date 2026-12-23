package com.benjaminissa.issareader.app.ui.settings

import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.ui.test.junit4.createComposeRule
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.onRoot
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollTo
import com.benjaminissa.issareader.app.local.LocalDevice
import com.benjaminissa.issareader.app.model.PlaybackSettings
import com.benjaminissa.issareader.app.ui.SettingsFixture
import com.benjaminissa.issareader.app.ui.shell.LocalAppEnvironment
import com.benjaminissa.issareader.core.InMemoryKeyValueStore
import com.benjaminissa.issareader.ui.IssaTheme
import com.github.takahirom.roborazzi.captureRoboImage
import org.junit.After
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

/** "Links and footnotes" and "Look Up" in Reading: on from the start, under a note on both, each its own. */
@RunWith(RobolectricTestRunner::class)
@GraphicsMode(GraphicsMode.Mode.NATIVE)
@Config(qualifiers = "w402dp-h1960dp-xxhdpi")
class ReadingSwitchesTest {
    @get:Rule
    val compose = createComposeRule()

    private val fixture = SettingsFixture().withLibrary().withLocalBooks()

    @After
    fun tearDown() = fixture.close()

    private fun show() = compose.setContent {
        IssaTheme(darkTheme = false) {
            CompositionLocalProvider(LocalAppEnvironment provides fixture.environment) {
                ReadingSettingsScreen(fixture.settings, onBack = {}, onOpenLicences = {}, reduceMotion = false)
            }
        }
    }

    @Test
    fun `both are on until turned off, and say what they do`() {
        show()
        assertTrue(fixture.settings.followsLinks)
        assertTrue(fixture.settings.showsLookUp)
        compose.onRoot().captureRoboImage("build/reader-shots/settings-reading.png")
        compose.onNodeWithText(
            "Tap a footnote to read it without leaving your page. Web links open in your browser. " +
                "Look Up's meanings come from this phone. “Open in another app” gives that app the word.",
        ).performScrollTo().assertExists()
    }

    @Test
    fun `the note names the device in the reader's hands`() {
        val noun = LocalDevice.noun
        try {
            LocalDevice.noun = "tablet"
            show()
            compose.onNodeWithText("Look Up's meanings come from this tablet.", substring = true).performScrollTo().assertExists()
            compose.onNodeWithText("come from this phone", substring = true).assertDoesNotExist()
        } finally {
            LocalDevice.noun = noun
        }
    }

    @Test
    fun `each switch writes its own setting and not the other's`() {
        show()
        compose.onNodeWithText("Links and footnotes").performScrollTo().performClick()
        assertFalse(fixture.settings.followsLinks)
        assertTrue(fixture.settings.showsLookUp)
        compose.onNodeWithText("Look Up").performScrollTo().performClick()
        assertFalse(fixture.settings.showsLookUp)
        compose.onNodeWithText("Links and footnotes").performScrollTo().performClick()
        assertTrue(fixture.settings.followsLinks)
        assertFalse(fixture.settings.showsLookUp)
    }

    @Test
    fun `a choice is kept, and an absent one is on`() {
        val store = InMemoryKeyValueStore()
        PlaybackSettings(store).apply {
            followsLinks = false
            showsLookUp = false
        }
        assertFalse(PlaybackSettings(store).followsLinks)
        assertFalse(PlaybackSettings(store).showsLookUp)
        assertTrue(PlaybackSettings(InMemoryKeyValueStore()).followsLinks)
        assertTrue(PlaybackSettings(InMemoryKeyValueStore()).showsLookUp)
    }
}
