package com.benjaminissa.issareader.app.ui.ask

import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.width
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.semantics.SemanticsActions
import androidx.compose.ui.semantics.SemanticsNode
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.semantics.getOrNull
import androidx.compose.ui.test.hasTestTag
import androidx.compose.ui.test.hasText
import androidx.compose.ui.test.junit4.createComposeRule
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.text.TextLayoutResult
import androidx.compose.ui.unit.Density
import androidx.compose.ui.unit.dp
import com.benjaminissa.issareader.app.ask.AIKeys
import com.benjaminissa.issareader.app.ask.AskAICopy
import com.benjaminissa.issareader.app.ask.AskCoordinator
import com.benjaminissa.issareader.app.ask.AskHarness
import com.benjaminissa.issareader.app.ask.AskVoiceSession
import com.benjaminissa.issareader.app.ask.CountingPlatform
import com.benjaminissa.issareader.app.ask.NoKeys
import com.benjaminissa.issareader.app.ask.RecordingMicrophone
import com.benjaminissa.issareader.app.ask.ScriptedVoiceCapture
import com.benjaminissa.issareader.app.model.PlaybackSettings
import com.benjaminissa.issareader.app.model.SignOutCentre
import com.benjaminissa.issareader.ask.AskIndexStore
import com.benjaminissa.issareader.ask.ProviderKind
import com.benjaminissa.issareader.core.InMemoryKeyValueStore
import com.benjaminissa.issareader.playback.MicrophoneSession
import com.benjaminissa.issareader.ui.IssaTheme
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

/**
 * What 1.11.0 (79) added to say what is sent, as it is drawn: the third label
 * on a band and how it wraps, and "What is sent when you ask" under the cards
 * on Ask AI's page. Android's own: Swift holds these in its layout sweep, by
 * the words on screen.
 *
 * With the platform's own text layout, since where a label wraps is what
 * some of these measure.
 */
