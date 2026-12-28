package com.benjaminissa.issareader.app.ui.ask

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import com.benjaminissa.issareader.app.ask.AskAICopy
import com.benjaminissa.issareader.app.ask.AskCopy
import com.benjaminissa.issareader.app.ask.AskDefaults
import com.benjaminissa.issareader.app.ask.AskJob
import com.benjaminissa.issareader.app.ask.AskSeriesDownloadPhase
import com.benjaminissa.issareader.app.ask.AskVoiceFailure
import com.benjaminissa.issareader.app.ask.AskVoiceSession
import com.benjaminissa.issareader.ask.AskVoiceAlternative
import com.benjaminissa.issareader.ask.AskAnswer
import com.benjaminissa.issareader.app.ask.AskHarness
import com.benjaminissa.issareader.ask.ScriptedAnswerModel
import com.benjaminissa.issareader.ask.AskThread
import com.benjaminissa.issareader.ask.AskIndexStore
import com.benjaminissa.issareader.ask.AskEngine
import com.benjaminissa.issareader.ask.AskAnswerer
import com.benjaminissa.issareader.ask.AskFailure
import com.benjaminissa.issareader.ask.AskPhase
import com.benjaminissa.issareader.ask.AskSource
import com.benjaminissa.issareader.ask.AskSuggestions
import com.benjaminissa.issareader.ask.Passage
import com.benjaminissa.issareader.ask.ReadingBoundary
import com.benjaminissa.issareader.render.ReaderTheme
import com.benjaminissa.issareader.ui.IssaTheme
import com.benjaminissa.issareader.ui.Metrics
import com.benjaminissa.issareader.ui.Palette
import com.benjaminissa.issareader.ui.Typography
import com.benjaminissa.issareader.ui.color
import com.github.takahirom.roborazzi.captureRoboImage
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

/**
 * The Ask sheet in each of its states, laid out at the iPhone 17 Pro's size
 * for comparing with the iPhone by eye. Written to `app/build/ask-shots/`.
 * Ask AI's page is `AskAIScreenshotTest`'s.
 */
@RunWith(RobolectricTestRunner::class)
@GraphicsMode(GraphicsMode.Mode.NATIVE)
@Config(qualifiers = "w402dp-h874dp-xxhdpi")
class AskScreenshotTest {
    private val screenHeight = 874.dp
    private val grabber = 13.dp

    /** Half the screen, as the sheet first opens. */
    private val medium = screenHeight / 2 - grabber

    /** The full height an answer that needs it grows to, under the status bar. */
    private val large = screenHeight - 62.dp - grabber

    private fun shot(name: String, content: @Composable () -> Unit) {
        captureRoboImage("build/ask-shots/$name.png") {
            // Still: a capture waits for the composition to settle, and the
            // working state's bars sweep for ever.
            CompositionLocalProvider(LocalAskMotion provides false) {
                IssaTheme(darkTheme = false) { content() }
            }
        }
    }

    /** A page behind a dimmed scrim, and the sheet over it at the bottom. */
    @Composable
    private fun OverPage(content: @Composable () -> Unit) {
        Box(Modifier.size(402.dp, screenHeight).background(Color(0xFFF7F1E6))) {
            Text(
                "Alice was beginning to get very tired of sitting by her sister on the bank, and of having nothing to do: " +
                    "once or twice she had peeped into the book her sister was reading, but it had no pictures or " +
                    "conversations in it, “and what is the use of a book,” thought Alice “without pictures or conversations?”",
                style = Typography.serif(19f),
                color = Color(0xFF221F1A),
                modifier = Modifier.padding(horizontal = 28.dp, vertical = 90.dp),
            )
            Box(Modifier.fillMaxSize().background(Color.Black.copy(alpha = 0.32f)))
            Column(
                Modifier
                    .align(Alignment.BottomCenter)
                    .fillMaxWidth()
                    .clip(RoundedCornerShape(topStart = 28.dp, topEnd = 28.dp))
                    .background(Palette.paper),
            ) {
                SheetGrabber()
                content()
            }
        }
    }

