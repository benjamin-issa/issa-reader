package com.benjaminissa.issareader.app.ui

import android.net.Uri
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.height
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.ui.Modifier
import androidx.compose.ui.test.hasClickAction
import androidx.compose.ui.test.hasSetTextAction
import androidx.compose.ui.test.hasTestTag
import androidx.compose.ui.test.hasText
import androidx.compose.ui.test.junit4.createComposeRule
import androidx.compose.ui.test.longClick
import androidx.compose.ui.test.onAllNodesWithTag
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onRoot
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performImeAction
import androidx.compose.ui.test.performScrollTo
import androidx.compose.ui.test.performScrollToNode
import androidx.compose.ui.test.performTextInput
import androidx.compose.ui.test.performTextReplacement
import androidx.compose.ui.test.performTouchInput
import com.benjaminissa.issareader.app.NoMotion
import com.benjaminissa.issareader.app.ask.AskAICopy
import com.benjaminissa.issareader.app.ask.AskDefaults
import com.benjaminissa.issareader.app.ask.AskSeriesDownloadPhase
import com.benjaminissa.issareader.app.ask.AskVoiceFailure
import com.benjaminissa.issareader.app.ask.AskVoiceSession
import com.benjaminissa.issareader.app.ui.ask.AskAnswererChoice
import com.benjaminissa.issareader.app.ui.ask.AskDisclosure
import com.benjaminissa.issareader.app.ui.ask.AskSeriesCardView
import com.benjaminissa.issareader.app.ui.ask.AskSeriesView
import com.benjaminissa.issareader.app.ui.ask.AskSheetActions
import com.benjaminissa.issareader.app.ui.ask.AskSheetContent
import com.benjaminissa.issareader.app.ui.ask.AskVoiceView
import com.benjaminissa.issareader.app.ui.ask.LocalAskMotion
import com.benjaminissa.issareader.app.ui.ask.SetupNudge
import com.benjaminissa.issareader.ask.AskAnswerer
import com.benjaminissa.issareader.ask.AskSuggestions
import com.benjaminissa.issareader.ask.AskVoiceAlternative
import com.benjaminissa.issareader.ui.IssaTheme
import com.benjaminissa.issareader.ui.Palette
import com.benjaminissa.issareader.app.model.AppModel
import com.benjaminissa.issareader.app.local.LocalBooksRoute
import com.benjaminissa.issareader.app.local.LocalLibrary
import com.benjaminissa.issareader.app.ui.fixture.AppDriver
import com.benjaminissa.issareader.app.ui.fixture.CatalogFixture
import com.benjaminissa.issareader.app.ui.reader.LocalReaderBook
import com.benjaminissa.issareader.core.InMemoryKeyValueStore
import com.benjaminissa.issareader.core.opds.OpdsProbe
import com.benjaminissa.issareader.testing.Fixtures
import com.benjaminissa.issareader.app.ui.fixture.FixtureLibrary
import com.benjaminissa.issareader.app.ui.fixture.FixtureServer
import com.benjaminissa.issareader.app.ui.fixture.PageDrag
import com.benjaminissa.issareader.app.ui.fixture.Storyteller3
import com.benjaminissa.issareader.app.ui.fixture.Sweep
import com.benjaminissa.issareader.ui.Metrics
import com.benjaminissa.issareader.app.ask.AskJob
import com.benjaminissa.issareader.ask.ReadingBoundary
import com.benjaminissa.issareader.ask.Passage
import com.benjaminissa.issareader.ask.AskSource
import com.benjaminissa.issareader.ask.AskAnswer
import com.benjaminissa.issareader.ask.ScriptedAnswerModel
import com.benjaminissa.issareader.ask.AskThread
import com.benjaminissa.issareader.ask.AskIndexStore
import com.benjaminissa.issareader.ask.AskEngine
import com.benjaminissa.issareader.app.TestTokens
import com.benjaminissa.issareader.app.ask.AIKeys
import com.benjaminissa.issareader.app.ask.AskCoordinator
import com.benjaminissa.issareader.app.ask.AskHarness
import com.benjaminissa.issareader.app.ask.CountingPlatform
import com.benjaminissa.issareader.app.model.PlaybackSettings
import com.benjaminissa.issareader.app.model.SignOutCentre
import com.benjaminissa.issareader.app.ui.reader.ReaderEnvironment
import com.benjaminissa.issareader.app.ui.reader.ReaderInsets
import com.benjaminissa.issareader.app.ui.reader.ReaderOpening
import com.benjaminissa.issareader.app.ui.reader.ReaderSheetKind
import com.benjaminissa.issareader.app.ui.reader.ReaderView
import com.benjaminissa.issareader.app.ui.reader.SEEN_COACH_KEY
import com.benjaminissa.issareader.app.ui.reader.SEEN_NARRATION_TIP_KEY
import com.benjaminissa.issareader.app.ui.reader.testFonts
import com.benjaminissa.issareader.app.ui.settings.CustomServerEntry
import com.benjaminissa.issareader.app.reader.ReaderModel
import com.benjaminissa.issareader.ask.AskHighlight
import com.benjaminissa.issareader.epub.BookPages
import com.benjaminissa.issareader.render.PageTurnStyle
import com.benjaminissa.issareader.render.ReaderStyle
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.unit.dp
import com.github.takahirom.roborazzi.captureRoboImage
import com.github.takahirom.roborazzi.captureScreenRoboImage
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.launch
import java.io.File
import java.net.URI
import kotlin.coroutines.EmptyCoroutineContext
import org.junit.After
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

/**
 * The layout sweep's screens, drawn at the three iPhone widths the contact
 * sheets in `docs/screenshots/sweep/_sheets` show, against the same fixture
 * library, for comparing by eye. Written to `build/sweep/<width>/<screen>.png`.
 *
 * The app runs whole — the root, the shell, the real sign-in and library
 * paths against [FixtureServer] — under a strip standing in for the phone's
 * status bar.
 */
