package com.benjaminissa.issareader.app.ui.ask

import android.provider.Settings
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.semantics.getOrNull
import androidx.compose.ui.test.assertCountEquals
import androidx.compose.ui.test.assertIsEnabled
import androidx.compose.ui.test.assertIsNotEnabled
import androidx.compose.ui.test.hasTestTag
import androidx.compose.ui.test.junit4.createComposeRule
import androidx.compose.ui.test.onAllNodesWithTag
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performImeAction
import androidx.compose.ui.test.performScrollTo
import androidx.compose.ui.test.performTextInput
import com.benjaminissa.issareader.app.ask.AskAICopy
import com.benjaminissa.issareader.app.ask.AskDefaults
import com.benjaminissa.issareader.app.ask.AskHarness
import com.benjaminissa.issareader.app.ask.AskJob
import com.benjaminissa.issareader.app.ask.AskSeriesDownloadPhase
import com.benjaminissa.issareader.app.ask.AskVoiceSession
import com.benjaminissa.issareader.ask.AskAnswer
import com.benjaminissa.issareader.ask.AskAnswerer
import com.benjaminissa.issareader.ask.AskEngine
import com.benjaminissa.issareader.ask.AskIndexStore
import com.benjaminissa.issareader.ask.AskPhase
import com.benjaminissa.issareader.ask.AskScope
import com.benjaminissa.issareader.ask.AskSource
import com.benjaminissa.issareader.ask.AskThread
import com.benjaminissa.issareader.ask.AskVoiceAlternative
import com.benjaminissa.issareader.ask.BookSource
import com.benjaminissa.issareader.ask.Passage
import com.benjaminissa.issareader.ask.ProviderKind
import com.benjaminissa.issareader.ask.ReadingBoundary
import com.benjaminissa.issareader.ask.ScriptedAnswerModel
import com.benjaminissa.issareader.testing.Fixtures
import com.benjaminissa.issareader.ui.IssaTheme
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

/**
 * What 1.11.0 added to the Ask sheet, as it is drawn and pressed: the series'
 * second send button, its caption and its download card, where an excerpt
 * from an earlier book can be opened, and Ask by voice — the microphone, what
 * is heard, the correction and the banner. Android's own: Swift's sheet has
 * no view tests, and each of these has a wrong way to be wired that only
 * pressing it shows.
 */
@RunWith(RobolectricTestRunner::class)
@Config(qualifiers = "w402dp-h874dp-xxhdpi")
class AskSheetSeriesVoiceTest {
    @get:Rule val compose = createComposeRule()

    private val directory = AskHarness.temporaryDirectory()
    private val boundary = ReadingBoundary(spineIndex = 2, charOffset = 4_000, chapterTitle = "Chapter I", pageNumber = 6)

    /** Everything a control did, in order, by name. */
    private val did = mutableListOf<String>()

    @After
    fun tearDown() {
        directory.deleteRecursively()
    }

    private fun actions(canOpen: (AskSource, AskScope?) -> Boolean = { _, _ -> true }) = AskSheetActions(
        send = {
            did += "send:$it"
            true
        },
        sendSeries = {
            did += "sendSeries:$it"
            true
        },
        followUp = {
            did += "followUp:$it"
            true
        },
        askAnew = {
            did += "askAnew:$it"
            true
        },
        sourceTitle = { "Chapter I" },
        canOpenSource = canOpen,
        openSource = { did += "open:${it.passage.bookUuid}:${it.ordinal}" },
    )

    private fun choice(place: AskAnswerer = AskAnswerer.OPENAI) = AskAnswererChoice(
        choices = listOf(AskAnswerer.OPENAI, AskAnswerer.DEVICE),
        chosen = place,
        default = place,
        title = { AskDefaults.choiceTitle(it, noun = "phone") },
        band = AskDisclosure.caption(place, noun = "phone"),
        onChoose = {},
        noun = "phone",
    )

    private data class Shown(
        val job: AskJob?,
        val question: String,
        val series: AskSeriesView?,
        val voice: AskVoiceView?,
        val nudge: Boolean,
        val actions: AskSheetActions,
    )

    private var shown by mutableStateOf<Shown?>(null)
    private var contentSet = false

