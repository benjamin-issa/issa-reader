package com.benjaminissa.issareader.app.ui.ask

import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.test.assertIsNotEnabled
import androidx.compose.ui.test.hasAnyAncestor
import androidx.compose.ui.test.hasClickAction
import androidx.compose.ui.test.hasContentDescription
import androidx.compose.ui.test.hasTestTag
import androidx.compose.ui.test.hasText
import androidx.compose.ui.test.junit4.createComposeRule
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.performClick
import com.benjaminissa.issareader.app.ask.AskAICopy
import com.benjaminissa.issareader.app.ask.AskDefaults
import com.benjaminissa.issareader.app.ask.AskHarness
import com.benjaminissa.issareader.app.ask.AskJob
import com.benjaminissa.issareader.ask.AskAnswer
import com.benjaminissa.issareader.ask.AskAnswerer
import com.benjaminissa.issareader.ask.AskEngine
import com.benjaminissa.issareader.ask.AskHighlight
import com.benjaminissa.issareader.ask.AskIndexStore
import com.benjaminissa.issareader.ask.AskPhase
import com.benjaminissa.issareader.ask.AskThread
import com.benjaminissa.issareader.ask.ReadingBoundary
import com.benjaminissa.issareader.ask.ScriptedAnswerModel
import com.benjaminissa.issareader.ui.IssaTheme
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

/**
 * The sheet with a passage attached (PR #27): the strip over the field and
 * its way off, the field's words, no chips, Send always a new question about
 * it, and the quote in the question's bubble — said to TalkBack, which
 * Swift's bubble never did (the 11 Dec review, finding 6), and opened by a
 * tap whenever it is cut short, which Swift guessed at (finding 8).
 */
@RunWith(RobolectricTestRunner::class)
// Native graphics, so text is measured as a phone measures it: whether a
// quote is cut short is what the quote's own test is about.
@GraphicsMode(GraphicsMode.Mode.NATIVE)
@Config(qualifiers = "w402dp-h874dp-xxhdpi")
class AskSheetHighlightTest {
    @get:Rule val compose = createComposeRule()

    private val directory = AskHarness.temporaryDirectory()
    private val boundary = ReadingBoundary(spineIndex = 2, charOffset = 4_000, chapterTitle = "Chapter I", pageNumber = 6)
    private val sent = mutableListOf<String>()
    private var cleared = 0
    private val rabbit = AskHighlight("a White Rabbit with pink eyes ran close by her", spineIndex = 2, end = 1_200)

    @After
    fun tearDown() {
        directory.deleteRecursively()
    }

    private fun conversing(): AskEngine = AskEngine(
        ScriptedAnswerModel(contextSize = 200_000, runsItsOwnToolLoop = true),
        AskIndexStore(directory),
        thread = AskThread().apply { markSeeded() },
    )

    private fun answer(text: String) = AskAnswer(text = text, citations = emptyList(), notYetRevealed = false, origin = AskAnswer.Origin.MODEL)

    private fun answered(question: String = "Who is this?", highlight: AskHighlight? = rabbit, earlier: List<AskJob.Exchange> = emptyList()) =
        AskJob("alice-uuid", question, boundary, "A book", AskAnswerer.OPENAI, earlier = earlier, engine = conversing(), highlight = highlight).also {
            it.state = AskJob.State.Answered(answer("The White Rabbit."))
        }

    private data class Shown(val job: AskJob?, val question: String, val highlight: AskHighlight?)

    private var shown by mutableStateOf<Shown?>(null)
    private var contentSet = false

    private val actions = AskSheetActions(
        send = { sent += "send:$it"; true },
        followUp = { sent += "followUp:$it"; true },
        askAnew = { sent += "askAnew:$it"; true },
    )

    private fun show(job: AskJob?, highlight: AskHighlight?, question: String = "") {
        shown = Shown(job, question, highlight)
        if (!contentSet) {
            contentSet = true
            compose.setContent {
                val current = shown ?: return@setContent
                key(current) {
                    var typed by remember { mutableStateOf(current.question) }
                    IssaTheme(darkTheme = false) {
                        AskSheetContent(
                            notice = null,
                            isReady = true,
                            job = current.job,
                            chips = listOf("Who is the White Rabbit?"),
                            question = typed,
                            onQuestionChange = { typed = it },
                            isStillOpening = false,
                            actions = actions,
                            focusesField = false,
                            answererChoice = AskAnswererChoice(
                                choices = listOf(AskAnswerer.OPENAI, AskAnswerer.DEVICE),
                                chosen = AskAnswerer.OPENAI,
                                default = AskAnswerer.OPENAI,
                                title = { AskDefaults.choiceTitle(it, noun = "phone") },
                                band = AskDisclosure.caption(AskAnswerer.OPENAI, noun = "phone"),
                                onChoose = {},
                                noun = "phone",
                            ),
                            highlight = current.highlight,
                            onClearHighlight = { cleared += 1 },
                        )
                    }
                }
            }
        }
        compose.waitForIdle()
    }

    private fun placeholder(text: String) = compose.onNode(hasText(text) and hasAnyAncestor(hasTestTag("ask.field")), useUnmergedTree = true)

    private fun count(tag: String): Int = compose.onAllNodes(hasTestTag(tag), useUnmergedTree = true).fetchSemanticsNodes().size

