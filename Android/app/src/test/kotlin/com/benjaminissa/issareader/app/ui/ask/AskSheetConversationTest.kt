package com.benjaminissa.issareader.app.ui.ask

import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.remember
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.input.key.Key
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.semantics.getOrNull
import androidx.compose.ui.test.assertIsEnabled
import androidx.compose.ui.test.assertIsNotEnabled
import androidx.compose.ui.test.getBoundsInRoot
import androidx.compose.ui.test.hasAnyAncestor
import androidx.compose.ui.test.hasContentDescription
import androidx.compose.ui.test.hasTestTag
import androidx.compose.ui.test.hasText
import androidx.compose.ui.test.junit4.createComposeRule
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performImeAction
import androidx.compose.ui.test.performKeyInput
import androidx.compose.ui.test.performScrollTo
import androidx.compose.ui.test.pressKey
import androidx.compose.ui.test.withKeyDown
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.unit.height
import com.benjaminissa.issareader.app.ask.AskAICopy
import com.benjaminissa.issareader.app.ask.AskDefaults
import com.benjaminissa.issareader.app.ask.AskHarness
import com.benjaminissa.issareader.app.ask.AskJob
import com.benjaminissa.issareader.ask.AskAnswer
import com.benjaminissa.issareader.ask.AskAnswerer
import com.benjaminissa.issareader.ask.AskEngine
import com.benjaminissa.issareader.ask.AskFailure
import com.benjaminissa.issareader.ask.AskIndexStore
import com.benjaminissa.issareader.ask.AskPhase
import com.benjaminissa.issareader.ask.AskSource
import com.benjaminissa.issareader.ask.AskThread
import com.benjaminissa.issareader.ask.Passage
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
import kotlin.math.abs

/**
 * The Ask sheet as a conversation (1.10.0): the field and Send pinned at the
 * foot in every state, what Send does and what the field says it will do, the
 * earlier turns above the latest, and the tags that name one thing on screen.
 */
@RunWith(RobolectricTestRunner::class)
@Config(qualifiers = "w402dp-h874dp-xxhdpi")
class AskSheetConversationTest {
    @get:Rule val compose = createComposeRule()

    private val directory = AskHarness.temporaryDirectory()
    private val boundary = ReadingBoundary(spineIndex = 2, charOffset = 4_000, chapterTitle = "Chapter I", pageNumber = 6)
    private val sent = mutableListOf<String>()
    private val opened = mutableListOf<Passage>()

    @After
    fun tearDown() {
        directory.deleteRecursively()
    }

    /** An engine whose conversation has an answer in it: what makes a job take follow-ups. */
    private fun conversing(): AskEngine = AskEngine(
        ScriptedAnswerModel(contextSize = 200_000, runsItsOwnToolLoop = true),
        AskIndexStore(directory),
        thread = AskThread().apply { markSeeded() },
    )

    private fun source(ordinal: Int, text: String) = AskSource(
        ordinal = ordinal,
        passage = Passage(spineIndex = 2, ordinal = ordinal, start = ordinal * 400, end = ordinal * 400 + text.length, words = 12, text = text),
        priority = ordinal,
    )

    private fun answer(text: String, sources: List<AskSource> = listOf(source(1, "It was the White Rabbit, trotting slowly back again."))) =
        AskAnswer(text = text, citations = sources.map { it.ordinal }, notYetRevealed = false, origin = AskAnswer.Origin.MODEL, sources = sources)

    /** A conversation of [turns] answered exchanges, the last one the job's own state. */
    private fun conversation(turns: Int, answerer: AskAnswerer = AskAnswerer.OPENAI, engine: AskEngine? = conversing()): AskJob {
        val earlier = (1 until turns).map { AskJob.Exchange("Question $it?", answer("Answer $it.")) }
        return AskJob("alice-uuid", "Question $turns?", boundary, "A book", answerer, earlier = earlier, engine = engine).also {
            it.state = AskJob.State.Answered(answer("Answer $turns."))
        }
    }

    private fun choice(places: List<AskAnswerer> = listOf(AskAnswerer.OPENAI, AskAnswerer.DEVICE)) = AskAnswererChoice(
        choices = places,
        chosen = places.first(),
        default = places.first(),
        title = { AskDefaults.choiceTitle(it, noun = "phone") },
        band = AskDisclosure.caption(places.first(), noun = "phone"),
        onChoose = {},
        noun = "phone",
    )