    private fun show(
        job: AskJob? = null,
        question: String = "",
        series: AskSeriesView? = null,
        voice: AskVoiceView? = null,
        nudge: Boolean = false,
        actions: AskSheetActions = actions(),
    ) {
        shown = Shown(job, question, series, voice, nudge, actions)
        if (!contentSet) {
            contentSet = true
            compose.setContent {
                val current = shown ?: return@setContent
                key(current) {
                    var text by remember { mutableStateOf(current.question) }
                    IssaTheme(darkTheme = false) {
                        AskSheetContent(
                            notice = null,
                            isReady = true,
                            job = current.job,
                            chips = listOf("Who is the White Rabbit?"),
                            question = text,
                            onQuestionChange = { text = it },
                            isStillOpening = false,
                            actions = current.actions,
                            focusesField = false,
                            answererChoice = choice(),
                            setupNudge = if (current.nudge) SetupNudge({ did += "nudge" }, {}) else null,
                            series = current.series,
                            voice = current.voice,
                        )
                    }
                }
            }
        }
        compose.waitForIdle()
    }

    private fun exists(tag: String): Boolean = compose.onAllNodes(hasTestTag(tag), useUnmergedTree = true).fetchSemanticsNodes().isNotEmpty()

    private fun spoken(tag: String): String? =
        compose.onNodeWithTag(tag, useUnmergedTree = true).fetchSemanticsNode().config.getOrNull(SemanticsProperties.ContentDescription)?.firstOrNull()

    private fun textOf(tag: String): String =
        compose.onNodeWithTag(tag, useUnmergedTree = true).fetchSemanticsNode().config.getOrNull(SemanticsProperties.Text)?.joinToString("") { it.text }.orEmpty()

    private val series = AskSeriesView(
        buttonTitle = "Ask Books 1–3",
        caption = "Series searches Books 1–2 and sends excerpts from them alongside this book up to here.",
    )

    // The series

    @Test
    fun `with the earlier books on the phone Send is two buttons, each sending where it says`() {
        show(series = series)
        compose.onAllNodesWithTag("ask.send").assertCountEquals(1)
        compose.onNodeWithTag("ask.send").assertIsNotEnabled()
        compose.onNodeWithTag("ask.sendSeries").assertIsNotEnabled()
        compose.onNodeWithText("Ask Books 1–3").assertExists()
        assertEquals(series.caption, textOf("ask.seriesCaption"))

        compose.onNodeWithTag("ask.field").performTextInput("What does Maren want?")
        compose.waitForIdle()
        // The series, by name: the second of the two buttons, not the first.
        compose.onNodeWithTag("ask.sendSeries").assertIsEnabled().performClick()
        compose.onNodeWithTag("ask.send").assertIsEnabled().performClick()
        // And the keyboard's Send takes the series with it, as the iPhone's Return does.
        compose.onNodeWithTag("ask.field").performImeAction()
        compose.waitForIdle()
        assertEquals(
            listOf("sendSeries:What does Maren want?", "send:What does Maren want?", "sendSeries:What does Maren want?"),
            did,
        )
    }

    @Test
    fun `a chip asks about this book alone`() {
        show(series = series)
        compose.onNodeWithText("Who is the White Rabbit?").performClick()
        compose.waitForIdle()
        assertEquals(listOf("send:Who is the White Rabbit?"), did)
    }

