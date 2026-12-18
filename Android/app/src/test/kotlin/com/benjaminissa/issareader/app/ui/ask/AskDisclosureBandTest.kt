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
import androidx.compose.ui.test.junit4.createComposeRule
import androidx.compose.ui.text.TextLayoutResult
import androidx.compose.ui.unit.Density
import androidx.compose.ui.unit.dp
import com.benjaminissa.issareader.app.ask.AskAICopy
import com.benjaminissa.issareader.ask.AskAnswerer
import com.benjaminissa.issareader.ask.ProviderKind
import com.benjaminissa.issareader.ui.IssaTheme
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

/**
 * The band that says what a place is sent, as it is drawn: its three labels
 * and how the third wraps (1.11.0), and the one line the accounts' card says
 * it in instead (1.12.1). Android's own: Swift holds these in its layout
 * sweep, by the words on screen. Until 1.12.1 the first two lived in
 * `AskWhatIsSentTest`, with the section that went.
 *
 * With the platform's own text layout, since where a label wraps is what
 * some of these measure.
 */
@RunWith(RobolectricTestRunner::class)
@GraphicsMode(GraphicsMode.Mode.NATIVE)
@Config(qualifiers = "w402dp-h3600dp-xxhdpi")
class AskDisclosureBandTest {
    @get:Rule val compose = createComposeRule()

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

    private fun nodes(tag: String): List<SemanticsNode> = compose.onAllNodes(hasTestTag(tag), useUnmergedTree = true).fetchSemanticsNodes()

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
        assertTrue("no sentence where the labels are drawn", nodes("ask.band.sentence").isEmpty())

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

    /**
     * 1.12.1: the accounts' card says what it is sent in one line, the one
     * the Default picker shows under each account, in place of the labels.
     * TalkBack hears the heading and the line as one sentence, and the line
     * is whole on a 360 dp phone at the reader's text size and at twice it.
     */
    @Test
    fun `a band given a sentence says it in place of the labels, whole at every text size`() {
        val sentence = AskAICopy.sent(AskAnswerer.OPENAI, "phone")
        assertEquals("Your questions and the book up to this point.", sentence)
        for (fontScale in listOf(1f, 1.3f, 2f)) {
            show(fontScale) { Box(Modifier.width(bandOnACompactPhone)) { AskDisclosureBand(AskDisclosure.accounts, sentence = sentence) } }
            val band = node("ask.band.provider")
            assertTrue("labels drawn beside the sentence at $fontScale", labels(band).isEmpty())
            val line = node("ask.band.sentence")
            assertEquals(sentence, line.words())
            assertTrue("the sentence is cut off at $fontScale", line.isDrawnWhole())
            assertTrue("the sentence runs past the band at $fontScale", line.boundsInRoot.right <= band.boundsInRoot.right)
            assertEquals(
                listOf("Sent to the account you ask with: Your questions and the book up to this point."),
                band.config.getOrNull(SemanticsProperties.ContentDescription),
            )
        }
    }
}