    /** What the sheet is showing: set once, then changed, as a compose rule allows one `setContent`. */
    private data class Shown(val job: AskJob?, val question: String, val places: List<AskAnswerer>, val notice: String?)

    private var shown by mutableStateOf<Shown?>(null)
    private var contentSet = false
    private val actions = recording()

    private fun show(
        job: AskJob?,
        initialQuestion: String = "",
        places: List<AskAnswerer> = listOf(AskAnswerer.OPENAI, AskAnswerer.DEVICE),
        notice: String? = null,
    ) {
        shown = Shown(job, initialQuestion, places, notice)
        if (!contentSet) {
            contentSet = true
            compose.setContent {
                val current = shown ?: return@setContent
                key(current) {
                    var question by remember { mutableStateOf(current.question) }
                    IssaTheme(darkTheme = false) {
                        AskSheetContent(
                            notice = current.notice,
                            isReady = current.notice == null,
                            job = current.job,
                            chips = listOf("Who is the White Rabbit?"),
                            question = question,
                            onQuestionChange = { question = it },
                            isStillOpening = false,
                            actions = actions,
                            focusesField = false,
                            answererChoice = choice(current.places),
                        )
                    }
                }
            }
        }
        compose.waitForIdle()
    }

    /** Every way a question can leave the sheet, recorded by name. */
    private fun recording() = AskSheetActions(
        send = { sent += "send:$it"; true },
        followUp = { sent += "followUp:$it"; true },
        askAnew = { sent += "askAnew:$it"; true },
        askAt = { text, place -> sent += "askAt:${place.rawValue}:$text"; true },
        tryAgain = { sent += "tryAgain:${it.question}" },
        askAnother = { sent += "askAnother" },
        answerOnDevice = { sent += "device:$it" },
        cancel = { sent += "cancel" },
        openSource = { opened += it.passage },
    )

    private fun placeholder(text: String) = compose.onNode(hasText(text) and hasAnyAncestor(hasTestTag("ask.field")), useUnmergedTree = true)

    private fun count(tag: String): Int = compose.onAllNodes(hasTestTag(tag), useUnmergedTree = true).fetchSemanticsNodes().size

    // The field

    @Test
    fun `the field and Send are there in every state, Send dimmed until there is text`() {
        for (job in listOf(
            null,
            conversation(1),
            AskJob("alice-uuid", "Why?", boundary, "A book", AskAnswerer.OPENAI).also { it.state = AskJob.State.Working(AskPhase.Thinking) },
            AskJob("alice-uuid", "Why?", boundary, "A book", AskAnswerer.OPENAI).also { it.state = AskJob.State.Failed(AskFailure.Busy) },
        )) {
            show(job)
            assertEquals("${job?.state}", 1, count("ask.field"))
            assertEquals(1, count("ask.send"))
            compose.onNodeWithTag("ask.send").assertIsNotEnabled()
        }
    }

    /** One line, then as many as the question takes, up to six; Send at the foot of it throughout. */
    @Test
    fun `the field grows with the question to six lines, and Send stays at its foot`() {
        fun height(lines: Int): Float {
            show(job = null, initialQuestion = List(lines) { "Line ${it + 1} of the question" }.joinToString("\n"))
            val field = compose.onNodeWithTag("ask.field").getBoundsInRoot()
            val send = compose.onNodeWithTag("ask.send").getBoundsInRoot()
            // Beside a single line, which stands in the middle; at the foot of more.
            assertTrue("Send leaves the foot of $lines lines: $send by $field", abs(send.bottom.value - field.bottom.value) <= if (lines == 1) 8f else 1f)
            return field.height.value
        }
        val heights = (1..8).associateWith(::height)
        for (lines in 2..6) assertTrue("$heights", heights.getValue(lines) > heights.getValue(lines - 1) + 10f)
        assertEquals("six is the most: it scrolls after that", heights.getValue(6), heights.getValue(8), 0.5f)
    }