    /** This phone alone, as a reader with no account of their own has it. */
    private val phoneOnly = AskAnswererChoice(
        choices = listOf(AskAnswerer.DEVICE),
        chosen = AskAnswerer.DEVICE,
        default = AskAnswerer.DEVICE,
        title = { AskDefaults.choiceTitle(it, noun = "phone") },
        band = AskDisclosure.caption(AskAnswerer.DEVICE, noun = "phone"),
        onChoose = {},
        noun = "phone",
    )

    @Composable
    private fun Sheet(
        job: AskJob?,
        height: Dp,
        notice: String? = null,
        chips: List<String> = emptyList(),
        nudge: SetupNudge? = null,
    ) {
        OverPage {
            AskSheetContent(
                notice = notice,
                isReady = notice == null,
                job = job,
                chips = chips,
                question = "",
                onQuestionChange = {},
                isStillOpening = false,
                actions = AskSheetActions(sourceTitle = { "Chapter I. Down the Rabbit-Hole" }),
                height = height,
                focusesField = false,
                answererChoice = phoneOnly,
                setupNudge = nudge,
            )
        }
    }

    private val boundary = ReadingBoundary(spineIndex = 2, charOffset = 4_000, chapterTitle = "Chapter I", pageNumber = 6)

    private fun job(question: String, state: AskJob.State, partial: String = ""): AskJob =
        AskJob("alice-uuid", question, boundary, "Alice's Adventures in Wonderland").also {
            it.state = state
            it.partial = partial
        }

    private fun source(ordinal: Int, text: String, spine: Int = 2) = AskSource(
        ordinal = ordinal,
        passage = Passage(spineIndex = spine, ordinal = ordinal, start = ordinal * 400, end = ordinal * 400 + text.length, words = 20, text = text),
        priority = ordinal,
    )

    // The sheet

    @Test
    fun composeWithSuggestions() = shot("sheet-1-compose") {
        Sheet(job = null, height = medium, chips = AskSuggestions.chips(listOf("Alice", "White Rabbit")))
    }

    @Test
    fun working() = shot("sheet-2-working") {
        Sheet(job = job("What did Alice follow?", AskJob.State.Working(AskPhase.Retrieving)), height = medium)
    }

    @Test
    fun workingWithPartial() = shot("sheet-3-working-partial") {
        Sheet(
            job = job(
                "What did Alice follow?",
                AskJob.State.Working(AskPhase.Answering),
                partial = "Alice followed a White Rabbit with pink eyes, who took a watch",
            ),
            height = medium,
        )
    }

    @Test
    fun answered() = shot("sheet-4-answered") {
        val answer = AskAnswer(
            text = "Alice followed a White Rabbit with pink eyes. It took a watch out of its waistcoat-pocket, and she ran " +
                "across the field after it, just in time to see it pop down a large rabbit-hole under the hedge.",
            citations = listOf(1, 2, 3),
            notYetRevealed = false,
            origin = AskAnswer.Origin.MODEL,
            sources = listOf(
                source(1, "There was nothing so very remarkable in that; nor did Alice think it so very much out of the way to hear the Rabbit say to itself, “Oh dear! Oh dear! I shall be late!”"),
                source(2, "when suddenly a White Rabbit with pink eyes ran close by her."),
                source(3, "she ran across the field after it, and fortunately was just in time to see it pop down a large rabbit-hole under the hedge."),
            ),
        )
        Sheet(job = job("What did Alice follow?", AskJob.State.Answered(answer)), height = large)
    }

    @Test
    fun answeredFromTheBook() = shot("sheet-5-answered-book") {
        val answer = AskAnswer(
            text = "Alice has a sister.",
            citations = listOf(1),
            notYetRevealed = false,
            origin = AskAnswer.Origin.BOOK,
            sources = listOf(source(1, "Alice was beginning to get very tired of sitting by her sister on the bank, and of having nothing to do.")),
        )
        Sheet(job = job("Who is in Alice's family?", AskJob.State.Answered(answer)), height = large)
    }