    @Test
    fun `a new question about a passage shows it over the field, with no chips, and sends with it`() {
        show(job = null, highlight = rabbit, question = "Who is this?")
        assertEquals(1, count("ask.highlight.strip"))
        compose.onNode(hasContentDescription(AskAICopy.sheetSelectedText(rabbit.text))).assertExists()
        compose.onNode(hasText("Who is the White Rabbit?")).assertDoesNotExist()
        compose.onNode(hasTestTag("ask.send") and hasContentDescription(AskAICopy.SHEET_SEND)).performClick()
        assertEquals(listOf("send:Who is this?"), sent)

        show(job = null, highlight = rabbit)
        placeholder(AskAICopy.SHEET_FIELD_HIGHLIGHTED).assertExists()
        compose.onNode(hasTestTag("ask.highlight.clear") and hasContentDescription(AskAICopy.SHEET_CLEAR_HIGHLIGHT)).performClick()
        assertEquals(1, cleared)

        // Without one: the chips, and the field's own words.
        show(job = null, highlight = null)
        assertEquals(0, count("ask.highlight.strip"))
        compose.onNode(hasText("Who is the White Rabbit?")).assertExists()
        placeholder(AskAICopy.SHEET_FIELD_NEW).assertExists()
    }

    /**
     * Over an answer on screen — one that would take a follow-up — a passage
     * makes Send a new question about it at the conversation's place, and
     * says so: a follow-up is bounded where its conversation began.
     */
    @Test
    fun `over a conversation, a passage makes Send a new question, never a follow-up`() {
        show(answered(highlight = null), highlight = rabbit, question = "And this?")
        assertEquals(1, count("ask.highlight.strip"))
        compose.onNode(hasTestTag("ask.send") and hasContentDescription(AskAICopy.SHEET_SEND)).performClick()
        assertEquals(listOf("askAnew:And this?"), sent)

        show(answered(highlight = null), highlight = rabbit)
        placeholder(AskAICopy.SHEET_FIELD_HIGHLIGHTED).assertExists()

        // Without the passage the same screen follows up.
        show(answered(highlight = null), highlight = null)
        placeholder(AskAICopy.SHEET_FIELD_FOLLOW_UP).assertExists()
    }

    @Test
    fun `while an answer is worked out the passage waits over the dimmed field`() {
        val working = AskJob("alice-uuid", "What did Alice follow?", boundary, "A book", AskAnswerer.OPENAI).also {
            it.state = AskJob.State.Working(AskPhase.Thinking)
        }
        show(working, highlight = rabbit, question = "Who is this?")
        assertEquals(1, count("ask.highlight.strip"))
        compose.onNodeWithTag("ask.send").assertIsNotEnabled()
        assertTrue(sent.isEmpty())
    }

    /** Finding 6: TalkBack hears the passage a question was about, on the latest turn and the earlier ones. */
    @Test
    fun `a question about a passage is said with the passage`() {
        val earlier = listOf(AskJob.Exchange("Who is this?", answer("The White Rabbit."), rabbit))
        show(answered(question = "Why is he late?", highlight = null, earlier = earlier), highlight = null)
        compose.onNode(hasContentDescription(AskAICopy.sheetYouAsked("Who is this?", about = rabbit.text))).assertExists()
        compose.onNode(hasContentDescription("pink eyes", substring = true)).assertExists()
        // A question with no passage is said as it always was.
        compose.onNode(hasContentDescription(AskAICopy.sheetYouAsked("Why is he late?"))).assertExists()
        assertEquals(1, count("ask.question.highlighted"))

        show(answered(), highlight = null)
        compose.onNode(hasContentDescription(AskAICopy.sheetYouAsked("Who is this?", about = rabbit.text))).assertExists()
        assertEquals("Selected text: ${rabbit.text}\nYou asked: Who is this?", AskAICopy.sheetYouAsked("Who is this?", about = rabbit.text))
    }

    private fun quoteTaps(): Int = compose.onAllNodes(
        hasClickAction() and hasAnyAncestor(hasTestTag("ask.question.highlighted")),
        useUnmergedTree = true,
    ).fetchSemanticsNodes().size

    /**
     * Finding 8: whether a quote opens is measured. Swift opened only a quote
     * over 90 characters, so an 85-character one cut short on a narrow phone
     * could not be read whole.
     */
    @Test
    @Config(qualifiers = "w320dp-h700dp-xxhdpi")
    fun `a quote cut short opens on a tap, however few its characters, and a short one does not`() {
        val narrowLong = AskHighlight(
            "Extraordinarily unaccountable circumstances notwithstanding, disappointment overwhelmed.",
            spineIndex = 2, end = 1_200,
        )
        assertTrue("at most Swift's 90", narrowLong.text.length <= 90)
        show(answered(highlight = narrowLong), highlight = null)
        assertEquals("cut short, it opens", 1, quoteTaps())
        assertEquals(0, count("ask.highlight.expanded"))
        compose.onNode(hasClickAction() and hasAnyAncestor(hasTestTag("ask.question.highlighted")), useUnmergedTree = true).performClick()
        compose.waitForIdle()
        assertEquals(1, count("ask.highlight.expanded"))

        show(answered(highlight = AskHighlight("White Rabbit", spineIndex = 2, end = 1_200)), highlight = null)
        assertEquals("whole, there is nothing to open", 0, quoteTaps())
    }
}