    @Test
    fun `Return on a real keyboard sends, and with Shift starts a new line`() {
        show(job = null, initialQuestion = "Who is the Queen?")
        val field = compose.onNodeWithTag("ask.field")
        field.performClick()
        compose.waitForIdle()
        fun words() = field.fetchSemanticsNode().config.getOrNull(SemanticsProperties.EditableText)?.text.orEmpty()

        field.performKeyInput { withKeyDown(Key.ShiftLeft) { pressKey(Key.Enter) } }
        compose.waitForIdle()
        assertEquals("a new line", 1, words().count { it == '\n' })
        assertEquals("nothing sent yet", emptyList<String>(), sent)

        val asked = words().trim()
        field.performKeyInput { pressKey(Key.Enter) }
        compose.waitForIdle()
        assertEquals("sent once, and as it was", listOf("send:$asked"), sent)
    }

    @Test
    fun `a new question says so, and Send and the keyboard's Send ask at the selector's place`() {
        show(job = null, initialQuestion = "Who is the Queen?")
        placeholder(AskAICopy.SHEET_FIELD_NEW).assertDoesNotExist()
        compose.onNodeWithTag("ask.send").assertIsEnabled()
        compose.onNode(hasTestTag("ask.send") and hasContentDescription(AskAICopy.SHEET_SEND)).assertExists()
        compose.onNodeWithTag("ask.send").performClick()
        assertEquals(listOf("send:Who is the Queen?"), sent)
        // The keyboard's own action is Send, and does the same.
        val action = compose.onNodeWithTag("ask.field").fetchSemanticsNode().config.getOrNull(SemanticsProperties.ImeAction)
        assertEquals(ImeAction.Send, action)
        compose.onNodeWithTag("ask.field").performImeAction()
        assertEquals(2, sent.size)

        show(job = null)
        placeholder(AskAICopy.SHEET_FIELD_NEW).assertExists()
    }

    @Test
    fun `a conversation that takes follow-ups says so, and Send follows up`() {
        show(conversation(2), initialQuestion = "And then?")
        compose.onNode(hasTestTag("ask.send") and hasContentDescription(AskAICopy.SHEET_SEND_FOLLOW_UP)).assertExists()
        compose.onNodeWithTag("ask.send").performClick()
        assertEquals(listOf("followUp:And then?"), sent)

        show(conversation(2))
        placeholder(AskAICopy.SHEET_FIELD_FOLLOW_UP).assertExists()
    }

    @Test
    fun `Gemini Nano's answer, a place switched off, or a conversation with no engine asks a new question`() {
        val cases = listOf(
            conversation(1, answerer = AskAnswerer.DEVICE, engine = null) to listOf(AskAnswerer.OPENAI, AskAnswerer.DEVICE),
            conversation(2) to listOf(AskAnswerer.DEVICE),
            conversation(1, engine = null) to listOf(AskAnswerer.OPENAI, AskAnswerer.DEVICE),
        )
        for ((job, places) in cases) {
            sent.clear()
            show(job, places = places)
            placeholder(AskAICopy.SHEET_FIELD_ANOTHER).assertExists()
            show(job, initialQuestion = "Who is the Duchess?", places = places)
            compose.onNodeWithTag("ask.send").performClick()
            assertEquals(listOf("askAnew:Who is the Duchess?"), sent)
        }
    }

    @Test
    fun `while an answer is worked out the field waits, and the turn can be cancelled`() {
        val working = AskJob("alice-uuid", "Why?", boundary, "A book", AskAnswerer.OPENAI, engine = conversing()).also {
            it.state = AskJob.State.Working(AskPhase.Thinking)
        }
        show(working, initialQuestion = "Something else")
        compose.onNodeWithTag("ask.send").assertIsNotEnabled()
        compose.onNodeWithTag("ask.field").assertIsNotEnabled()
        compose.onNodeWithText(AskAICopy.SHEET_WORKING_NOTE).assertExists()
        compose.onNodeWithTag("ask.cancel").performClick()
        assertEquals(listOf("cancel"), sent)
    }

    @Test
    fun `waiting, the field promises a follow-up only where there is a conversation`() {
        val device = AskJob("alice-uuid", "Who hurried past?", boundary, "A book", AskAnswerer.DEVICE).also {
            it.state = AskJob.State.Working(AskPhase.Thinking)
        }
        show(device)
        placeholder(AskAICopy.SHEET_FIELD_ANOTHER).assertExists()
        placeholder(AskAICopy.SHEET_FIELD_FOLLOW_UP).assertDoesNotExist()

        val provider = AskJob("alice-uuid", "Why?", boundary, "A book", AskAnswerer.OPENAI, engine = conversing()).also {
            it.state = AskJob.State.Working(AskPhase.Thinking)
        }
        show(provider)
        placeholder(AskAICopy.SHEET_FIELD_FOLLOW_UP).assertExists()
    }

