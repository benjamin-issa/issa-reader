package com.benjaminissa.issareader.app.ui.lookup

import android.content.Intent
import androidx.activity.ComponentActivity
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.toArgb
import androidx.compose.ui.graphics.toPixelMap
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.test.SemanticsMatcher
import androidx.compose.ui.test.assertCountEquals
import androidx.compose.ui.test.assertHeightIsAtLeast
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.captureToImage
import androidx.compose.ui.test.hasText
import androidx.compose.ui.test.junit4.v2.createAndroidComposeRule
import androidx.compose.ui.test.onAllNodesWithTag
import androidx.compose.ui.test.onFirst
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollToNode
import androidx.compose.ui.unit.dp
import com.benjaminissa.issareader.app.lookup.DefinitionHandOff
import com.benjaminissa.issareader.app.lookup.DictionaryEntry
import com.benjaminissa.issareader.app.lookup.PartOfSpeech
import com.benjaminissa.issareader.app.lookup.dictionary
import com.benjaminissa.issareader.app.lookup.termFor
import com.benjaminissa.issareader.render.LookUpTerm
import com.benjaminissa.issareader.render.TextRange
import com.benjaminissa.issareader.ui.IssaColors
import com.benjaminissa.issareader.ui.IssaTheme
import com.github.takahirom.roborazzi.captureRoboImage
import androidx.compose.ui.test.onRoot
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode
import kotlin.math.max
import kotlin.math.min
import kotlin.math.pow

/**
 * The Look Up sheet: what it says of a word it has, one it has not, and one in
 * a book that is not in English, and that it can be read in light, dark and
 * E-Ink. The pictures land in `app/build/lookup-shots/` when the suite runs
 * with `-Proborazzi.test.record=true`.
 */
@RunWith(RobolectricTestRunner::class)
@GraphicsMode(GraphicsMode.Mode.NATIVE)
@Config(qualifiers = "w402dp-h874dp-xxhdpi")
class LookUpSheetTest {
    @get:Rule val compose = createAndroidComposeRule<ComponentActivity>()

    private val sent = mutableListOf<Intent>()
    private val found = mutableListOf<LookUpTerm.Candidate>()
    private var dismissed = 0

    private fun handOff(offered: Boolean = true, start: (Intent) -> Unit = { sent += it }) = DefinitionHandOff({ offered }, start)

    /** The sheet itself, over the shipped dictionary, waited for until it has something to say. */
    private fun show(
        text: String,
        language: String? = "en",
        handOff: DefinitionHandOff = handOff(),
        term: LookUpTerm = termFor(text),
        drawn: Boolean = false,
    ) {
        compose.setContent {
            IssaTheme(darkTheme = false) {
                LookUpSheet(term, language, dictionary(), handOff, drawn, onFound = { found += it }, onDismiss = { dismissed += 1 })
            }
        }
        compose.waitUntil(5_000) { found.isNotEmpty() }
        compose.waitForIdle()
    }

    // A word it has

    @Test
    fun `a word is shown with its part of speech and its senses numbered`() {
        show("rabbit")
        compose.onNodeWithText("rabbit").assertIsDisplayed()
        compose.onNodeWithText("noun").assertIsDisplayed()
        compose.onNodeWithText("verb").assertIsDisplayed()
        // The number and the meaning are one thing to TalkBack.
        compose.onNode(hasText("1") and hasText("any of various burrowing animals", substring = true)).assertExists()
        compose.onNodeWithTag("lookUp.none").assertDoesNotExist()
        assertEquals(listOf("rabbit"), found.map { it.text })
    }

    @Test
    fun `the words and parts of speech are headings`() {
        show("saw")
        val heading = SemanticsMatcher.keyIsDefined(SemanticsProperties.Heading)
        for (words in listOf("saw", "noun")) compose.onNode(hasText(words) and heading).assertExists()
        compose.onNodeWithTag("lookUp.senses").performScrollToNode(hasText("see") and heading)
    }

    @Test
    fun `a possessive is shown, and its place on the page given, without its ending`() {
        val chapter = "It was the rabbit’s house after all."
        val term = checkNotNull(LookUpTerm.of(chapter, TextRange(0, chapter.length), chapter.indexOf("rabbit")))
        show("", term = term)
        compose.onNodeWithText("rabbit").assertIsDisplayed()
        assertEquals(TextRange(chapter.indexOf("rabbit"), 6), found.single().range)
    }

    @Test
    fun `a word with dozens of senses can be read to its last, and handed on from there`() {
        show("break")
        compose.onNodeWithTag("lookUp.senses").performScrollToNode(hasText("Open in another app"))
        compose.onNodeWithTag("lookUp.anotherApp").performClick()
        assertEquals("break", sent.single().getStringExtra(Intent.EXTRA_TEXT))
    }

