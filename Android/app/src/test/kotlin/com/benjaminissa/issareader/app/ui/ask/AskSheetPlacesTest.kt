package com.benjaminissa.issareader.app.ui.ask

import androidx.compose.ui.test.hasAnyAncestor
import androidx.compose.ui.test.hasTestTag
import androidx.compose.ui.test.hasText
import androidx.compose.ui.test.junit4.createComposeRule
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import com.benjaminissa.issareader.app.ask.AskAICopy
import com.benjaminissa.issareader.app.ask.AskDefaults
import com.benjaminissa.issareader.app.ask.AskJob
import com.benjaminissa.issareader.ask.AskAnswerer
import com.benjaminissa.issareader.ask.AskPhase
import com.benjaminissa.issareader.ask.ReadingBoundary
import com.benjaminissa.issareader.ui.IssaTheme
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

/**
 * The Ask sheet's places: a menu wherever more than one is on, the default
 * first and marked, the way to Ask AI's page under them; the band that says
 * what the chosen place is sent; and the set-up prompt, in the compose state
 * only.
 */
@RunWith(RobolectricTestRunner::class)
@Config(qualifiers = "w402dp-h874dp-xxhdpi")
class AskSheetPlacesTest {
    @get:Rule val compose = createComposeRule()

    private val chosen = mutableListOf<AskAnswerer>()
    private var settingsOpened = 0
    private var setUps = 0
    private var dismissals = 0

    private fun choice(places: List<AskAnswerer>, current: AskAnswerer, default: AskAnswerer?, chatGptPlan: Boolean = false) = AskAnswererChoice(
        choices = places,
        chosen = current,
        default = default,
        title = { AskDefaults.choiceTitle(it, if (it == AskAnswerer.OPENAI) "GPT-6.2 Sol" else null, noun = "phone") },
        band = AskDisclosure.caption(current, chatGptPlan = chatGptPlan, noun = "phone"),
        onChoose = { chosen += it },
        onOpenSettings = { settingsOpened += 1 },
        noun = "phone",
    )

    private fun show(choice: AskAnswererChoice, job: AskJob? = null, nudge: Boolean = false) {
        compose.setContent {
            IssaTheme(darkTheme = false) {
                AskSheetContent(
                    notice = null,
                    isReady = true,
                    job = job,
                    chips = emptyList(),
                    question = "",
                    onQuestionChange = {},
                    isStillOpening = false,
                    actions = AskSheetActions(),
                    focusesField = false,
                    answererChoice = choice,
                    setupNudge = if (nudge) SetupNudge(onSetUp = { setUps += 1 }, onDismiss = { dismissals += 1 }) else null,
                )
            }
        }
        compose.waitForIdle()
    }

    @Test
    fun `one place is no menu, only the band that says nothing leaves`() {
        show(choice(listOf(AskAnswerer.DEVICE), AskAnswerer.DEVICE, AskAnswerer.DEVICE))
        compose.onNodeWithTag("ask.answerer").assertDoesNotExist()
        compose.onNodeWithText(AskAICopy.bandDevice("phone")).assertExists()
        compose.onNodeWithText(AskAICopy.LABEL_QUESTION).assertDoesNotExist()
    }

    @Test
    fun `the menu lists the default first and marked, then the rest, then Ask AI Settings`() {
        show(choice(listOf(AskAnswerer.OPENAI, AskAnswerer.DEVICE, AskAnswerer.ANTHROPIC), AskAnswerer.OPENAI, AskAnswerer.OPENAI, chatGptPlan = true))
        // The face names the place, and the band what it is sent.
        compose.onNode(hasTestTag("ask.answerer") and hasText("OpenAI", substring = true)).assertExists()
        compose.onNodeWithText(AskAICopy.CAPTION_CHATGPT).assertExists()

        compose.onNodeWithTag("ask.answerer").performClick()
        compose.onNodeWithText("OpenAI · GPT-6.2 Sol").assertExists()
        compose.onNode(hasText(AskAICopy.MENU_DEFAULT_SUB) and hasAnyAncestor(hasTestTag("ask.answerer.openai")), useUnmergedTree = true).assertExists()
        compose.onNode(hasText(AskAICopy.MENU_DEFAULT_SUB) and hasAnyAncestor(hasTestTag("ask.answerer.anthropic")), useUnmergedTree = true).assertDoesNotExist()

        // The last place, by identity.
        compose.onNodeWithTag("ask.answerer.anthropic").performClick()
        assertEquals(listOf(AskAnswerer.ANTHROPIC), chosen)

        compose.onNodeWithTag("ask.answerer").performClick()
        compose.onNodeWithText(AskAICopy.MENU_SETTINGS).performClick()
        assertEquals(1, settingsOpened)
    }

    @Test
    fun `the set-up prompt sits in the compose state, and Set Up and Not now each do their own`() {
        show(choice(listOf(AskAnswerer.DEVICE), AskAnswerer.DEVICE, AskAnswerer.DEVICE), nudge = true)
        compose.onNodeWithText(AskAICopy.NUDGE_TITLE).assertExists()
        compose.onNodeWithText(AskAICopy.NUDGE_BODY).assertExists()
        compose.onNodeWithTag("ask.setupNudge.setUp").performClick()
        assertEquals(1, setUps)
        compose.onNodeWithTag("ask.setupNudge.close").performClick()
        assertEquals(1, dismissals)
        assertTrue("the close button says what it does", compose.onAllNodes(androidx.compose.ui.test.hasContentDescription(AskAICopy.NUDGE_CLOSE)).fetchSemanticsNodes().isNotEmpty())
    }

    @Test
    fun `never while a question is working`() {
        val job = AskJob("uuid", "Who is Alice?", ReadingBoundary(spineIndex = 2, charOffset = 4_000, chapterTitle = "Chapter I", pageNumber = 6), "A book")
        job.state = AskJob.State.Working(AskPhase.Retrieving)
        show(choice(listOf(AskAnswerer.DEVICE), AskAnswerer.DEVICE, AskAnswerer.DEVICE), job = job, nudge = true)
        compose.onNodeWithText(AskAICopy.NUDGE_TITLE).assertDoesNotExist()
    }
}