    @Test
    fun `a notice has no field`() {
        show(job = null, notice = "Gemini Nano is still downloading.")
        assertEquals(0, count("ask.field"))
        assertEquals(0, count("ask.send"))
    }

    // The turns

    @Test
    fun `earlier turns sit above the latest, their sources closed, and the answer's tags name the latest alone`() {
        show(conversation(3))
        // Each question in its bubble, said as the reader's.
        for (turn in 1..3) {
            compose.onNode(hasContentDescription(AskAICopy.sheetYouAsked("Question $turn?"))).assertExists()
            compose.onNodeWithText("Answer $turn.", useUnmergedTree = true).assertExists()
        }
        assertEquals(1, count("ask.answer"))
        assertEquals(1, count("ask.sources"))
        compose.onNode(hasTestTag("ask.answer") and hasText("Answer 3.")).assertExists()
        assertEquals(2, count("ask.turn.earlier"))
        assertEquals(2, count("ask.sources.earlier"))
        // The latest answer's first source is open; the earlier ones' are closed.
        assertEquals(1, count("ask.source.open"))
        compose.onNode(hasTestTag("ask.source.open") and hasAnyAncestor(hasTestTag("ask.turn.latest")), useUnmergedTree = true).assertExists()
        // The footnote and the actions belong to the latest only.
        assertEquals(1, count("ask.askAnother"))
    }

    /**
     * CLAUDE.md: a per-row action is tested on rows other than the first, and
     * by identity. Each earlier turn cites a source of its own; opening the
     * middle one's and the last one's reaches that turn's passage — not the
     * first turn's, and not the latest answer's.
     */
    @Test
    fun `an earlier turn's source opens that turn's passage, on the middle and last turns`() {
        val turnSources = (1..3).map { source(10 + it, "Turn $it's own passage, about the rabbit-hole and the hall.") }
        val earlier = turnSources.mapIndexed { index, cited -> AskJob.Exchange("Question ${index + 1}?", answer("Answer ${index + 1}.", listOf(cited))) }
        val latest = source(1, "The latest answer's passage.")
        val job = AskJob("alice-uuid", "Question 4?", boundary, "A book", AskAnswerer.OPENAI, earlier = earlier, engine = conversing()).also {
            it.state = AskJob.State.Answered(answer("Answer 4.", listOf(latest)))
        }
        show(job)

        fun openFromEarlierTurn(cited: AskSource) {
            compose.onNode(hasContentDescription("Source ${cited.ordinal}")).performScrollTo().performClick()
            compose.waitForIdle()
            compose.onNode(hasTestTag("ask.source.open") and hasAnyAncestor(hasTestTag("ask.sources.earlier")), useUnmergedTree = true)
                .performScrollTo()
                .performClick()
            // Closed again, so the next turn's card is the only earlier one open.
            compose.onNode(hasContentDescription("Source ${cited.ordinal}")).performScrollTo().performClick()
            compose.waitForIdle()
        }

        openFromEarlierTurn(turnSources[1])
        assertEquals("the middle turn's own passage", listOf(turnSources[1].passage), opened)
        openFromEarlierTurn(turnSources[2])
        assertEquals("the last earlier turn's own passage", listOf(turnSources[1].passage, turnSources[2].passage), opened)
        assertTrue("never the first turn's", turnSources[0].passage !in opened)
        assertTrue("never the latest answer's", latest.passage !in opened)
    }

    @Test
    fun `Ask another throws the conversation away`() {
        show(conversation(2))
        compose.onNodeWithTag("ask.askAnother").performClick()
        assertEquals(listOf("askAnother"), sent)
    }