@RunWith(RobolectricTestRunner::class)
@GraphicsMode(GraphicsMode.Mode.NATIVE)
abstract class SweepScreenshotTest(
    protected val device: Sweep.Device,
    protected val eink: Boolean = false,
    /**
     * Whether the window is a foldable's inner display, open flat with its
     * hinge down the middle: every screen is drawn with the fold the window
     * reports, as `ProvideAdaptiveSignals` hands it to the app (1.12.1).
     */
    protected val fold: Boolean = false,
) {
    // As E-Ink mode's activity has it: nothing in the composition animates.
    @get:Rule val compose = Sweep.display(createComposeRule(if (eink) NoMotion else EmptyCoroutineContext), fold = fold)

    @get:Rule val temp = TemporaryFolder()

    protected val driver by lazy { AppDriver(compose, temp.root, "build/sweep/${device.width}/timed-out.png") }

    protected fun capture(screen: String) {
        driver.settle()
        compose.onRoot().captureRoboImage("build/sweep/${device.width}/$screen${if (eink) "-eink" else ""}.png")
        recordReference()
    }

    /**
     * What `Tools/scripts/make-contact-sheet.py` draws its guides from, as the
     * iPhone's `LayoutSweepTests.recordReference` writes it: the window's
     * width and the screen margin, as this run measured them rather than as
     * anything here assumes.
     */
    private fun recordReference() {
        val width = compose.onRoot().fetchSemanticsNode().size.width / compose.density.density
        val margin = Metrics.screenMargin.value
        File("build/sweep/${device.width}").apply { mkdirs() }
            .resolve("reference.txt")
            .writeText("width=${"%.1f".format(java.util.Locale.ROOT, width)}\nmargin=${"%.1f".format(java.util.Locale.ROOT, margin)}\n")
    }

    /**
     * A window that is already showing a menu or a sheet, which are windows
     * of their own: the whole screen, where [capture] takes the app's alone.
     */
    protected fun captureScreen(screen: String) {
        compose.mainClock.advanceTimeBy(1_000)
        driver.waitFor { true }
        captureScreenRoboImage("build/sweep/${device.width}/$screen${if (eink) "-eink" else ""}.png")
    }

    // Signed out, and without Storyteller (1.11.0)

    protected val deviceScope = CoroutineScope(SupervisorJob() + Dispatchers.Main)

    @After
    fun closeDevice() = deviceScope.cancel()

    /**
     * The app signed out, with a library on this device of the test's own
     * whose catalogs are [CatalogFixture]'s: the way in without Storyteller
     * is on the sign-in form wherever there is such a library, as in the app.
     *
     * @param catalogs how many are on the list to begin with.
     * @param book whether the fixture's read-along has been added from the reader's files.
     */
    private fun launchSignedOut(
        catalogs: Int = 0,
        book: Boolean = false,
        signedInBefore: Boolean = false,
        password: String = CatalogFixture.PASSWORD,
    ): LocalLibrary {
        val library = CatalogFixture.library(File(temp.root, "device"), deviceScope, planted = catalogs, password = password)
        deviceScope.launch { library.load() }
        driver.launch(
            signedIn = false,
            eink = eink,
            local = library,
            localRoute = LocalBooksRoute(InMemoryKeyValueStore()),
            localBook = { uuid -> library.book(uuid)?.let { LocalReaderBook(it, library) } },
            signedInBefore = signedInBefore,
        )
        driver.waitFor { library.isLoaded }
        if (book) {
            library.importBooks(listOf(Uri.fromFile(Fixtures.epub("readalong.epub"))))
            driver.waitFor { library.books.size == 1 && library.imports.isEmpty() }
        }
        return library
    }

    protected fun tap(tag: String) {
        compose.onNodeWithTag(tag, useUnmergedTree = true).performClick()
        driver.settle()
    }

    /** Types a catalog's address and waits out the pause before it is looked up. */
    private fun lookUp(address: String) {
        compose.onNodeWithTag("field.catalogAddress").performTextReplacement(address)
        compose.mainClock.advanceTimeBy(1_000)
    }

    @Test
    fun signIn() {
        launchSignedOut()
        capture("signIn")
    }

    /** "Welcome back.", to an install somebody has signed in on. */
    @Test
    fun signInReturning() {
        launchSignedOut(signedInBefore = true)
        capture("signInReturning")
    }

    /** The session-ended notice, where the way in without Storyteller is a small link. */
    @Test
    fun sessionEnded() {
        launchSignedOut(signedInBefore = true)
        driver.app.serverAddress = FixtureServer.SERVER
        driver.app.phase = AppModel.Phase.EXPIRED
        driver.waitForNode(hasTestTag("link.withoutStoryteller"))
        capture("sessionEnded")
    }

    /** "Add your books": the button's first stop, with nothing on the device yet. */
    @Test
    fun addBooks() {
        launchSignedOut()
        tap("button.withoutStoryteller")
        driver.waitForNode(hasTestTag("screen.addBooks"))
        capture("addBooks")
    }

    /** "Add a catalog", in its three forms: found, asking for a sign-in, and asking for one over plain HTTP. */
    @Test
    fun addCatalog() {
        launchSignedOut()
        tap("button.withoutStoryteller")
        tap("addBooks.catalog")
        driver.waitForNode(hasTestTag("screen.addCatalog"))

        lookUp("catalog.issa-fixture.test/opds")
        driver.waitForNode(hasText("No sign-in needed."))
        capture("addCatalogFound")

        lookUp("signin.issa-fixture.test/opds")
        driver.waitForNode(hasTestTag("field.catalogUsername"))
        compose.onNodeWithTag("field.catalogUsername").performTextReplacement(CatalogFixture.USERNAME)
        capture("addCatalogSignIn")

        lookUp("192.168.1.10:8080/opds")
        driver.waitForNode(hasText("Sign in over http://192.168.1.10:8080 (not encrypted)"))
        compose.onNodeWithTag("field.catalogUsername").performTextReplacement(CatalogFixture.USERNAME)
        capture("addCatalogSignInHTTP")
    }

    /** "On this phone" with its catalogs, one of them in the clear, and its + menu. */
    @Test
    fun localBooksCatalogs() {
        launchSignedOut(catalogs = 2, book = true)
        driver.waitForNode(hasTestTag("localCatalog.row"))
        driver.waitForNode(hasTestTag("localBook.row"))
        capture("localBooksCatalogs")
        tap("button.addLocalBook")
        driver.waitForNode(hasTestTag("menu.addCatalog"))
        captureScreen("localBooksAddMenu")
    }

    /** A catalog browsed: its folders, a page of books of every kind, and a book's own page. */
    @Test
    fun catalogBrowser() {
        launchSignedOut(catalogs = 2)
        driver.waitForNode(hasTestTag("localCatalog.row"))
        compose.onAllNodesWithTag("localCatalog.row")[0].performClick()
        driver.waitForNode(hasTestTag("catalog.folder"))
        capture("catalogFolders")

        compose.onAllNodesWithTag("catalog.folder")[0].performClick()
        // The page is shorter than the screen, so its second page follows it.
        driver.waitForNode(hasText("The Time Machine"))
        capture("catalogBooks")

        compose.onAllNodesWithTag("catalog.book")[0].performClick()
        driver.waitForNode(hasTestTag("screen.catalogEntry"))
        captureScreen("catalogEntry")
    }

    /**
     * A book downloaded from the catalog's page, which then says where it is.
     * On a launch of its own: a row whose page was opened and closed keeps
     * the focus, and is drawn with it.
     */
    @Test
    fun catalogDownloaded() {
        launchSignedOut(catalogs = 2)
        driver.waitForNode(hasTestTag("localCatalog.row"))
        compose.onAllNodesWithTag("localCatalog.row")[0].performClick()
        driver.waitForNode(hasTestTag("catalog.folder"))
        compose.onAllNodesWithTag("catalog.folder")[0].performClick()
        driver.waitForNode(hasText("The Time Machine"))
        compose.onAllNodesWithTag("catalog.download")[0].performClick()
        driver.waitForNode(hasTestTag("catalog.onDevice"))
        capture("catalogDownloaded")
    }

    /** The catalog's books, by the page a row's own controls reach it from. */
    private fun openAllBooks() {
        launchSignedOut(catalogs = 2)
        driver.waitForNode(hasTestTag("localCatalog.row"))
        compose.onAllNodesWithTag("localCatalog.row")[0].performClick()
        driver.waitForNode(hasTestTag("catalog.folder"))
        compose.onAllNodesWithTag("catalog.folder")[0].performClick()
        driver.waitForNode(hasText("The Time Machine"))
    }

    /**
     * A download the catalog does not have after all: the row says why, in
     * the alert colour, and offers it again. Only a picture can show the
     * colour.
     */
    @Test
    fun catalogDownloadFailed() {
        openAllBooks()
        // The second book that offers a download; the fixture has no file for it.
        compose.onAllNodesWithTag("catalog.download")[1].performClick()
        driver.waitForNode(hasTestTag("catalog.retryDownload"))
        capture("catalogDownloadFailed")
    }

    /** A search of a catalog: its results are a page of their own, named for the words. */
    @Test
    fun catalogSearch() {
        launchSignedOut(catalogs = 2)
        driver.waitForNode(hasTestTag("localCatalog.row"))
        compose.onAllNodesWithTag("localCatalog.row")[0].performClick()
        driver.waitForNode(hasTestTag("field.catalogSearch"))
        compose.onNodeWithTag("field.catalogSearch").performTextReplacement("the")
        compose.onNodeWithTag("field.catalogSearch").performImeAction()
        driver.waitForNode(hasText("The Time Machine"))
        capture("catalogSearch")
    }

    /** A catalog whose address no longer answers as one: the page says so, and offers to try again. */
    @Test
    fun catalogFailure() {
        val library = launchSignedOut(catalogs = 1)
        checkNotNull(library.catalogs.add("Old Shelf", OpdsProbe(URI("https://notcatalog.issa-fixture.test/opds"), "Old Shelf", signIn = null)))
        driver.waitFor { compose.onAllNodesWithTag("localCatalog.row").fetchSemanticsNodes().size == 2 }
        compose.onAllNodesWithTag("localCatalog.row")[1].performClick()
        driver.waitForNode(hasTestTag("catalog.failure"))
        capture("catalogFailure")
    }

    /**
     * The list with catalogs and no books yet, and what a catalog's row
     * offers on a long press: its menu, the name to change, and the question
     * asked before it is removed. The middle row of three, not the first.
     */
    @Test
    fun localBooksCatalogDialogs() {
        launchSignedOut(catalogs = 3)
        driver.waitForNode(hasTestTag("localBooks.noBooks"))
        capture("localBooksNoBooks")

        compose.onAllNodesWithTag("localCatalog.row")[1].performTouchInput { longClick() }
        driver.waitForNode(hasTestTag("menu.renameCatalog"))
        captureScreen("catalogRowMenu")
        tap("menu.renameCatalog")
        driver.waitForNode(hasTestTag("field.renameCatalog"))
        captureScreen("catalogRename")
        compose.onNode(hasText("Cancel")).performClick()
        driver.settle()

        compose.onAllNodesWithTag("localCatalog.row")[1].performTouchInput { longClick() }
        driver.waitForNode(hasTestTag("menu.removeCatalog"))
        tap("menu.removeCatalog")
        driver.waitForNode(hasTestTag("button.removeCatalog"))
        captureScreen("catalogRemove")
    }

    /** A catalog whose saved sign-in no longer works asks again in place, and over plain HTTP says so. */
    @Test
    fun catalogSignInAgain() {
        launchSignedOut(catalogs = 2, password = "forgotten")
        driver.waitForNode(hasTestTag("localCatalog.row"))
        compose.onAllNodesWithTag("localCatalog.row")[1].performClick()
        driver.waitForNode(hasTestTag("catalog.signInAgain"))
        capture("catalogSignInAgain")
    }

    @Test
    fun deviceCode() {
        driver.launch(signedIn = false, eink = eink)
        compose.onNode(hasSetTextAction()).performTextInput(FixtureServer.SERVER)
        compose.onNode(hasText("Use a device code")).performClick()
        driver.waitForNode(hasText("APPROVE THIS DEVICE"))
        capture("deviceCode")
    }

    @Test
    fun library() {
        driver.launch(signedIn = true, eink = eink)
        driver.tab("Library")
        capture("library")
    }

    @Test
    fun libraryUnreadable() {
        driver.launch(signedIn = true, catalogue = FixtureServer.Catalogue.UNREADABLE_ROW, eink = eink)
        driver.tab("Library")
        driver.waitForNode(hasTestTag("notice.unreadableBooks"))
        capture("libraryUnreadable")
    }

    @Test
    fun libraryGrid() {
        driver.launch(signedIn = true, eink = eink)
        driver.tab("Library")
        compose.onNode(hasText("All books")).performClick()
        capture("libraryGrid")
    }

    @Test
    fun reading() {
        val app = driver.launch(signedIn = true, eink = eink).app
        // The Downloaded section's walk of the disk, which runs off the main
        // thread; its rows may be below the fold, and so not composed.
        driver.waitFor { app.downloadedUuids.size == 6 }
        Thread.sleep(300)
        capture("reading")
    }

    @Test
    fun bookDetail() {
        bookDetail(dark = false)
        capture("bookDetail")
    }

    @Test
    fun series() {
        driver.launch(signedIn = true, eink = eink)
        driver.tab("Library")
        // Through the Series rail's "See all", which is on screen at every
        // width; the tile itself is below the fold on the smallest phone.
        compose.onAllNodes(hasText("See all"))[1].performClick()
        driver.waitForNode(hasText("Series"))
        compose.onNode(hasText("Gothic Horror") and hasClickAction()).performClick()
        driver.waitForNode(hasText("2 BOOKS"))
        capture("series")
    }

    @Test
    fun settings() {
        driver.launch(signedIn = true, eink = eink)
        driver.tab("Settings")
        driver.waitForNode(hasTestTag("screen.settings"))
        capture("settings")
    }

    /** Ask AI's page from its Settings row: off as the app ships, then on with nothing connected. */
    @Test
    fun askAI() {
        driver.launch(signedIn = true, eink = eink)
        driver.tab("Settings")
        driver.waitForNode(hasTestTag("screen.settings"))
        compose.onNodeWithTag("screen.settings").performScrollToNode(hasTestTag("settings.askAI"))
        compose.onNodeWithTag("settings.askAI").performClick()
        driver.waitForNode(hasTestTag("screen.askAI"))
        capture("askAIOff")
        compose.onNodeWithTag("settings.ask.toggle").performClick()
        driver.waitFor { driver.environment.settings.askEnabled && driver.exists(hasTestTag("settings.ask.card.device")) }
        capture("askAI")
        // 1.12.1: what each place is sent is said on its card and in the
        // Default picker; the section under the cards, and the askAISent and
        // askAISentEnd screens that photographed it, went.
        check(!driver.exists(hasTestTag("settings.ask.sent.header"))) { "the section that said what is sent is back" }
    }

    /**
     * The Ask sheet's compose state at this width, as the reader opens it
     * with no account of their own: the phone's band under "Answer with", and
     * the set-up prompt at its foot. Drawn on its own, over paper, without a
     * book behind it.
     */
    @Test
    fun askSheet() {
        compose.setContent {
            IssaTheme(darkTheme = false, eink = eink) {
                CompositionLocalProvider(LocalAskMotion provides false) {
                    Column(Modifier.fillMaxSize().background(Palette.paper)) {
                        Spacer(Modifier.height(AppDriver.STATUS_BAR))
                        AskSheetContent(
                            notice = null,
                            isReady = true,
                            job = null,
                            chips = AskSuggestions.chips(listOf("Alice", "White Rabbit")),
                            question = "",
                            onQuestionChange = {},
                            isStillOpening = false,
                            actions = AskSheetActions(),
                            focusesField = false,
                            answererChoice = AskAnswererChoice(
                                choices = listOf(AskAnswerer.DEVICE),
                                chosen = AskAnswerer.DEVICE,
                                default = AskAnswerer.DEVICE,
                                title = { AskDefaults.choiceTitle(it) },
                                band = AskDisclosure.caption(AskAnswerer.DEVICE),
                                onChoose = {},
                            ),
                            setupNudge = SetupNudge({}, {}),
                        )
                    }
                }
            }
        }
        capture("askSheet")
    }

    /** The same with OpenAI chosen through a ChatGPT plan: the menu's face and the band that says what is sent. */
    @Test
    fun askSheetProvider() {
        compose.setContent {
            IssaTheme(darkTheme = false, eink = eink) {
                CompositionLocalProvider(LocalAskMotion provides false) {
                    Column(Modifier.fillMaxSize().background(Palette.paper)) {
                        Spacer(Modifier.height(AppDriver.STATUS_BAR))
                        AskSheetContent(
                            notice = null,
                            isReady = true,
                            job = null,
                            chips = AskSuggestions.chips(listOf("Alice", "White Rabbit")),
                            question = "Who is the White Rabbit?",
                            onQuestionChange = {},
                            isStillOpening = false,
                            actions = AskSheetActions(),
                            focusesField = false,
                            answererChoice = AskAnswererChoice(
                                choices = listOf(AskAnswerer.OPENAI, AskAnswerer.DEVICE),
                                chosen = AskAnswerer.OPENAI,
                                default = AskAnswerer.OPENAI,
                                title = { AskDefaults.choiceTitle(it, if (it == AskAnswerer.OPENAI) "GPT-6.1 Terra" else null) },
                                band = AskDisclosure.caption(AskAnswerer.OPENAI, chatGptPlan = true),
                                onChoose = {},
                            ),
                        )
                    }
                }
            }
        }
        capture("askSheetProvider")
    }

    /** An answer from the reader's own account, with its sources, footnote, actions and pill, and the field offering a follow-up. */
    @Test
    fun askSheetAnswered() = askConversation(followUps = 0, name = "askSheetAnswered")

    /** Three follow-ups: the earlier turns above, their sources closed, the latest with its own. */
    @Test
    fun askSheetConversation() = askConversation(followUps = 3, name = "askSheetConversation")

    private fun askConversation(followUps: Int, name: String) {
        val directory = java.nio.file.Files.createTempDirectory("sweep-ask").toFile()
        val engine = AskEngine(
            ScriptedAnswerModel(contextSize = 200_000, runsItsOwnToolLoop = true),
            AskIndexStore(directory),
            thread = AskThread().apply { markSeeded() },
        )
        fun source(ordinal: Int, text: String) = AskSource(
            ordinal = ordinal,
            passage = Passage(spineIndex = 2, ordinal = ordinal, start = ordinal * 400, end = ordinal * 400 + text.length, words = 12, text = text),
            priority = ordinal,
        )
        fun answer(text: String, source: AskSource) =
            AskAnswer(text = text, citations = listOf(source.ordinal), notYetRevealed = false, origin = AskAnswer.Origin.MODEL, sources = listOf(source))
        val turns = listOf(
            Triple("Who hurried past?", "The White Rabbit hurried past, muttering that he would be late.", "Oh dear! Oh dear! I shall be late!"),
            Triple("Why was he late?", "The story hasn't said; he only worries aloud about the time.", "It took a watch out of its waistcoat-pocket."),
            Triple("Where did he go?", "Down a large rabbit-hole under the hedge, and Alice went straight after him.", "It popped down a large rabbit-hole under the hedge."),
            Triple("What did she find at the bottom?", "A long, low hall lit by a row of lamps, with doors all round it, all locked.", "She found herself in a long, low hall."),
        ).take(followUps + 1)
        val earlier = turns.dropLast(1).mapIndexed { index, (question, text, quote) -> AskJob.Exchange(question, answer(text, source(index + 1, quote))) }
        val (question, text, quote) = turns.last()
        val boundary = ReadingBoundary(spineIndex = 2, charOffset = 4_000, chapterTitle = "Chapter I", pageNumber = 6)
        val job = AskJob("alice-uuid", question, boundary, "Alice's Adventures in Wonderland", AskAnswerer.OPENAI, earlier = earlier, engine = engine).also {
            it.state = AskJob.State.Answered(answer(text, source(turns.size, quote)))
        }
        try {
            compose.setContent {
                IssaTheme(darkTheme = false, eink = eink) {
                    CompositionLocalProvider(LocalAskMotion provides false) {
                        Column(Modifier.fillMaxSize().background(Palette.paper)) {
                            Spacer(Modifier.height(AppDriver.STATUS_BAR))
                            AskSheetContent(
                                notice = null,
                                isReady = true,
                                job = job,
                                chips = emptyList(),
                                question = "",
                                onQuestionChange = {},
                                isStillOpening = false,
                                actions = AskSheetActions(sourceTitle = { "Chapter I. Down the Rabbit-Hole" }),
                                focusesField = false,
                                answererChoice = AskAnswererChoice(
                                    choices = listOf(AskAnswerer.OPENAI, AskAnswerer.DEVICE),
                                    chosen = AskAnswerer.OPENAI,
                                    default = AskAnswerer.OPENAI,
                                    title = { AskDefaults.choiceTitle(it, if (it == AskAnswerer.OPENAI) "GPT-6.1 Terra" else null) },
                                    band = AskDisclosure.caption(AskAnswerer.OPENAI),
                                    onChoose = {},
                                ),
                                providerModel = "GPT-6.1 Terra",
                            )
                        }
                    }
                }
            }
            capture(name)
        } finally {
            directory.deleteRecursively()
        }
    }

    // 1.11.0: the series and the voice, each state drawn on its own as the sheets above are.

    private val seriesCaption = "Series searches Books 1–2 and sends excerpts from them alongside this book up to here."

    /** The compose state with one of the reader's accounts chosen, which is where the series and the card are offered. */
    private fun askSheetState(name: String, question: String = "", series: AskSeriesView? = null, voice: AskVoiceView? = AskVoiceView()) {
        compose.setContent {
            IssaTheme(darkTheme = false, eink = eink) {
                CompositionLocalProvider(LocalAskMotion provides false) {
                    Column(Modifier.fillMaxSize().background(Palette.paper)) {
                        Spacer(Modifier.height(AppDriver.STATUS_BAR))
                        AskSheetContent(
                            notice = null,
                            isReady = true,
                            job = null,
                            chips = AskSuggestions.chips(listOf("Alice", "White Rabbit")),
                            question = question,
                            onQuestionChange = {},
                            isStillOpening = false,
                            actions = AskSheetActions(),
                            focusesField = false,
                            answererChoice = AskAnswererChoice(
                                choices = listOf(AskAnswerer.OPENAI, AskAnswerer.DEVICE),
                                chosen = AskAnswerer.OPENAI,
                                default = AskAnswerer.OPENAI,
                                title = { AskDefaults.choiceTitle(it, if (it == AskAnswerer.OPENAI) "GPT-6.1 Terra" else null) },
                                band = AskDisclosure.caption(AskAnswerer.OPENAI, chatGptPlan = true),
                                onChoose = {},
                            ),
                            series = series,
                            voice = voice,
                        )
                    }
                }
            }
        }
        capture(name)
    }

    /**
     * Two earlier books on the phone and a third that is not: the two send
     * buttons with the caption that says what the series one takes, the
     * microphone at rest in the field, and the card offering the missing book.
     */
    @Test
    fun askSheetSeries() = askSheetState(
        "askSheetSeries",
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

    /** None of the earlier books here yet: the card offers them all, and Send is still one. */
    @Test
    fun askSheetSeriesOffer() = askSheetState(
        "askSheetSeriesOffer",
        series = AskSeriesView(
            card = AskSeriesCardView(
                AskSeriesDownloadPhase.Offer(
                    title = AskAICopy.SERIES_DOWNLOAD_ALL_TITLE,
                    detail = "Books 1–3 · 4.1 MB",
                    a11yLabel = AskAICopy.seriesDownloadAll("Books 1–3"),
                ),
            ),
        ),
    )

    @Test
    fun askSheetSeriesDownloading() = askSheetState(
        "askSheetSeriesDownloading",
        series = AskSeriesView(
            buttonTitle = "Ask Books 1–4",
            caption = seriesCaption,
            card = AskSeriesCardView(
                AskSeriesDownloadPhase.Downloading(AskAICopy.seriesDownloading("Books 1–3"), AskAICopy.SERIES_DOWNLOADING_DETAIL, fraction = 0.3),
            ),
        ),
    )

    @Test
    fun askSheetSeriesFailed() = askSheetState(
        "askSheetSeriesFailed",
        series = AskSeriesView(
            card = AskSeriesCardView(
                AskSeriesDownloadPhase.Failed(AskAICopy.seriesDownloadFailed("Books 1–2"), reason = "Not enough space on this device."),
                refusal = "Waiting for Wi-Fi to download this.",
            ),
        ),
    )

    /** Listening: what has been settled on in ink, what is still being heard in the quiet ink, and the series' buttons under it. */
    @Test
    fun askSheetVoiceListening() = askSheetState(
        "askSheetVoiceListening",
        question = "Who is the White Rabbit and why",
        series = AskSeriesView(buttonTitle = "Ask Books 1–3", caption = seriesCaption),
        voice = AskVoiceView(
            phase = AskVoiceSession.Phase.Listening,
            isListening = true,
            stableText = "Who is the White Rabbit",
            volatileText = "and why",
            level = { 0.7f },
        ),
    )

    /** The same with one Send, as the phone's own model or a follow-up has it. */
    @Test
    fun askSheetVoiceListeningAlone() = askSheetState(
        "askSheetVoiceListeningAlone",
        question = "Who is the White Rabbit and why",
        voice = AskVoiceView(
            phase = AskVoiceSession.Phase.Listening,
            isListening = true,
            stableText = "Who is the White Rabbit",
            volatileText = "and why",
            level = { 0.7f },
        ),
    )

    /** A dictation just ended, with a name the reader has met among what else was heard. */
    @Test
    fun askSheetVoiceChips() = askSheetState(
        "askSheetVoiceChips",
        question = "Who is the white rabbet?",
        voice = AskVoiceView(alternatives = listOf(AskVoiceAlternative("white rabbet", "White Rabbit", 11..22))),
    )

    /** The microphone refused: the reason, and the way to the system's settings. */
    @Test
    fun askSheetVoiceBanner() = askSheetState(
        "askSheetVoiceBanner",
        voice = AskVoiceView(banner = AskVoiceView.Banner.of(AskVoiceSession.Phase.Unavailable(AskVoiceFailure.MICROPHONE_PERMISSION_DENIED))),
    )

    // 1.12.0: what only a picture can check of the three ports (the Android
    // review's finding 9) — the colours of the highlight's rule and strip, the
    // server page's warning, Go to page's Go, and the book page in the footer.

    /**
     * A question asked about a passage the reader selected: the passage over
     * the question in a quote with the accent's rule beside it, and another
     * passage attached in the strip above the field, with its way off.
     */
    @Test
    fun askSheetHighlight() {
        val directory = java.nio.file.Files.createTempDirectory("sweep-ask-highlight").toFile()
        val engine = AskEngine(
            ScriptedAnswerModel(contextSize = 200_000, runsItsOwnToolLoop = true),
            AskIndexStore(directory),
            thread = AskThread().apply { markSeeded() },
        )
        val quote = "It was the White Rabbit, trotting slowly back again, and looking anxiously about as it went."
        val passage = Passage(spineIndex = 2, ordinal = 1, start = 400, end = 400 + quote.length, words = 17, text = quote)
        val source = AskSource(ordinal = 1, passage = passage, priority = 1)
        val boundary = ReadingBoundary(spineIndex = 2, charOffset = 4_000, chapterTitle = "Chapter I", pageNumber = 6)
        val job = AskJob(
            "alice-uuid", "Why is he anxious?", boundary, "Alice's Adventures in Wonderland", AskAnswerer.OPENAI,
            engine = engine, highlight = AskHighlight(quote, spineIndex = 2, end = 400 + quote.length),
        ).also {
            it.state = AskJob.State.Answered(
                AskAnswer(
                    text = "He has lost his gloves and fan, and fears the Duchess will have him executed.",
                    citations = listOf(1), notYetRevealed = false, origin = AskAnswer.Origin.MODEL, sources = listOf(source),
                ),
            )
        }
        try {
            compose.setContent {
                IssaTheme(darkTheme = false, eink = eink) {
                    CompositionLocalProvider(LocalAskMotion provides false) {
                        Column(Modifier.fillMaxSize().background(Palette.paper)) {
                            Spacer(Modifier.height(AppDriver.STATUS_BAR))
                            AskSheetContent(
                                notice = null,
                                isReady = true,
                                job = job,
                                chips = emptyList(),
                                question = "",
                                onQuestionChange = {},
                                isStillOpening = false,
                                actions = AskSheetActions(sourceTitle = { "Chapter I. Down the Rabbit-Hole" }),
                                focusesField = false,
                                answererChoice = AskAnswererChoice(
                                    choices = listOf(AskAnswerer.OPENAI, AskAnswerer.DEVICE),
                                    chosen = AskAnswerer.OPENAI,
                                    default = AskAnswerer.OPENAI,
                                    title = { AskDefaults.choiceTitle(it, if (it == AskAnswerer.OPENAI) "GPT-6.1 Terra" else null) },
                                    band = AskDisclosure.caption(AskAnswerer.OPENAI),
                                    onChoose = {},
                                ),
                                providerModel = "GPT-6.1 Terra",
                                highlight = AskHighlight("Oh my ears and whiskers, how late it's getting!", spineIndex = 2, end = 900),
                            )
                        }
                    }
                }
            }
            driver.waitForNode(hasTestTag("ask.highlight.strip"))
            check(driver.exists(hasTestTag("ask.question.highlighted"))) { "the question's quote is missing" }
            capture("askSheetHighlight")
        } finally {
            directory.deleteRecursively()
        }
    }

    /**
     * Adding a reader's own server, its address typed: what it is sent and
     * whose terms govern it, the warning for an address on the network in
     * the clear, the key, and Connect.
     */
    @Test
    fun customServer() {
        val directory = AskHarness.temporaryDirectory()
        val defaults = InMemoryKeyValueStore()
        val settings = PlaybackSettings(defaults, SignOutCentre())
        val coordinator = AskCoordinator(
            settings = settings,
            platform = CountingPlatform(),
            defaults = defaults,
            scope = deviceScope,
            store = AskIndexStore(directory),
            centre = SignOutCentre(),
            keys = AIKeys(TestTokens(), defaults),
        )
        try {
            compose.setContent {
                IssaTheme(darkTheme = false, eink = eink) {
                    Column(Modifier.fillMaxSize().background(Palette.paper)) {
                        Spacer(Modifier.height(AppDriver.STATUS_BAR))
                        CustomServerEntry(coordinator, onBack = {}, onDone = {})
                    }
                }
            }
            compose.onNodeWithTag("aiServer.url").performTextInput("http://192.168.1.20:11434")
            driver.waitForNode(hasTestTag("aiServer.httpWarning"))
            capture("customServer")
        } finally {
            coordinator.close()
            settings.close()
            directory.deleteRecursively()
        }
    }

    /**
     * A book with printed page numbers, opened in the reader: twelve pages
     * over three chapters, in words of the test's own.
     */
    private fun printedPagesBook(): ByteArray {
        val sentences = listOf(
            "The lamp on the landing had gone out, and the stairs were dark all the way down.",
            "She counted the steps aloud, as she had as a child, and lost count at the turn.",
            "Somewhere below, a door opened and shut again, and the house settled into quiet.",
        )
        fun page(number: Int) = "<p id=\"page$number\">" + sentences.joinToString(" ") + "</p>" +
            (1..5).joinToString("") { "<p>" + sentences.shuffled(java.util.Random(number * 10L + it)).joinToString(" ") + "</p>" }
        val chapters = (0 until 3).map { chapter ->
            val numbers = (chapter * 4 + 1)..(chapter * 4 + 4)
            com.benjaminissa.issareader.app.TestEpub.Chapter("c${chapter + 1}", "Chapter ${chapter + 1}", numbers.joinToString("") { page(it) })
        }
        val list = (1..12).joinToString("") { n -> "<li><a href=\"c${(n - 1) / 4 + 1}.xhtml#page$n\">$n</a></li>" }
        return com.benjaminissa.issareader.app.TestEpub.data(
            title = "The Stairs",
            chapters = chapters,
            navExtra = "<nav epub:type=\"page-list\"><ol>$list</ol></nav>",
        )
    }

    /** The reader on [printedPagesBook], with [style], and [sheet] shown over it. */
    internal fun showPrintedBook(
        style: ReaderStyle = ReaderStyle(),
        sheet: ReaderSheetKind? = null,
        pageTurn: PageTurnStyle = PageTurnStyle.SLIDE,
    ): ReaderOpening {
        val opening = ReaderOpening(printedPagesBook(), title = "The Stairs")
        val model = opening.model(deviceScope, Dispatchers.Main, style = style, scale = compose.density.density.toDouble())
        val defaults = InMemoryKeyValueStore().apply {
            putBoolean(SEEN_COACH_KEY, true)
            putBoolean(SEEN_NARRATION_TIP_KEY, true)
        }
        val settings = PlaybackSettings(InMemoryKeyValueStore()).apply {
            readerStyle = style
            this.pageTurn = pageTurn
            if (eink) einkMode = true
        }
        compose.setContent {
            IssaTheme(darkTheme = false, eink = eink) {
                ReaderView(
                    model, ReaderEnvironment(settings, testFonts, defaults, appScope = deviceScope),
                    onClose = {},
                    insets = ReaderInsets.Edges(AppDriver.STATUS_BAR, 24.dp),
                    presentSheet = sheet,
                )
            }
        }
        driver.waitFor { model.phase == ReaderModel.Phase.Ready && model.bookPages != null }
        check(model.bookPages?.source == BookPages.Source.REAL) { "the book's printed pages were not read" }
        return opening
    }

    /** Contents on a book with printed pages: Go to page with the book's range, and no "Estimated pages" under it. */
    @Test
    fun contentsGoToPage() {
        val opening = showPrintedBook(sheet = ReaderSheetKind.CONTENTS)
        try {
            driver.waitForNode(hasTestTag("contents.goToPage.field"))
            compose.onNodeWithTag("contents.goToPage.field").performTextInput("7")
            captureScreen("contentsGoToPage")
        } finally {
            opening.tearDown()
        }
    }

    /** The footer showing the printed page, as a tap on it chooses. */
    @Test
    fun readerBookPage() {
        val opening = showPrintedBook(style = ReaderStyle(progressDisplay = ReaderStyle.ProgressDisplay.BOOK_PAGE))
        try {
            driver.waitForNode(hasText("1 / 12"))
            capture("readerBookPage")
        } finally {
            opening.tearDown()
        }
    }

    /**
     * A page curling under a finger held 40 % of the way across, having gone
     * down in the lower half and moved up a little: the bottom corner lifted
     * and folded over, the next page beneath, and the bars where they were —
     * only the page curls. The iPhone's sweep has no such picture: its curl is
     * UIKit's, and this one is drawn by the app.
     */
    @Test
    fun readerCurl() {
        // E-Ink mode never curls: its turns are all None.
        if (eink) return
        val opening = showPrintedBook(pageTurn = PageTurnStyle.CURL)
        try {
            val density = compose.density.density
            val width = device.width.toFloat()
            val y = device.height * 0.62f
            val start = Offset((width - 30) * density, y * density)
            // Past the ten points a drag waits for, then 40 % of the width.
            val held = Offset((width - 30 - 10 - 0.4f * width) * density, (y - 40) * density)
            compose.onRoot().performTouchInput {
                down(start)
                moveTo(held)
            }
            capture("readerCurl")
            compose.onRoot().performTouchInput { up() }
        } finally {
            opening.tearDown()
        }
    }

    @Test
    fun libraryDark() {
        // E-Ink mode has no dark appearance to draw.
        if (eink) return
        driver.launch(signedIn = true, dark = true)
        driver.tab("Library")
        capture("library-dark")
    }

    @Test
    fun bookDetailDark() {
        if (eink) return
        bookDetail(dark = true)
        capture("bookDetail-dark")
    }

    // What Storyteller 3 adds (1.15.0), each screen light, dark and on a panel

    private fun three(dark: Boolean, book: String? = null, tab: String = "Library"): AppModel {
        // E-Ink mode has no dark appearance to draw.
        val app = driver.launch(signedIn = true, dark = dark, eink = eink, storyteller3 = Storyteller3()).app
        driver.waitFor { app.shelves.state.value.shelves != null }
        driver.tab(tab)
        if (book != null) {
            app.requestBook(book, AppModel.PendingBook.Destination.DETAILS)
            driver.waitForNode(hasTestTag("bookDetail.editRating"))
        }
        return app
    }

    /** A screen in light and, where there is one, in dark. */
    private fun each(screen: String, isWindow: Boolean = false, dark: Boolean = false, draw: (dark: Boolean) -> Unit) {
        if (dark && eink) return
        draw(dark)
        val name = if (dark) "$screen-dark" else screen
        if (isWindow) captureScreen(name) else capture(name)
    }

    private fun reveal(tag: String) {
        compose.onNodeWithTag(tag).performScrollTo()
        driver.settle()
    }

    private fun ratedBook(dark: Boolean) { three(dark, Storyteller3.TIME_WAR) }

    @Test fun bookRated() = each("bookRated", draw = ::ratedBook)

    @Test fun bookRatedDark() = each("bookRated", dark = true, draw = ::ratedBook)

    private fun madeBook(dark: Boolean) {
        three(dark, FixtureLibrary.READALONG_UUID)
        reveal("bookDetail.readAlong")
    }

    @Test fun bookReadAlong() = each("bookReadAlong", draw = ::madeBook)

    @Test fun bookReadAlongDark() = each("bookReadAlong", dark = true, draw = ::madeBook)

    private fun workingBook(dark: Boolean) {
        three(dark, Storyteller3.PRIDE)
        reveal("bookDetail.readAlong")
    }

    @Test fun bookReadAlongMaking() = each("bookReadAlongMaking", draw = ::workingBook)

    private fun unmadeBook(dark: Boolean) {
        three(dark, Storyteller3.TIME_WAR)
        reveal("bookDetail.readAlong")
    }

    @Test fun bookReadAlongUnmade() = each("bookReadAlongUnmade", draw = ::unmadeBook)

    private fun quality(dark: Boolean) {
        madeBook(dark)
        tap("bookDetail.grade")
        driver.waitForNode(hasTestTag("screen.readAlongQuality"))
    }

    @Test fun readAlongQuality() = each("readAlongQuality", isWindow = true, draw = ::quality)

    @Test fun readAlongQualityDark() = each("readAlongQuality", isWindow = true, dark = true, draw = ::quality)

    private fun ratingEditor(dark: Boolean) {
        three(dark, Storyteller3.TIME_WAR)
        tap("bookDetail.editRating")
        driver.waitForNode(hasTestTag("rating.save"))
    }

    @Test fun ratingEditor() = each("ratingEditor", isWindow = true, draw = ::ratingEditor)

    @Test fun ratingEditorDark() = each("ratingEditor", isWindow = true, dark = true, draw = ::ratingEditor)

    private fun ratingDetails(dark: Boolean) {
        three(dark, Storyteller3.TIME_WAR)
        reveal("bookDetail.review")
        tap("bookDetail.review")
        driver.waitForNode(hasTestTag("review.scores"))
    }

    @Test fun ratingDetails() = each("ratingDetails", isWindow = true, draw = ::ratingDetails)

    @Test fun ratingDetailsDark() = each("ratingDetails", isWindow = true, dark = true, draw = ::ratingDetails)

    private fun shelfPicker(dark: Boolean) {
        three(dark, Storyteller3.FRANKENSTEIN)
        reveal("bookDetail.editShelves")
        tap("bookDetail.editShelves")
        driver.waitForNode(hasTestTag("screen.editShelves"))
        driver.waitForNode(hasText("This book matches its rules"))
    }

    @Test fun shelfPicker() = each("shelfPicker", isWindow = true, draw = ::shelfPicker)

    @Test fun shelfPickerDark() = each("shelfPicker", isWindow = true, dark = true, draw = ::shelfPicker)

    private fun newShelf(dark: Boolean) {
        shelfPicker(dark)
        tap("shelves.new")
        driver.waitForNode(hasTestTag("screen.newShelf"))
    }

    @Test fun newShelf() = each("newShelf", isWindow = true, draw = ::newShelf)

    private fun shelvesRail(dark: Boolean) {
        three(dark)
        driver.scrollTo(hasTestTag("rail.shelves"))
    }

    @Test fun browseShelves() = each("browseShelves", draw = ::shelvesRail)

    @Test fun browseShelvesDark() = each("browseShelves", dark = true, draw = ::shelvesRail)

    private fun openShelf(dark: Boolean, uuid: String) {
        three(dark)
        driver.openShelf(uuid)
    }

    private fun shelf(dark: Boolean) = openShelf(dark, Storyteller3.FAVOURITES)

    @Test fun shelf() = each("shelf", draw = ::shelf)

    @Test fun shelfDark() = each("shelf", dark = true, draw = ::shelf)

    private fun smartShelf(dark: Boolean) = openShelf(dark, Storyteller3.GOTHIC)

    @Test fun shelfSmart() = each("shelfSmart", draw = ::smartShelf)

    private fun rules(dark: Boolean) {
        smartShelf(dark)
        tap("shelf.editRules")
        driver.waitForNode(hasTestTag("screen.shelfRules"))
        // What matches is asked for a moment after the last change.
        driver.settle()
        driver.waitForNode(hasText("3 books match"))
    }

    @Test fun shelfRules() = each("shelfRules", isWindow = true, draw = ::rules)

    @Test fun shelfRulesDark() = each("shelfRules", isWindow = true, dark = true, draw = ::rules)

    private fun rule(dark: Boolean) {
        rules(dark)
        tap("rules.row.2")
        driver.waitForNode(hasTestTag("rule.remove"))
    }

    @Test fun shelfRule() = each("shelfRule", isWindow = true, draw = ::rule)

    private fun addRule(dark: Boolean) {
        rules(dark)
        tap("rules.add")
        driver.waitForNode(hasTestTag("screen.ruleSubjects"))
    }

    @Test fun shelfRuleAdd() = each("shelfRuleAdd", isWindow = true, draw = ::addRule)

    private fun advanced(dark: Boolean) {
        three(dark, tab = "Settings")
        driver.scrollTo(hasText("Advanced"))
        compose.onNode(hasText("Advanced") and hasClickAction()).performClick()
        driver.waitForNode(hasTestTag("settings.serverVersion"))
    }

    @Test fun settingsAdvanced() = each("settingsAdvanced", draw = ::advanced)

    @Test fun settingsAdvancedDark() = each("settingsAdvanced", dark = true, draw = ::advanced)

    private fun bookDetail(dark: Boolean) {
        val environment = driver.launch(signedIn = true, dark = dark, eink = eink)
        driver.tab("Library")
        environment.app.requestBook(TIME_WAR, AppModel.PendingBook.Destination.DETAILS)
        driver.waitForNode(hasText("Rate"))
    }

    companion object {
        const val TIME_WAR = "33333333-3333-4333-8333-333333333333"
    }
}

@Config(qualifiers = "w375dp-h667dp-xxhdpi")
class Sweep375ScreenshotTest : SweepScreenshotTest(Sweep.SE)

@Config(qualifiers = "w402dp-h874dp-xxhdpi")
class Sweep402ScreenshotTest : SweepScreenshotTest(Sweep.PRO)

@Config(qualifiers = "w440dp-h956dp-xxhdpi")
class Sweep440ScreenshotTest : SweepScreenshotTest(Sweep.PRO_MAX)

@Config(qualifiers = "w360dp-h800dp-xxhdpi")
class Sweep360ScreenshotTest : SweepScreenshotTest(Sweep.COMPACT)

@Config(qualifiers = "w412dp-h915dp-xxhdpi")
class Sweep412ScreenshotTest : SweepScreenshotTest(Sweep.PIXEL)

/** The same screens in E-Ink mode, written beside the others as `<screen>-eink.png`. */
@Config(qualifiers = "w375dp-h667dp-xxhdpi")
class SweepEInk375ScreenshotTest : SweepScreenshotTest(Sweep.SE, eink = true)

@Config(qualifiers = "w402dp-h874dp-xxhdpi")
class SweepEInk402ScreenshotTest : SweepScreenshotTest(Sweep.PRO, eink = true)

@Config(qualifiers = "w440dp-h956dp-xxhdpi")
class SweepEInk440ScreenshotTest : SweepScreenshotTest(Sweep.PRO_MAX, eink = true)

@Config(qualifiers = "w360dp-h800dp-xxhdpi")
class SweepEInk360ScreenshotTest : SweepScreenshotTest(Sweep.COMPACT, eink = true)

@Config(qualifiers = "w412dp-h915dp-xxhdpi")
class SweepEInk412ScreenshotTest : SweepScreenshotTest(Sweep.PIXEL, eink = true)
