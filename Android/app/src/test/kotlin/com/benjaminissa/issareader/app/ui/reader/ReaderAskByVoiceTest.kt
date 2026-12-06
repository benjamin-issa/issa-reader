package com.benjaminissa.issareader.app.ui.reader

import android.os.Looper
import androidx.activity.ComponentActivity
import androidx.compose.ui.semantics.SemanticsActions
import androidx.compose.ui.semantics.getOrNull
import androidx.compose.ui.test.hasTestTag
import androidx.compose.ui.test.junit4.createAndroidComposeRule
import androidx.compose.ui.test.longClick
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performTouchInput
import androidx.compose.ui.unit.dp
import com.benjaminissa.issareader.app.ask.AskAICopy
import com.benjaminissa.issareader.app.ask.AskCoordinator
import com.benjaminissa.issareader.app.ask.AskHarness
import com.benjaminissa.issareader.app.ask.AskVoiceSession
import com.benjaminissa.issareader.app.ask.CountingPlatform
import com.benjaminissa.issareader.app.ask.RecordingMicrophone
import com.benjaminissa.issareader.app.ask.ScriptedVoiceCapture
import com.benjaminissa.issareader.app.model.PlaybackSettings
import com.benjaminissa.issareader.app.model.SignOutCentre
import com.benjaminissa.issareader.app.reader.ReaderModel
import com.benjaminissa.issareader.ask.AskIndexStore
import com.benjaminissa.issareader.core.InMemoryKeyValueStore
import com.benjaminissa.issareader.playback.MicrophoneSession
import com.benjaminissa.issareader.testing.Fixtures
import com.benjaminissa.issareader.ui.IssaTheme
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

/**
 * Holding the reader's sparkle opens Ask already listening: the press, the
 * action a screen reader is offered in its place, and the request the sheet
 * takes up — and, on a phone with no recogniser of its own, none of it.
 */