    @Test
    fun failure() = shot("sheet-6-failure") {
        Sheet(job = job("What did Alice follow?", AskJob.State.Failed(AskFailure.Busy)), height = medium)
    }

    @Test
    fun heldForTheForeground() = shot("sheet-7-held") {
        Sheet(job = job("What did Alice follow?", AskJob.State.Failed(AskFailure.BackgroundBlocked)), height = medium)
    }

    @Test
    fun downloading() = shot("sheet-8-downloading") {
        Sheet(job = null, height = medium, notice = AskCopy.stillDownloading("phone"))
    }

    /** No account of the reader's own: the phone's band as the caption, and the prompt at the foot (26). */
    @Test
    fun composeWithSetupPrompt() = shot("sheet-10-setup-prompt") {
        Sheet(job = null, height = medium, chips = AskSuggestions.chips(listOf("Alice", "White Rabbit")), nudge = SetupNudge({}, {}))
    }

    /** The prompt is the compose state's alone: never while working. */
    @Test
    fun workingWithoutSetupPrompt() = shot("sheet-12-working-no-prompt") {
        Sheet(job = job("What did Alice follow?", AskJob.State.Working(AskPhase.Retrieving)), height = medium, nudge = SetupNudge({}, {}))
    }

    // A conversation (1.10.0)

    /** An engine whose conversation has an answer in it, so the field offers a follow-up. */
    private fun conversing() = AskEngine(
        ScriptedAnswerModel(contextSize = 200_000, runsItsOwnToolLoop = true),
        AskIndexStore(AskHarness.temporaryDirectory().also { it.deleteOnExit() }),
        thread = AskThread().apply { markSeeded() },
    )

    private fun exchange(question: String, text: String, vararg sources: AskSource) = AskJob.Exchange(
        question,
        AskAnswer(text = text, citations = sources.map { it.ordinal }, notYetRevealed = false, origin = AskAnswer.Origin.MODEL, sources = sources.toList()),
    )

    /** Three follow-ups to OpenAI: the earlier turns above, their sources closed, and the latest with its own. */
    @Test
    fun conversation() = shot("sheet-13-conversation") {
        val earlier = listOf(
            exchange("Who hurried past?", "The White Rabbit hurried past, muttering that he would be late.", source(1, "Oh dear! Oh dear! I shall be late!")),
            exchange("Why was he late?", "The story hasn't said; he only worries aloud about the time.", source(2, "It took a watch out of its waistcoat-pocket.")),
            exchange("Where did he go?", "Down a large rabbit-hole under the hedge, and Alice went after him.", source(3, "It popped down a large rabbit-hole under the hedge.")),
        )
        val job = AskJob("alice-uuid", "What did Alice find at the bottom?", boundary, "Alice's Adventures in Wonderland", AskAnswerer.OPENAI, earlier = earlier, engine = conversing()).also {
            it.state = AskJob.State.Answered(
                AskAnswer(
                    text = "A long, low hall lit by a row of lamps, with doors all round it, all locked.",
                    citations = listOf(4),
                    notYetRevealed = false,
                    origin = AskAnswer.Origin.MODEL,
                    sources = listOf(source(4, "She found herself in a long, low hall, which was lit up by a row of lamps.")),
                ),
            )
        }
        OverPage {
            AskSheetContent(
                notice = null, isReady = true, job = job, chips = emptyList(), question = "", onQuestionChange = {}, isStillOpening = false,
                actions = AskSheetActions(sourceTitle = { "Chapter I. Down the Rabbit-Hole" }), height = large, focusesField = false,
                answererChoice = providerChoice, providerModel = "GPT-6.1 Terra",
            )
        }
    }