    /**
     * The band under "Answer with" speaks for the book that is open: it names
     * the earlier books where the series' button is drawn, and only there —
     * the button and the label cannot disagree about what a question may send.
     */
    @Test
    fun `the band names the earlier books where the series' button is, and nowhere else`() {
        fun labelled() = compose.onAllNodes(androidx.compose.ui.test.hasText(AskAICopy.LABEL_EARLIER_BOOKS), useUnmergedTree = true).fetchSemanticsNodes().size
        val heading = AskAICopy.captionKey(ProviderKind.OPENAI)

        show(series = series)
        assertTrue(exists("ask.sendSeries"))
        assertEquals(1, labelled())
        assertEquals("$heading: Your question, The book so far, Earlier books, if you ask across the series", spoken("ask.answerer.caption"))

        // No earlier book on the phone: one Send, and the two things it sends.
        show(series = AskSeriesView(buttonTitle = null, caption = null))
        assertFalse(exists("ask.sendSeries"))
        assertEquals(0, labelled())
        assertEquals("$heading: Your question, The book so far", spoken("ask.answerer.caption"))

        // Only the card that offers to download them: still nothing to send.
        show(
            series = AskSeriesView(
                card = AskSeriesCardView(
                    AskSeriesDownloadPhase.Offer(
                        title = AskAICopy.SERIES_DOWNLOAD_ALL_TITLE,
                        detail = "Books 1–2 · 4.1 MB",
                        a11yLabel = AskAICopy.seriesDownloadAll("Books 1–2"),
                    ),
                ),
            ),
        )
        assertTrue(exists("ask.seriesDownloadCard"))
        assertEquals(0, labelled())

        // And with no series at all.
        show()
        assertEquals(0, labelled())
        assertEquals("$heading: Your question, The book so far", spoken("ask.answerer.caption"))
    }

    @Test
    fun `without earlier books to take, or with the phone's own model chosen, there is one Send and no caption`() {
        show(series = AskSeriesView(buttonTitle = null, caption = null), question = "Who is Maren?")
        assertFalse(exists("ask.sendSeries"))
        assertFalse(exists("ask.seriesCaption"))
        compose.onNodeWithTag("ask.send").assertIsEnabled().performClick()
        compose.onNodeWithTag("ask.field").performImeAction()
        compose.waitForIdle()
        assertEquals(listOf("send:Who is Maren?", "send:Who is Maren?"), did)
    }

    private fun conversing(): AskEngine = AskEngine(
        ScriptedAnswerModel(contextSize = 200_000, runsItsOwnToolLoop = true),
        AskIndexStore(directory),
        thread = AskThread().apply { markSeeded() },
    )

    private fun excerpt(ordinal: Int, bookUuid: String, text: String) = AskSource(
        ordinal = ordinal,
        passage = Passage(spineIndex = 2, ordinal = ordinal, start = ordinal * 400, end = ordinal * 400 + text.length, words = 6, text = text, bookUuid = bookUuid),
        priority = ordinal,
    )

    private fun seriesJob(): AskJob {
        val open = AskHarness.source("alice-uuid")
        val scope = AskScope(
            current = AskScope.Volume(open, boundary, bookNumber = 2),
            earlier = listOf(AskScope.Volume.earlier(BookSource("earlier-uuid", Fixtures.epub("readalong.epub")), bookNumber = 1)),
        )
        val sources = listOf(
            excerpt(1, "earlier-uuid", "She had left the harbour the autumn before."),
            excerpt(2, "alice-uuid", "It was the White Rabbit, trotting slowly back again."),
        )
        return AskJob("alice-uuid", "Where had she been?", boundary, "A book", AskAnswerer.OPENAI, engine = conversing(), seriesScope = scope).also {
            it.state = AskJob.State.Answered(
                AskAnswer(text = "At the harbour, and then here.", citations = listOf(1, 2), notYetRevealed = false, origin = AskAnswer.Origin.MODEL, sources = sources),
            )
        }
    }

    @Test
    fun `a follow-up keeps one Send, and its answer says which books were searched`() {
        show(job = seriesJob(), series = series, question = "And after?")
        assertFalse("a follow-up keeps the books its conversation began with", exists("ask.sendSeries"))
        assertFalse(exists("ask.seriesCaption"))
        compose.onNodeWithTag("ask.send").performClick()
        compose.waitForIdle()
        assertEquals(listOf("followUp:And after?"), did)
        assertTrue(textOf("ask.footer"), textOf("ask.footer").startsWith("Searched Book 1 and this book up to this point."))
    }

    @Test
    fun `an excerpt says which book it is from, and only the open book's can be opened`() {
        show(job = seriesJob(), actions = actions(canOpen = { source, scope -> AskSourcePlace.canOpen(source, scope, "alice-uuid") }))
        // The first excerpt stands open: the earlier book's.
        compose.onNodeWithText("Book 1 · ", substring = true).assertExists()
        assertFalse("a tap must never leave the open book for an earlier one", exists("ask.source.open"))

        // The second, by its own chip: the open book's, and that one opens.
        compose.onNode(androidx.compose.ui.test.hasContentDescription("Source 2")).performScrollTo().performClick()
        compose.waitForIdle()
        compose.onNodeWithText("This book · Chapter I").assertExists()
        compose.onNodeWithTag("ask.source.open").performScrollTo().performClick()
        compose.waitForIdle()
        assertEquals(listOf("open:alice-uuid:2"), did)
    }