@RunWith(RobolectricTestRunner::class)
@GraphicsMode(GraphicsMode.Mode.NATIVE)
@Config(qualifiers = "w402dp-h3600dp-xxhdpi")
class AskWhatIsSentTest {
    @get:Rule val compose = createComposeRule()

    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Unconfined)
    private val directory = AskHarness.temporaryDirectory()
    private val defaults = InMemoryKeyValueStore()
    private val settings = PlaybackSettings(defaults, SignOutCentre())

    @After
    fun tearDown() {
        scope.cancel()
        settings.close()
        directory.deleteRecursively()
    }

    /** A coordinator on a phone with a speech recogniser of its own, or without one. */
    private fun coordinator(recogniser: Boolean, platform: CountingPlatform = CountingPlatform()) = AskCoordinator(
        settings = settings,
        platform = platform,
        defaults = defaults,
        scope = scope,
        store = AskIndexStore(directory),
        centre = SignOutCentre(),
        keys = AIKeys(NoKeys, defaults),
        voice = if (recogniser) AskVoiceSession(ScriptedVoiceCapture(scope), MicrophoneSession(RecordingMicrophone(), scope), scope) else null,
    )

    /** What is on screen, and the text size it is drawn at: a test may show one thing after another. */
    private var shown by mutableStateOf<Pair<Float, @Composable () -> Unit>?>(null)
    private var contentSet = false

    private fun show(fontScale: Float = 1f, content: @Composable () -> Unit) {
        shown = fontScale to content
        if (!contentSet) {
            contentSet = true
            compose.setContent {
                val current = shown ?: return@setContent
                key(current) {
                    val density = LocalDensity.current
                    CompositionLocalProvider(LocalDensity provides Density(density.density, current.first)) {
                        IssaTheme(darkTheme = false) { current.second() }
                    }
                }
            }
        }
        compose.waitForIdle()
    }

    private fun page(state: AskAIPageState) = show { AskAISettingsContent(state, AskAIPageActions(), onBack = {}) }

    private fun nodes(tag: String): List<SemanticsNode> = compose.onAllNodes(hasTestTag(tag), useUnmergedTree = true).fetchSemanticsNodes()

    private fun exists(tag: String): Boolean = nodes(tag).isNotEmpty()

    private fun node(tag: String): SemanticsNode = nodes(tag).single()

    private fun SemanticsNode.words(): String = config.getOrNull(SemanticsProperties.Text)?.joinToString("") { it.text }.orEmpty()

    private fun SemanticsNode.layout(): TextLayoutResult {
        val results = mutableListOf<TextLayoutResult>()
        config.getOrNull(SemanticsActions.GetTextLayoutResult)?.action?.invoke(results)
        return results.single()
    }

    /**
     * Whether every word of this text is drawn: laid out to its last
     * character, on lines no wider and no taller together than the room the
     * text was given. Asked of the lines themselves: the layout a node hands
     * a test is made afresh at the width it was offered, so its own overflow
     * flags speak of that width and not of the one it took.
     */
    private fun SemanticsNode.isDrawnWhole(): Boolean {
        val layout = layout()
        val lines = 0 until layout.lineCount
        return layout.getLineEnd(layout.lineCount - 1, visibleEnd = true) == words().length &&
            !layout.multiParagraph.didExceedMaxLines &&
            lines.all { layout.getLineRight(it) <= size.width + 0.5f } &&
            layout.getLineBottom(layout.lineCount - 1) <= size.height + 0.5f
    }

    private val on = AskAIPageState(switchOn = true, defaultPlace = "This phone", noun = "phone", voiceOffered = true)

    // The band

    /**
     * The width a band has inside a card on a 360 dp phone: the screen, less
     * the page's margin and the card's padding on each side.
     */
    private val bandOnACompactPhone = 296.dp

    private fun labels(band: SemanticsNode): List<SemanticsNode> {
        val titles = AskDisclosure.Sent.entries.map { it.title }
        fun walk(node: SemanticsNode): List<SemanticsNode> = (if (node.words() in titles) listOf(node) else emptyList()) + node.children.flatMap(::walk)
        return walk(band)
    }

    @Test
    fun `a band that sends draws all three labels and says them as one sentence, and the phone's draws none`() {
        show { Box(Modifier.width(bandOnACompactPhone)) { AskDisclosureBand(AskDisclosure.accounts) } }
        val band = node("ask.band.provider")
        assertEquals(
            listOf("Your question", "The book so far", "Earlier books, if you ask across the series"),
            labels(band).map { it.words() },
        )
        assertEquals(
            listOf("Sent to the account you ask with: Your question, The book so far, Earlier books, if you ask across the series"),
            band.config.getOrNull(SemanticsProperties.ContentDescription),
        )

        show { Box(Modifier.width(bandOnACompactPhone)) { AskDisclosureBand(AskDisclosure.device("phone")) } }
        val device = node("ask.band.device")
        assertTrue(labels(device).isEmpty())
        assertEquals(listOf(AskAICopy.bandDevice("phone")), device.config.getOrNull(SemanticsProperties.ContentDescription))
    }

    /**
     * The third label is a clause. Where it is wider than the band it wraps
     * inside its own chip: every word of every label is drawn, none cut off
     * or run past the band's edge, at the reader's text size and at twice it.
     */
    @Test
    fun `a label too long for the band wraps inside its chip instead of being cut off`() {
        for (fontScale in listOf(1f, 1.3f, 2f)) {
            show(fontScale) { Box(Modifier.width(bandOnACompactPhone)) { AskDisclosureBand(AskDisclosure.key(ProviderKind.ANTHROPIC)) } }
            val band = node("ask.band.provider")
            val drawn = labels(band)
            assertEquals("at $fontScale", 3, drawn.size)
            for (label in drawn) {
                assertTrue("\"${label.words()}\" is cut off at $fontScale", label.isDrawnWhole())
                assertTrue(
                    "\"${label.words()}\" runs past the band at $fontScale",
                    label.boundsInRoot.left >= band.boundsInRoot.left && label.boundsInRoot.right <= band.boundsInRoot.right,
                )
            }
            val earlier = drawn.last()
            assertEquals(AskAICopy.LABEL_EARLIER_BOOKS, earlier.words())
            assertTrue("the clause is on one line at $fontScale, in a band too narrow for it", earlier.layout().lineCount >= 2)
            // And the two short labels stay whole on their own lines' worth of room.
            assertEquals(1, drawn.first().layout().lineCount)
        }
    }

    // The page

    @Test
    fun `under the cards, the page says what is sent in sentences, in order`() {
        page(on)
        assertEquals(AskAICopy.SENT_HEADER, node("settings.ask.sent.header").words())
        val rows = AskSentFact.entries.map { node("settings.ask.sent.${it.tag}") }
        assertEquals(AskSentFact.entries.map { it.text("phone") }, rows.map { it.words() })
        val tops = rows.map { it.boundsInRoot.top }
        assertEquals("each row under the one before", tops.sorted(), tops)
        assertEquals(tops.size, tops.toSet().size)
        // After "Where answers come from", and before what of each book a question reads.
        val header = node("settings.ask.sent.header").boundsInRoot
        assertTrue(header.top >= node("settings.ask.card.accounts").boundsInRoot.bottom)
        assertTrue(node("settings.ask.skipParatext").boundsInRoot.top >= node("settings.ask.sent").boundsInRoot.bottom)
        // Every sentence is whole.
        for (row in rows) assertTrue(row.words(), row.isDrawnWhole())
    }

    @Test
    fun `a phone that cannot run Gemini Nano is not told the answer is made here`() {
        page(on.copy(defaultPlace = null, device = DeviceCardModel(available = false, isDefault = false)))
        assertFalse(exists("settings.ask.sent.device"))
        assertTrue(compose.onAllNodes(hasText(AskAICopy.sentDevice("phone")), useUnmergedTree = true).fetchSemanticsNodes().isEmpty())
        // The rest stands, the accounts' row first.
        val shown = AskSentFact.entries.filter { exists("settings.ask.sent.${it.tag}") }
        assertEquals(AskSentFact.entries - AskSentFact.DEVICE, shown)
    }

    @Test
    fun `a phone with no speech recogniser of its own is not told what a spoken question sends`() {
        page(on.copy(voiceOffered = false))
        assertFalse(exists("settings.ask.sent.voice"))
        // The row after it, by its own words: the one before and the one after are both still there.
        assertEquals(AskAICopy.SENT_FOLLOW_UP, node("settings.ask.sent.followUp").words())
        assertEquals(AskAICopy.sentOpenAiCode("phone"), node("settings.ask.sent.openAICode").words())
    }

    @Test
    fun `the section stands wherever the cards do, and nowhere else`() {
        page(AskAIPageState(switchOn = false, noun = "phone"))
        assertFalse("with Ask off only the switch is shown", exists("settings.ask.sent.header"))
        assertFalse(exists("settings.ask.sent"))

        // Off because the phone cannot run Gemini Nano and nothing is
        // connected: the cards are shown, to connect an account from, and
        // with them what that account would be sent.
        page(
            AskAIPageState(
                switchOn = false, switchEnabled = false, showsPlaces = true, noun = "phone",
                device = DeviceCardModel(available = false, isDefault = false),
            ),
        )
        assertTrue(exists("settings.ask.sent.header"))
        assertEquals(AskAICopy.SENT_ACCOUNTS, node("settings.ask.sent.accounts").words())
        assertFalse(exists("settings.ask.sent.device"))
    }

    /** The page as the coordinator stands: the voice row follows the phone's own recogniser, as the sheet's microphone does. */
    @Test
    fun `the page asks the coordinator whether a question can be spoken`() {
        settings.askEnabled = true
        fun ready(recogniser: Boolean): AskCoordinator {
            val platform = CountingPlatform()
            return coordinator(recogniser, platform).also {
                it.checkAvailability()
                compose.waitUntil(5_000) { platform.availabilityCalls >= 1 }
            }
        }
        val with = ready(recogniser = true)
        assertTrue(AskAIPageState.of(with, "phone").voiceOffered)
        show { AskAISettingsPage(with, onBack = {}, onNavigate = {}) }
        compose.waitUntil(5_000) { exists("settings.ask.sent.header") }
        assertEquals(AskAICopy.sentVoice(), node("settings.ask.sent.voice").words())
        with.close()

        val without = ready(recogniser = false)
        assertFalse(AskAIPageState.of(without, "phone").voiceOffered)
        show { AskAISettingsPage(without, onBack = {}, onNavigate = {}) }
        compose.waitUntil(5_000) { exists("settings.ask.sent.header") }
        assertFalse(exists("settings.ask.sent.voice"))
        assertNotNull(nodes("settings.ask.sent.neverSent").singleOrNull())
        without.close()
    }
}