    /** A follow-up being worked out: the earlier turn, the new bubble, and the field waiting at 55%. */
    @Test
    fun followUpWorking() = shot("sheet-14-follow-up-working") {
        val job = AskJob(
            "alice-uuid", "Why was he late?", boundary, "Alice's Adventures in Wonderland", AskAnswerer.OPENAI,
            earlier = listOf(exchange("Who hurried past?", "The White Rabbit hurried past, muttering that he would be late.")),
            engine = conversing(),
        ).also { it.state = AskJob.State.Working(AskPhase.Thinking) }
        OverPage {
            AskSheetContent(
                notice = null, isReady = true, job = job, chips = emptyList(), question = "", onQuestionChange = {}, isStillOpening = false,
                actions = AskSheetActions(), height = large, focusesField = false, answererChoice = providerChoice, providerModel = "GPT-6.1 Terra",
            )
        }
    }

    /** A follow-up OpenAI could not answer: Try again, Ask on this phone instead, Ask another. */
    @Test
    fun followUpFailed() = shot("sheet-15-follow-up-failed") {
        val job = AskJob(
            "alice-uuid", "Why was he late?", boundary, "Alice's Adventures in Wonderland", AskAnswerer.OPENAI,
            earlier = listOf(exchange("Who hurried past?", "The White Rabbit hurried past, muttering that he would be late.")),
            engine = conversing(),
        ).also { it.state = AskJob.State.Failed(AskFailure.ProviderUnreachable) }
        OverPage {
            AskSheetContent(
                notice = null, isReady = true, job = job, chips = emptyList(), question = "", onQuestionChange = {}, isStillOpening = false,
                actions = AskSheetActions(answerOnDevice = {}), height = medium, focusesField = false, answererChoice = providerChoice,
            )
        }
    }

    private val providerChoice = AskAnswererChoice(
        choices = listOf(AskAnswerer.OPENAI, AskAnswerer.DEVICE),
        chosen = AskAnswerer.OPENAI,
        default = AskAnswerer.OPENAI,
        title = { AskDefaults.choiceTitle(it, if (it == AskAnswerer.OPENAI) "GPT-6.1 Terra" else null, noun = "phone") },
        band = AskDisclosure.caption(AskAnswerer.OPENAI, noun = "phone"),
        onChoose = {},
        noun = "phone",
    )

    // A reader's own provider

    /**
     * The menu's face and its band for a question going to OpenAI through a
     * ChatGPT sign-in: "plan" where a key's say "key".
     */
    @Test
    fun composeWithChatGptPlan() = shot("sheet-9-chatgpt-plan") {
        val places = listOf(AskAnswerer.OPENAI, AskAnswerer.DEVICE)
        OverPage {
            AskSheetContent(
                notice = null,
                isReady = true,
                job = null,
                chips = listOf("Who is the White Rabbit?"),
                question = "",
                onQuestionChange = {},
                isStillOpening = false,
                actions = AskSheetActions(),
                height = medium,
                focusesField = false,
                answererChoice = AskAnswererChoice(
                    choices = places,
                    chosen = AskAnswerer.OPENAI,
                    default = AskAnswerer.OPENAI,
                    title = { AskDefaults.choiceTitle(it, if (it == AskAnswerer.OPENAI) "GPT-6.1 Terra" else null, noun = "phone") },
                    band = AskDisclosure.caption(AskAnswerer.OPENAI, chatGptPlan = true, noun = "phone"),
                    onChoose = {},
                    noun = "phone",
                ),
                providerModel = "GPT-6.1 Terra",
                chatGptPlan = true,
            )
        }
    }

    // The series and the voice (1.11.0)

    /** One of the reader's accounts chosen: where the series and its card are offered. */
    private val provider = AskAnswererChoice(
        choices = listOf(AskAnswerer.OPENAI, AskAnswerer.DEVICE),
        chosen = AskAnswerer.OPENAI,
        default = AskAnswerer.OPENAI,
        title = { AskDefaults.choiceTitle(it, if (it == AskAnswerer.OPENAI) "GPT-6.1 Terra" else null, noun = "phone") },
        band = AskDisclosure.caption(AskAnswerer.OPENAI, chatGptPlan = true, noun = "phone"),
        onChoose = {},
        noun = "phone",
    )