    private fun card(phase: AskSeriesDownloadPhase, refusal: String? = null) = AskSeriesView(
        card = AskSeriesCardView(
            phase = phase,
            refusal = refusal,
            onDownload = { did += "download" },
            onCancel = { did += "cancel" },
            onRetry = { did += "retry" },
            onDismiss = { did += "dismiss" },
        ),
    )

    @Test
    fun `the offer downloads and can be closed, and stands in the set-up prompt's place`() {
        val offer = AskSeriesDownloadPhase.Offer(
            title = AskAICopy.SERIES_DOWNLOAD_ALL_TITLE,
            detail = "Books 1–2 · 4.1 MB",
            a11yLabel = "${AskAICopy.seriesDownloadAll("Books 1–2")}, 4.1 MB",
        )
        show(series = card(offer), nudge = true)
        assertTrue(exists("ask.seriesDownloadCard"))
        assertFalse("two offers at once", exists("ask.setupNudge"))
        compose.onNodeWithText("Ask across the series").assertExists()
        compose.onNodeWithText("Books 1–2 · 4.1 MB").assertExists()
        assertEquals("Download Books 1–2 to ask across the series, 4.1 MB", spoken("ask.seriesDownload"))
        assertEquals(AskAICopy.NUDGE_CLOSE, spoken("ask.seriesDownloadDismiss"))

        compose.onNodeWithTag("ask.seriesDownload").performScrollTo().performClick()
        compose.onNodeWithTag("ask.seriesDownloadDismiss").performClick()
        compose.waitForIdle()
        assertEquals(listOf("download", "dismiss"), did)

        // Without a card, the prompt is back.
        show(series = AskSeriesView(), nudge = true)
        assertTrue(exists("ask.setupNudge"))
        assertFalse(exists("ask.seriesDownloadCard"))
    }

    @Test
    fun `downloads in flight can be cancelled, and say how far they have got`() {
        show(series = card(AskSeriesDownloadPhase.Downloading(AskAICopy.seriesDownloading("Books 1–2"), AskAICopy.SERIES_DOWNLOADING_DETAIL, fraction = 0.3)))
        assertTrue(exists("ask.seriesDownloading"))
        compose.onNodeWithText("Downloading Books 1–2…").assertExists()
        compose.onNodeWithText("You can still ask about this book.").assertExists()
        val progress = compose.onAllNodes(androidx.compose.ui.test.hasProgressBarRangeInfo(androidx.compose.ui.semantics.ProgressBarRangeInfo(0.3f, 0f..1f)), useUnmergedTree = true)
        progress.assertCountEquals(1)
        assertFalse("nothing to download or close while it downloads", exists("ask.seriesDownload") || exists("ask.seriesDownloadDismiss"))
        compose.onNodeWithTag("ask.seriesDownloadCancel").performScrollTo().performClick()
        compose.waitForIdle()
        assertEquals(listOf("cancel"), did)

        // With sizes unknown there is no bar to be wrong.
        show(series = card(AskSeriesDownloadPhase.Downloading(AskAICopy.seriesDownloading("Book 1"), AskAICopy.SERIES_DOWNLOADING_DETAIL, fraction = null)))
        compose.onAllNodes(androidx.compose.ui.test.hasProgressBarRangeInfo(androidx.compose.ui.semantics.ProgressBarRangeInfo(0.3f, 0f..1f)), useUnmergedTree = true)
            .assertCountEquals(0)
    }