@RunWith(RobolectricTestRunner::class)
@GraphicsMode(GraphicsMode.Mode.NATIVE)
@Config(qualifiers = "w402dp-h874dp-xxhdpi")
class ReaderAskByVoiceTest {
    @get:Rule
    val compose = createAndroidComposeRule<ComponentActivity>()

    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main)
    private val directory = AskHarness.temporaryDirectory()
    private val openings = mutableListOf<ReaderOpening>()
    private var coordinator: AskCoordinator? = null
    private var capture: ScriptedVoiceCapture? = null

    @After
    fun tearDown() {
        coordinator?.close()
        scope.cancel()
        openings.forEach { it.tearDown() }
        directory.deleteRecursively()
    }

    private fun show(voice: Boolean): Pair<ReaderModel, AskCoordinator> {
        val defaults = InMemoryKeyValueStore().apply {
            putBoolean(SEEN_COACH_KEY, true)
            putBoolean(SEEN_NARRATION_TIP_KEY, true)
        }
        val settings = PlaybackSettings(InMemoryKeyValueStore(), SignOutCentre()).apply { askEnabled = true }
        val session = if (voice) {
            val scripted = ScriptedVoiceCapture(scope).also { capture = it }
            AskVoiceSession(scripted, MicrophoneSession(RecordingMicrophone(), scope, sessionContext = Dispatchers.Main), scope)
        } else {
            null
        }
        val ask = AskCoordinator(
            settings = settings,
            platform = CountingPlatform(),
            defaults = defaults,
            scope = scope,
            store = AskIndexStore(directory),
            centre = SignOutCentre(),
            voice = session,
        ).also { coordinator = it }
        ask.checkAvailability()

        val opening = ReaderOpening(Fixtures.epub("alice.epub").readBytes()).also { openings += it }
        val model = opening.model(scope, Dispatchers.Main, scale = compose.activity.resources.displayMetrics.density.toDouble())
        compose.setContent {
            IssaTheme(darkTheme = false) {
                ReaderView(
                    model, ReaderEnvironment(settings, testFonts, defaults, appScope = scope, ask = ask),
                    onClose = {},
                    insets = ReaderInsets.Edges(40.dp, 24.dp),
                )
            }
        }
        waitFor("the book to open") { model.phase == ReaderModel.Phase.Ready }
        waitFor("the phone to say it can answer") { ask.isReady }
        return model to ask
    }

    private fun waitFor(what: String, condition: () -> Boolean) {
        val deadline = System.nanoTime() + 60_000_000_000
        while (true) {
            shadowOf(Looper.getMainLooper()).idle()
            compose.waitForIdle()
            if (condition()) return
            check(System.nanoTime() < deadline) { "timed out waiting for $what" }
            Thread.sleep(10)
        }
    }

    private fun sparkle() = compose.onNodeWithTag("reader.ask").fetchSemanticsNode().config

    @Test
    fun `holding the sparkle opens Ask listening, and a tap opens it to type`() {
        val (model, ask) = show(voice = true)
        val scripted = checkNotNull(capture)

        // A tap: the sheet, and no microphone opened.
        compose.onNodeWithTag("reader.ask").performClick()
        waitFor("the sheet") { compose.onAllNodes(hasTestTag("ask.field")).fetchSemanticsNodes().isNotEmpty() }
        assertEquals(0, scripted.starts)
        assertNull(ask.voice.pendingLaunchBookUuid)
        assertTrue("the microphone is in the field of a phone that can listen", compose.onAllNodes(hasTestTag("ask.voice.mic")).fetchSemanticsNodes().isNotEmpty())
        compose.runOnIdle { ask.sheetDismissed(model.book.uuid) }
    }

    @Test
    fun `the long press is the sheet's to take up, once, for the book that was held`() {
        val (model, ask) = show(voice = true)
        val scripted = checkNotNull(capture)

        compose.onNodeWithTag("reader.ask").performTouchInput { longClick() }
        waitFor("the turn to start") { scripted.starts == 1 }
        assertEquals(model.book.uuid, ask.voice.ownerBookUuid)
        assertNull("the request is taken once", ask.voice.pendingLaunchBookUuid)
        assertTrue(ask.voice.phase.isActive)
        assertEquals(AskVoiceSession.Target.COMPOSE, ask.voice.target)
    }

    @Test
    fun `a screen reader is offered the long press by name`() {
        val (model, ask) = show(voice = true)
        val long = checkNotNull(sparkle().getOrNull(SemanticsActions.OnLongClick)) { "no long press to offer" }
        assertEquals(AskAICopy.VOICE_ACTION_LABEL, long.label)
        val named = sparkle().getOrNull(SemanticsActions.CustomActions).orEmpty()
        assertEquals(listOf(AskAICopy.VOICE_ACTION_LABEL), named.map { it.label })
        assertNotNull(sparkle().getOrNull(SemanticsActions.OnClick))

        // Taken from the screen reader's menu, it asks as the press does.
        compose.runOnIdle { named.single().action() }
        waitFor("the request") { ask.voice.pendingLaunchBookUuid == model.book.uuid || checkNotNull(capture).starts == 1 }
    }

    @Test
    fun `a phone with no recogniser of its own has nothing to hold the sparkle for`() {
        val (_, ask) = show(voice = false)
        assertNull(sparkle().getOrNull(SemanticsActions.OnLongClick))
        assertTrue(sparkle().getOrNull(SemanticsActions.CustomActions).isNullOrEmpty())
        assertNotNull("it still opens Ask", sparkle().getOrNull(SemanticsActions.OnClick))

        compose.onNodeWithTag("reader.ask").performClick()
        waitFor("the sheet") { compose.onAllNodes(hasTestTag("ask.field")).fetchSemanticsNodes().isNotEmpty() }
        assertNull(ask.voice.pendingLaunchBookUuid)
        assertTrue("no microphone is drawn", compose.onAllNodes(hasTestTag("ask.voice.mic")).fetchSemanticsNodes().isEmpty())
    }
}