    @Composable
    private fun ComposeSheet(question: String = "", series: AskSeriesView? = null, voice: AskVoiceView? = AskVoiceView(noun = "phone"), height: Dp = large) {
        OverPage {
            AskSheetContent(
                notice = null,
                isReady = true,
                job = null,
                chips = AskSuggestions.chips(listOf("Alice", "White Rabbit")),
                question = question,
                onQuestionChange = {},
                isStillOpening = false,
                actions = AskSheetActions(),
                height = height,
                focusesField = false,
                answererChoice = provider,
                series = series,
                voice = voice,
            )
        }
    }

    private val seriesCaption = "Series searches Books 1–2 and sends excerpts from them alongside this book up to here."

    /** The two send buttons with what the series one takes, the microphone at rest, and the card for the book not here. */
    @Test
    fun seriesSend() = shot("sheet-30-series-send") {
        ComposeSheet(
            question = "What does the Queen want?",
            series = AskSeriesView(
                buttonTitle = "Ask series",
                caption = seriesCaption,
                card = AskSeriesCardView(
                    AskSeriesDownloadPhase.Offer(
                        title = AskAICopy.seriesDownloadPartialTitle("Book 3"),
                        detail = "${AskAICopy.SERIES_DOWNLOAD_NOT_DOWNLOADED} · 1.2 MB",
                        a11yLabel = AskAICopy.seriesDownloadPartial("Book 3", count = 1),
                    ),
                ),
            ),
        )
    }

    @Test
    fun seriesOffer() = shot("sheet-31-series-offer") {
        ComposeSheet(
            series = AskSeriesView(
                card = AskSeriesCardView(
                    AskSeriesDownloadPhase.Offer(AskAICopy.SERIES_DOWNLOAD_ALL_TITLE, "Books 1–3 · 4.1 MB", AskAICopy.seriesDownloadAll("Books 1–3")),
                ),
            ),
        )
    }

    @Test
    fun seriesDownloading() = shot("sheet-32-series-downloading") {
        ComposeSheet(
            series = AskSeriesView(
                buttonTitle = "Ask Books 1–4",
                caption = seriesCaption,
                card = AskSeriesCardView(
                    AskSeriesDownloadPhase.Downloading(AskAICopy.seriesDownloading("Books 1–3"), AskAICopy.SERIES_DOWNLOADING_DETAIL, fraction = 0.3),
                ),
            ),
        )
    }

    @Test
    fun seriesFailed() = shot("sheet-33-series-failed") {
        ComposeSheet(
            series = AskSeriesView(
                card = AskSeriesCardView(
                    AskSeriesDownloadPhase.Failed(AskAICopy.seriesDownloadFailed("Books 1–2"), reason = "Not enough space on this device."),
                    refusal = "Waiting for Wi-Fi to download this.",
                ),
            ),
        )
    }

    /** The microphone at rest, beside Send. */
    @Test
    fun voiceAtRest() = shot("sheet-34-voice-rest") { ComposeSheet(height = medium) }

    private val hearing = AskVoiceView(
        phase = AskVoiceSession.Phase.Listening,
        isListening = true,
        stableText = "Who is the White Rabbit",
        volatileText = "and why",
        level = { 0.7f },
        noun = "phone",
    )

    @Test
    fun voiceListening() = shot("sheet-35-voice-listening") { ComposeSheet(question = "Who is the White Rabbit and why", voice = hearing, height = medium) }

    /** A question of several lines, and one of more than the field shows. */
    @Test
    fun longQuestion() = shot("sheet-41-long-question") {
        ComposeSheet(question = "Who is the White Rabbit, and why does Alice follow him down the hole when she has no idea of how she is to get out again?", height = medium)
    }

    @Test
    fun longerQuestion() = shot("sheet-42-longer-question") {
        ComposeSheet(question = "Who is the White Rabbit, and why does Alice follow him? ".repeat(8).trim(), height = medium)
    }

    @Test
    fun voiceListeningWithSeries() = shot("sheet-36-voice-listening-series") {
        ComposeSheet(
            question = "Who is the White Rabbit and why",
            series = AskSeriesView(buttonTitle = "Ask Books 1–3", caption = seriesCaption),
            voice = hearing,
        )
    }