    // One it has not

    @Test
    fun `a word it has not got says so, and offers another app`() {
        show("uglification")
        compose.onNodeWithText("uglification").assertIsDisplayed()
        compose.onNodeWithText("No definition found").assertIsDisplayed()
        compose.onNodeWithTag("lookUp.anotherApp").assertIsDisplayed().assertHeightIsAtLeast(48.dp).performClick()
        assertEquals("uglification", sent.single().getStringExtra(Intent.EXTRA_TEXT))
        assertEquals("the sheet stays, to come back to", 0, dismissed)
    }

    @Test
    fun `with no other app there is no button`() {
        show("uglification", handOff = handOff(offered = false))
        compose.onNodeWithText("No definition found").assertIsDisplayed()
        compose.onNodeWithTag("lookUp.anotherApp").assertDoesNotExist()
    }

    @Test
    fun `an app that will not take the word takes the button with it`() {
        show("rabbit", handOff = handOff { throw android.content.ActivityNotFoundException() })
        compose.onNodeWithTag("lookUp.anotherApp").performClick()
        compose.waitForIdle()
        compose.onNodeWithTag("lookUp.anotherApp").assertDoesNotExist()
        compose.onNodeWithText("rabbit").assertIsDisplayed()
    }

    // Languages

    @Test
    fun `a word in a French book is not given its English meaning, only the way on`() {
        show("chair", language = "fr")
        compose.onNodeWithText("chair").assertIsDisplayed()
        compose.onNodeWithTag("lookUp.anotherApp").assertIsDisplayed()
        compose.onAllNodesWithTag("lookUp.sense").assertCountEquals(0)
        compose.onNodeWithTag("lookUp.none").assertDoesNotExist()
    }

    @Test
    fun `and with no other app either, it says there is nothing`() {
        show("chair", language = "fr", handOff = handOff(offered = false))
        compose.onNodeWithText("No definition found").assertIsDisplayed()
        compose.onAllNodesWithTag("lookUp.sense").assertCountEquals(0)
    }

    /** A term for a phrase of a chapter, with one of its words pressed to begin it. */
    private fun phrase(words: String, pressed: String, chapter: String): LookUpTerm =
        checkNotNull(LookUpTerm.of(chapter, TextRange(chapter.indexOf(words), words.length), chapter.indexOf(pressed)))

    private val potatoes = "Elle voulait une pomme de terre, et rien d’autre."

    @Test
    fun `a phrase drawn in a French book is shown and handed on whole`() {
        show("", language = "fr", term = phrase("pomme de terre", "de", potatoes), drawn = true)
        compose.onNodeWithText("pomme de terre").assertIsDisplayed()
        compose.onNodeWithTag("lookUp.anotherApp").performClick()
        assertEquals("pomme de terre", sent.single().getStringExtra(Intent.EXTRA_TEXT))
        assertEquals(TextRange(potatoes.indexOf("pomme"), "pomme de terre".length), found.single().range)
    }

    @Test
    fun `and whichever of its words was pressed to begin it`() {
        for (pressed in listOf("pomme", "de", "terre")) {
            val term = phrase("pomme de terre", pressed, potatoes)
            val drawn = runBlocking { LookUpFindings.of(term, "fr", dictionary(), handOff(), drawn = true) }
            assertEquals(pressed, "pomme de terre", drawn.candidate.text)
            // As it was, for a caller that does not say.
            assertEquals(pressed, runBlocking { LookUpFindings.of(term, "fr", dictionary(), handOff()) }.candidate.text)
        }
    }

    @Test
    fun `a short sentence nobody drew is not handed on, only the word that was pressed`() {
        val chapter = "Il pleuvait. Elle chantait."
        show("", language = "fr", term = phrase("Elle chantait.", "chantait", chapter))
        compose.onNodeWithTag("lookUp.anotherApp").performClick()
        assertEquals("chantait", sent.single().getStringExtra(Intent.EXTRA_TEXT))
    }

    @Test
    fun `a phrase drawn in an English book that nothing is known of is shown and handed on whole`() {
        val chapter = "He took his vorpal snicketing in hand."
        show("", term = phrase("vorpal snicketing", "vorpal", chapter), drawn = true)
        compose.onNodeWithText("vorpal snicketing").assertIsDisplayed()
        compose.onNodeWithText("No definition found").assertIsDisplayed()
        compose.onNodeWithTag("lookUp.anotherApp").performClick()
        assertEquals("vorpal snicketing", sent.single().getStringExtra(Intent.EXTRA_TEXT))
    }

    @Test
    fun `and the word in it, where that is what is known`() {
        val chapter = "The slithy rabbit ran."
        show("", term = phrase("slithy rabbit", "rabbit", chapter), drawn = true)
        compose.onNodeWithText("rabbit").assertIsDisplayed()
        assertEquals("rabbit", found.single().text)
    }