    @Test
    fun `a full conversation and one at its limit say why the field starts anew`() {
        val full = conversation(2, engine = AskEngine(
            ScriptedAnswerModel(contextSize = 200_000, runsItsOwnToolLoop = true),
            AskIndexStore(directory),
            thread = AskThread().apply { markSeeded(); markFull() },
        ))
        show(full)
        compose.onNodeWithTag("ask.conversationFull").assertExists()
        placeholder(AskAICopy.SHEET_FIELD_ANOTHER).assertExists()

        show(conversation(AskJob.FOLLOW_UP_LIMIT + 1))
        compose.onNodeWithTag("ask.followUpLimit").assertExists()
        compose.onNode(hasTestTag("ask.followUpLimit") and hasText(AskAICopy.SHEET_FOLLOW_UP_LIMIT)).assertExists()
        placeholder(AskAICopy.SHEET_FIELD_ANOTHER).assertExists()
    }

    // A follow-up that failed

    @Test
    fun `a failed follow-up is tried again as a follow-up, or asked on this phone as a new question`() {
        val failed = AskJob("alice-uuid", "Why was he late?", boundary, "A book", AskAnswerer.OPENAI,
            earlier = listOf(AskJob.Exchange("Who hurried past?", answer("The White Rabbit."))), engine = conversing(),
        ).also { it.state = AskJob.State.Failed(AskFailure.ProviderUnreachable) }
        show(failed)
        compose.onNodeWithTag("ask.failureMessage").assertExists()
        // Still a conversation: a failed follow-up can be asked past.
        placeholder(AskAICopy.SHEET_FIELD_FOLLOW_UP).assertExists()
        compose.onNodeWithTag("ask.tryAgain").performClick()
        compose.onNode(hasTestTag("ask.answerOnDevice") and hasText(AskAICopy.sheetAskOnDeviceInstead())).performClick()
        compose.onNodeWithTag("ask.askAnother").performClick()
        assertEquals(listOf("tryAgain:Why was he late?", "device:Why was he late?", "askAnother"), sent)
        // No second Done.
        assertEquals(0, compose.onAllNodes(hasText("Done") and hasAnyAncestor(hasTestTag("ask.turn.latest"))).fetchSemanticsNodes().size)
    }

    @Test
    fun `a first question that failed is tried again where it was asked, and answered on this phone`() {
        val failed = AskJob("alice-uuid", "Who hurried past?", boundary, "A book", AskAnswerer.ANTHROPIC).also {
            it.state = AskJob.State.Failed(AskFailure.RateLimited)
        }
        show(failed, places = listOf(AskAnswerer.ANTHROPIC, AskAnswerer.DEVICE))
        compose.onNodeWithTag("ask.tryAgain").performClick()
        compose.onNode(hasTestTag("ask.answerOnDevice") and hasText(AskAICopy.sheetAnswerOnDevice())).performClick()
        assertEquals(listOf("tryAgain:Who hurried past?", "device:Who hurried past?"), sent)
        assertEquals("no Ask another under a first question", 0, count("ask.askAnother"))
    }

    /** Try again is the failed question's own: what the reader has typed since stays in the field. */
    @Test
    fun `a typed draft survives Try again`() {
        val failed = AskJob("alice-uuid", "Why was he late?", boundary, "A book", AskAnswerer.OPENAI,
            earlier = listOf(AskJob.Exchange("Who hurried past?", answer("The White Rabbit."))), engine = conversing(),
        ).also { it.state = AskJob.State.Failed(AskFailure.ProviderUnreachable) }
        show(failed, initialQuestion = "And where did he go?")
        compose.onNodeWithTag("ask.tryAgain").performClick()
        assertEquals("not a follow-up or a new question from the field", listOf("tryAgain:Why was he late?"), sent)
        compose.onNode(hasTestTag("ask.field") and hasText("And where did he go?")).assertExists()
    }

    @Test
    fun `a follow-up the window could not hold offers a new chat`() {
        val full = AskJob("alice-uuid", "And the rest?", boundary, "A book", AskAnswerer.OPENAI,
            earlier = listOf(AskJob.Exchange("Who hurried past?", answer("The White Rabbit."))), engine = conversing(),
        ).also { it.state = AskJob.State.Failed(AskFailure.TooMuchContext) }
        show(full)
        compose.onNode(hasTestTag("ask.conversationFull") and hasText(AskAICopy.SHEET_MEMORY_FULL_FAILURE)).assertExists()
        placeholder(AskAICopy.SHEET_FIELD_ANOTHER).assertExists()
        compose.onNodeWithTag("ask.newChatFromFull").performClick()
        assertEquals(listOf("askAt:openai:And the rest?"), sent)
        assertTrue(count("ask.tryAgain") == 0)
    }
}