    @Test
    fun voiceStarting() = shot("sheet-37-voice-starting") {
        ComposeSheet(voice = AskVoiceView(phase = AskVoiceSession.Phase.Preparing, isListening = true, noun = "phone"), height = medium)
    }

    @Test
    fun voiceChip() = shot("sheet-38-voice-chip") {
        ComposeSheet(
            question = "Who is the white rabbet?",
            voice = AskVoiceView(alternatives = listOf(AskVoiceAlternative("white rabbet", "White Rabbit", 11..22)), noun = "phone"),
            height = medium,
        )
    }

    @Test
    fun voiceRefused() = shot("sheet-39-voice-refused") {
        ComposeSheet(
            voice = AskVoiceView(
                banner = AskVoiceView.Banner.of(AskVoiceSession.Phase.Unavailable(AskVoiceFailure.MICROPHONE_PERMISSION_DENIED), noun = "phone"),
                noun = "phone",
            ),
            height = medium,
        )
    }

    @Test
    fun voiceNothingHeard() = shot("sheet-40-voice-nothing-heard") {
        ComposeSheet(
            voice = AskVoiceView(banner = AskVoiceView.Banner.of(AskVoiceSession.Phase.Notice(AskAICopy.VOICE_DIDNT_CATCH_THAT)), noun = "phone"),
            height = medium,
        )
    }

    /** The card's three states and the voice's on night, where a tint is the only thing that tells them apart. */
    @Test
    fun seriesAndVoiceDark() {
        captureRoboImage("build/ask-shots/sheet-41-series-voice-dark.png") {
            CompositionLocalProvider(LocalAskMotion provides false) {
                IssaTheme(darkTheme = true) {
                    Column(Modifier.size(402.dp, 620.dp).background(Palette.paper).padding(Metrics.spacing16), verticalArrangement = Arrangement.spacedBy(Metrics.spacing12)) {
                        AskSeriesDownloadCard(
                            AskSeriesDownloadPhase.Offer(AskAICopy.SERIES_DOWNLOAD_ALL_TITLE, "Books 1–3 · 4.1 MB", AskAICopy.seriesDownloadAll("Books 1–3")),
                            {}, {}, {}, {},
                        )
                        AskSeriesDownloadCard(
                            AskSeriesDownloadPhase.Downloading(AskAICopy.seriesDownloading("Books 1–3"), AskAICopy.SERIES_DOWNLOADING_DETAIL, fraction = 0.3),
                            {}, {}, {}, {},
                        )
                        AskSeriesDownloadCard(
                            AskSeriesDownloadPhase.Failed(AskAICopy.seriesDownloadFailed("Books 1–2"), reason = "Not enough space on this device."),
                            {}, {}, {}, {},
                            refusal = "Waiting for Wi-Fi to download this.",
                        )
                    }
                }
            }
        }
    }

    // The reader's cues

    /**
     * The bar's sparkle in each state — idle, working, an answer waiting with
     * the accent's dot — and the badge that stands in for it over the page
     * while the chrome is hidden, working and ready, on paper and on night.
     */
    @Test
    fun readerCues() = shot("reader-cues") {
        Column(Modifier.size(402.dp, 160.dp)) {
            for (theme in listOf(ReaderTheme.PAPER, ReaderTheme.NIGHT)) {
                Row(
                    Modifier.fillMaxWidth().weight(1f).background(theme.background.color).padding(horizontal = Metrics.spacing24),
                    horizontalArrangement = Arrangement.spacedBy(Metrics.spacing24),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    for (state in AskPillState.entries) AskSparkle(state, tint = theme.text.color, dot = theme.accent.color)
                    // The mark beside the sparkle while a book is caught up for the search model.
                    IndexingMark(theme)
                    Box(Modifier.weight(1f))
                    AskStatusBadge(theme, AskPillState.WORKING)
                    AskStatusBadge(theme, AskPillState.READY)
                }
            }
        }
    }
}