    @Test
    fun `a failed download says why, can be tried again, and a download turned away says so under it`() {
        show(
            series = card(
                AskSeriesDownloadPhase.Failed(AskAICopy.seriesDownloadFailed("Book 2"), reason = "Not enough space on this device."),
                refusal = "Waiting for Wi-Fi to download this.",
            ),
        )
        compose.onNodeWithText("Book 2 didn’t download.").assertExists()
        compose.onNodeWithText("Not enough space on this device.").assertExists()
        assertEquals("Waiting for Wi-Fi to download this.", textOf("ask.seriesDownloadRefusal"))
        compose.onNodeWithTag("ask.seriesDownloadRetry").performScrollTo().performClick()
        compose.onNodeWithTag("ask.seriesDownloadDismiss").performClick()
        compose.waitForIdle()
        assertEquals(listOf("retry", "dismiss"), did)
    }

    // Voice

    private fun voice(
        phase: AskVoiceSession.Phase = AskVoiceSession.Phase.Idle,
        listening: Boolean = false,
        stable: String = "",
        volatile: String = "",
        banner: AskVoiceView.Banner? = null,
        alternatives: List<AskVoiceAlternative> = emptyList(),
    ) = AskVoiceView(
        phase = phase,
        isListening = listening,
        stableText = stable,
        volatileText = volatile,
        banner = banner,
        alternatives = alternatives,
        onMic = { did += "mic" },
        onCancel = { did += "voiceCancel" },
        onStop = { did += "voiceStop" },
        onStopAndSend = { did += "stopAndSend:$it" },
        onApply = { did += "apply:${it.original}>${it.replacement}" },
        onOpenSettings = { did += "settings" },
        noun = "phone",
    )

    @Test
    fun `a phone with no recogniser of its own has no microphone, and says nothing about one`() {
        show(voice = null)
        assertFalse(exists("ask.voice.mic"))
        for (tag in listOf("ask.voice.liveText", "ask.voice.banner", "ask.voice.cancel", "ask.voice.stop")) assertFalse(tag, exists(tag))
        assertTrue(exists("ask.field"))
        assertTrue(exists("ask.send"))
    }

    @Test
    fun `the microphone is in the field, by name, and waits while an answer is worked out`() {
        show(voice = voice())
        assertEquals(AskAICopy.VOICE_ACTION_LABEL, spoken("ask.voice.mic"))
        compose.onNodeWithTag("ask.voice.mic").assertIsEnabled().performClick()
        compose.waitForIdle()
        assertEquals(listOf("mic"), did)
        assertTrue("Send is still there beside it", exists("ask.send"))

        val working = AskJob("alice-uuid", "Who is Maren?", boundary, "A book", AskAnswerer.OPENAI).also { it.state = AskJob.State.Working(AskPhase.Thinking) }
        show(job = working, voice = voice())
        compose.onNodeWithTag("ask.voice.mic").assertIsNotEnabled()
    }

    @Test
    fun `while listening, what is heard stands where the field was, with the way out, the way to stop and Send`() {
        show(voice = voice(phase = AskVoiceSession.Phase.Listening, listening = true, stable = "Who is", volatile = "coastal"), question = "Who is coastal")
        assertFalse("the field gives way to what is heard", exists("ask.field"))
        assertFalse(exists("ask.voice.mic"))
        compose.onNodeWithText("Who is coastal").assertExists()
        assertEquals(AskAICopy.VOICE_CANCEL_LABEL, spoken("ask.voice.cancel"))
        assertEquals(AskAICopy.VOICE_STOP_LABEL, spoken("ask.voice.stop"))

        compose.onNodeWithTag("ask.voice.stop").performClick()
        compose.onNodeWithTag("ask.voice.cancel").performClick()
        compose.onNodeWithTag("ask.send").performClick()
        compose.waitForIdle()
        assertEquals(listOf("voiceStop", "voiceCancel", "stopAndSend:false"), did)
    }

    @Test
    fun `before anything is heard the live field says what it is waiting for`() {
        show(voice = voice(phase = AskVoiceSession.Phase.Preparing, listening = true))
        compose.onNodeWithText(AskAICopy.VOICE_PREPARING).assertExists()
        compose.onNodeWithTag("ask.send").assertIsNotEnabled()
        show(voice = voice(phase = AskVoiceSession.Phase.Downloading, listening = true))
        compose.onNodeWithText(AskAICopy.VOICE_DOWNLOADING).assertExists()
        show(voice = voice(phase = AskVoiceSession.Phase.Listening, listening = true))
        compose.onNodeWithText(AskAICopy.VOICE_LISTENING).assertExists()
        compose.onNodeWithTag("ask.send").assertIsNotEnabled()
    }