    @Test
    fun `a book that does not say what language it is in is taken for English`() {
        show("chair", language = null)
        compose.onAllNodesWithTag("lookUp.sense").onFirst().assertIsDisplayed()
    }

    @Test
    fun `Done closes it`() {
        show("rabbit")
        compose.onNodeWithText("Done").performClick()
        compose.waitUntil(5_000) { dismissed > 0 }
        assertEquals(1, dismissed)
    }

    // Colour, which only pixels show

    private fun luminance(color: Color): Double {
        fun channel(c: Float): Double = if (c <= 0.03928f) c / 12.92 else ((c + 0.055) / 1.055).pow(2.4)
        return 0.2126 * channel(color.red) + 0.7152 * channel(color.green) + 0.0722 * channel(color.blue)
    }

    private fun contrast(a: Color, b: Color): Double =
        (max(luminance(a), luminance(b)) + 0.05) / (min(luminance(a), luminance(b)) + 0.05)

    private fun coloursOf(tag: String): Map<Int, Int> {
        val pixels = compose.onAllNodesWithTag(tag).onFirst().captureToImage().toPixelMap()
        val counts = HashMap<Int, Int>()
        for (x in 0 until pixels.width) for (y in 0 until pixels.height) counts.merge(pixels[x, y].toArgb(), 1, Int::plus)
        return counts
    }

    private val findings = LookUpFindings(
        LookUpTerm.Candidate("lay", TextRange(0, 3)),
        listOf(
            DictionaryEntry(
                "lay",
                listOf(
                    DictionaryEntry.Meaning(PartOfSpeech.NOUN, listOf("a narrative song with a recurrent refrain", "a narrative poem of popular origin")),
                    DictionaryEntry.Meaning(PartOfSpeech.VERB, listOf("put into a certain place or abstract location")),
                ),
            ),
            DictionaryEntry("lie", listOf(DictionaryEntry.Meaning(PartOfSpeech.VERB, listOf("be located or situated somewhere; occupy a certain position")))),
        ),
        noDefinition = false,
        offersAnotherApp = true,
    )

    @Test
    fun `the sheet is opaque paper, and its words read on it, in light, dark and E-Ink`() {
        var appearance by mutableStateOf(false to false)
        compose.setContent {
            IssaTheme(darkTheme = appearance.first, eink = appearance.second) { LookUpContent(findings, onDone = {}, onOpenInAnotherApp = {}) }
        }
        val papers = mapOf((false to false) to IssaColors.Light, (true to false) to IssaColors.Dark, (false to true) to IssaColors.EInk)
        for ((drawn, colors) in papers) {
            appearance = drawn
            compose.waitForIdle()
            val whole = coloursOf("screen.lookUp")
            assertEquals("$drawn: the ground", colors.paper.toArgb(), whole.maxBy { it.value }.key)
            assertTrue("$drawn: something is see-through", whole.keys.all { it ushr 24 == 0xFF })
            for (tag in listOf("lookUp.sense", "lookUp.anotherApp")) {
                val strongest = coloursOf(tag).keys.maxOf { contrast(Color(it), colors.paper) }
                assertTrue("$drawn $tag reaches only %.2f".format(strongest), strongest >= 4.5)
            }
            if (drawn.second) {
                // Black, white and the greys between them: nothing for a panel to dither.
                val tinted = whole.keys.filter { argb -> Color(argb).let { max(it.red, max(it.green, it.blue)) - min(it.red, min(it.green, it.blue)) > 0.02f } }
                assertEquals("E-Ink: a colour", emptyList<Int>(), tinted)
            }
        }
    }

    // Pictures

    private fun shot(name: String, findings: LookUpFindings, dark: Boolean = false, eink: Boolean = false) {
        compose.setContent {
            IssaTheme(darkTheme = dark, eink = eink) { LookUpContent(findings, onDone = {}, onOpenInAnotherApp = {}) }
        }
        compose.waitForIdle()
        compose.onRoot().captureRoboImage("build/lookup-shots/$name.png")
    }

    @Test fun light() = shot("light", findings)

    @Test fun dark() = shot("dark", findings, dark = true)

    @Test fun eink() = shot("eink", findings, eink = true)

    @Test
    @Config(qualifiers = "w320dp-h568dp-xhdpi")
    fun `the narrowest phone, with the largest text`() {
        org.robolectric.RuntimeEnvironment.setFontScale(2f)
        shot("small-largest-text", findings)
    }

    @Test
    fun none() = shot("none", LookUpFindings(LookUpTerm.Candidate("uglification", TextRange(0, 12)), emptyList(), noDefinition = true, offersAnotherApp = true))
}