    @Test
    fun `with the series' buttons under it, each stops listening and sends its own way`() {
        show(series = series, voice = voice(phase = AskVoiceSession.Phase.Listening, listening = true, stable = "Where is Maren"), question = "Where is Maren")
        compose.onAllNodesWithTag("ask.send").assertCountEquals(1)
        // With no Send in its row, there is room to say where the words are made.
        compose.onNodeWithText("Transcribed on this phone").assertExists()
        compose.onNodeWithTag("ask.sendSeries").performClick()
        compose.onNodeWithTag("ask.send").performClick()
        compose.waitForIdle()
        assertEquals(listOf("stopAndSend:true", "stopAndSend:false"), did)
    }

    @Test
    fun `a correction is offered by name, and the one tapped is the one applied`() {
        val kestrel = AskVoiceAlternative("coastal", "Kestrel", 7..13)
        val maren = AskVoiceAlternative("marin", "Maren", 24..28)
        show(voice = voice(alternatives = listOf(kestrel, maren)), question = "Who is coastal and where is marin")
        compose.onNodeWithText("Did you mean Kestrel?").assertExists()
        compose.onNodeWithText("Did you mean Maren?").assertExists()
        // The second chip, not the first.
        compose.onNodeWithTag("ask.voice.alt.Maren").performClick()
        compose.waitForIdle()
        assertEquals(listOf("apply:marin>Maren"), did)

        // None while listening: the transcript is not finished.
        show(voice = voice(phase = AskVoiceSession.Phase.Listening, listening = true, alternatives = listOf(kestrel), stable = "Who is coastal"))
        assertFalse(exists("ask.voice.alt.Kestrel"))
    }

    @Test
    fun `a turn that ended without words says why, and only a refused microphone has the way to Settings`() {
        show(voice = voice(banner = AskVoiceView.Banner(AskAICopy.voiceMicDenied("phone"), offersSettings = true)))
        assertTrue(exists("ask.voice.banner"))
        compose.onNodeWithText(AskAICopy.voiceMicDenied("phone")).assertExists()
        compose.onNodeWithTag("ask.voice.openSettings").performClick()
        compose.waitForIdle()
        assertEquals(listOf("settings"), did)
        assertTrue("the field and the microphone are still there to try again", exists("ask.field") && exists("ask.voice.mic"))

        show(voice = voice(banner = AskVoiceView.Banner(AskAICopy.VOICE_DIDNT_CATCH_THAT, offersSettings = false)))
        compose.onNodeWithText(AskAICopy.VOICE_DIDNT_CATCH_THAT).assertExists()
        assertFalse(exists("ask.voice.openSettings"))

        // And no banner over a turn that is listening again.
        show(voice = voice(phase = AskVoiceSession.Phase.Listening, listening = true, banner = AskVoiceView.Banner("stale", offersSettings = true)))
        assertFalse(exists("ask.voice.banner"))
    }

    @Test
    fun `Open Settings goes to this app's page in the system's settings`() {
        val intent = AskVoiceSettings.intent("com.example.reader")
        assertEquals(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, intent.action)
        assertEquals("package:com.example.reader", intent.dataString)
    }

    // One way to send

    @Test
    fun `what is in the field goes where the sheet is, and the series only with a new question`() {
        val actions = actions()
        assertTrue(actions.submit("  Who?  ", ComposerMode.NEW_QUESTION))
        assertTrue(actions.submit("Who?", ComposerMode.NEW_QUESTION, includeSeries = true))
        assertTrue(actions.submit("And then?", ComposerMode.FOLLOW_UP, includeSeries = true))
        assertTrue(actions.submit("Again?", ComposerMode.ANOTHER, includeSeries = true))
        assertFalse(actions.submit("Too soon?", ComposerMode.WAITING))
        assertFalse(actions.submit("   ", ComposerMode.NEW_QUESTION, includeSeries = true))
        assertEquals(listOf("send:Who?", "sendSeries:Who?", "followUp:And then?", "askAnew:Again?"), did)
    }
}
