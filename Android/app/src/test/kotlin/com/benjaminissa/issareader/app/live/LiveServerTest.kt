package com.benjaminissa.issareader.app.live

import android.content.Context
import android.os.Looper
import androidx.activity.ComponentActivity
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.height
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.semantics.SemanticsActions
import androidx.compose.ui.semantics.SemanticsNode
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.semantics.getOrNull
import androidx.compose.ui.test.SemanticsMatcher
import androidx.compose.ui.test.click
import androidx.compose.ui.test.hasContentDescription
import androidx.compose.ui.test.hasSetTextAction
import androidx.compose.ui.test.hasTestTag
import androidx.compose.ui.test.hasText
import androidx.compose.ui.test.isSelectable
import androidx.compose.ui.test.junit4.createAndroidComposeRule
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onRoot
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollTo
import androidx.compose.ui.test.performScrollToNode
import androidx.compose.ui.test.performTextReplacement
import androidx.compose.ui.test.performTouchInput
import androidx.compose.ui.unit.dp
import androidx.test.core.app.ApplicationProvider
import androidx.work.Configuration
import androidx.work.WorkInfo
import androidx.work.WorkManager
import androidx.work.WorkQuery
import androidx.work.testing.WorkManagerTestInitHelper
import com.benjaminissa.issareader.app.download.WorkManagerTransferBackend
import com.benjaminissa.issareader.app.model.AppModel
import com.benjaminissa.issareader.app.model.BookHistory
import com.benjaminissa.issareader.app.processStorageRoot
import com.benjaminissa.issareader.app.ui.fixture.Sweep
import com.benjaminissa.issareader.app.ui.reader.SEEN_COACH_KEY
import com.benjaminissa.issareader.app.ui.reader.SEEN_NARRATION_TIP_KEY
import com.benjaminissa.issareader.app.ui.shell.AppEnvironment
import com.benjaminissa.issareader.app.ui.shell.IssaRoot
import com.benjaminissa.issareader.core.InMemoryKeyValueStore
import com.benjaminissa.issareader.core.download.BookContentService
import com.benjaminissa.issareader.core.download.DownloadManager
import com.benjaminissa.issareader.core.networking.ApiClient
import com.benjaminissa.issareader.core.networking.TokenProviding
import com.benjaminissa.issareader.core.sync.HistoryEvent
import com.benjaminissa.issareader.ui.IssaTheme
import com.benjaminissa.issareader.ui.Palette
import com.github.takahirom.roborazzi.captureRoboImage
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import org.junit.Assert.fail
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode
import java.io.File
import java.net.URI
import java.util.concurrent.Executors

/**
 * `LiveCheckTest`'s checks with no phone or emulator: the whole app, screens
 * and all, in this JVM against a real Storyteller. Everything it says to the
 * server goes over the network by the app's own client, and its books are
 * fetched, unpacked and laid out by the app's own reader. What is not real is
 * Android itself: Robolectric's stands in, nothing is heard, and there is no
 * Keystore.
 *
 * Run by `scripts/android-live-check.sh <server> <label> --jvm`, which sets
 * the server up, approves the pairing code this writes out, and judges on the
 * server what a screen cannot show. The build leaves this class out of every
 * run without `ISSA_LIVE_SERVER`.
 */
@RunWith(RobolectricTestRunner::class)
@GraphicsMode(GraphicsMode.Mode.NATIVE)
@Config(qualifiers = "w411dp-h891dp-xhdpi")
class LiveServerTest {
    @get:Rule val compose = createAndroidComposeRule<ComponentActivity>()

    @get:Rule val temp = TemporaryFolder()

    private fun setting(name: String): String? = System.getenv("ISSA_LIVE_$name")?.takeIf { it.isNotEmpty() }

    private val out by lazy { File(checkNotNull(setting("OUT")) { "ISSA_LIVE_OUT is not set" }).apply { mkdirs() } }
    private val failures = mutableListOf<String>()
    private var shots = 0
    private lateinit var environment: AppEnvironment
    private val app: AppModel get() = environment.app

    /** One method, for `LiveCheckTest`'s reason: each check needs the one before it. */
    @Test
    fun theReleaseChecksAgainstALiveServer() {
        val server = checkNotNull(setting("SERVER"))
        try {
            val context = ApplicationProvider.getApplicationContext<Context>()
            WorkManagerTestInitHelper.initializeTestWorkManager(
                context,
                Configuration.Builder().setExecutor(Executors.newCachedThreadPool()).build(),
                WorkManagerTestInitHelper.ExecutorsMode.PRESERVE_EXECUTORS,
            )
            environment = Sweep.environment(temp.root, signedIn = false, live = ApiClient.sharedHttpClient)
            // As the graph makes it: the app's own downloader.
            app.useDownloads(
                DownloadManager(
                    baseUrl = URI("http://localhost/"),
                    tokens = object : TokenProviding {
                        override suspend fun currentToken(): String? = null
                        override suspend fun invalidate() = Unit
                    },
                    preferences = InMemoryKeyValueStore(),
                    dispatcher = Dispatchers.Main,
                    destinationFor = { job -> BookContentService.localUrl(BookContentService.defaultDirectory(), job.bookUuid, job.format) },
                    makeBackend = { events -> WorkManagerTransferBackend(context, ApiClient.sharedHttpClient, events) },
                    awaitsReconfigure = true,
                ),
            )
            environment.readerEnvironment()?.defaults?.apply {
                putBoolean(SEEN_COACH_KEY, true)
                putBoolean(SEEN_NARRATION_TIP_KEY, true)
            }
            compose.setContent {
                IssaTheme(darkTheme = false, eink = false) {
                    Column(Modifier.fillMaxSize().background(Palette.paper)) {
                        Spacer(Modifier.height(32.dp))
                        IssaRoot(environment)
                    }
                }
            }
            app.startRestore()

            val landed = signIn(server)
            record("signIn", landed, if (landed) "paired with device code" else "never reached the library")
            if (landed) {
                sessionSurvives()
                serverVersion()
                statusLabel()
                readAPage()
                record("sessionAtEnd", signedIn(), if (signedIn()) "still signed in" else "signed out: ${app.phase}")
            }
        } finally {
            File(processStorageRoot, "files/Logs/current.log").takeIf { it.exists() }?.copyTo(File(out, "current.log"), overwrite = true)
        }
        if (failures.isNotEmpty()) fail(failures.joinToString("\n"))
    }

    // Checks

    private fun signIn(server: String): Boolean {
        if (!await(30) { exists(hasTestTag("field.serverAddress")) }) return false
        compose.onNodeWithTag("field.serverAddress").performTextReplacement(server)
        capture("typed")
        compose.onNode(hasText("Use a device code")).performClick()
        // The code by its spoken shape, a character at a time.
        val shape = Regex("[A-Z0-9]( [A-Z0-9-]){6,}")
        val isCode = SemanticsMatcher("is a pairing code") { node -> node.spoken()?.matches(shape) == true }
        if (!await(60) { exists(isCode) }) {
            capture("no-code")
            return false
        }
        val code = checkNotNull(compose.onNode(isCode, useUnmergedTree = true).fetchSemanticsNode().spoken()).replace(" ", "")
        capture("code")
        File(out, "code.txt.part").apply { writeText(code) }.renameTo(File(out, "code.txt"))
        val landed = await(240) { signedIn() && app.books.isNotEmpty() }
        if (!landed) capture("not-signed-in")
        return landed
    }

    /** Covers are what signed the iPhone's 1.2.0 out: 3.x answers their route with a redirect. */
    private fun sessionSurvives() {
        tab("Library")
        val cell = SemanticsMatcher("is a book or a rail") { it.tag()?.let { tag -> tag.startsWith("cell.book.") || tag.startsWith("rail.") } == true }
        val shown = await(90) { exists(cell) }
        record("library", shown, if (shown) "the library shows ${app.books.size} books" else "no rail or book cell appeared")
        await(30) { false }
        capture("library")
        record("session", signedIn(), if (signedIn()) "still signed in 30 s after the covers" else "while covers loaded: ${app.phase}")
    }

    private fun serverVersion() {
        tab("Settings")
        compose.onNodeWithTag("screen.settings").performScrollToNode(hasText("Advanced"))
        compose.onNode(hasText("Advanced")).performClick()
        settle()
        compose.onNodeWithTag("screen.settings").performScrollToNode(hasTestTag("settings.serverVersion"))
        capture("advanced")
        val shown = compose.onNodeWithTag("settings.serverVersion").fetchSemanticsNode().config
            .getOrNull(SemanticsProperties.StateDescription).orEmpty()
        val expected = setting("EXPECT_VERSION")
        record("serverVersion", shown == expected, "shows \"$shown\", expected \"$expected\"")
        val wanted = if (expected.orEmpty().startsWith("3")) "Yes" else "Needs Storyteller 3"
        compose.onNodeWithTag("screen.settings").performScrollToNode(hasTestTag("settings.feature.shelves"))
        capture("advancedFeatures")
        val shelves = compose.onNodeWithTag("settings.feature.shelves").fetchSemanticsNode().config
            .getOrNull(SemanticsProperties.StateDescription).orEmpty()
        record("serverFeatures", shelves == wanted, "Shelves says \"$shelves\", expected \"$wanted\"")
    }

    private fun statusLabel() {
        val expected = setting("STATUS_LABEL")
        tab("Library")
        compose.onNode(hasSetTextAction()).performTextReplacement(checkNotNull(setting("STATUS_TITLE")))
        val cell = hasTestTag("cell.book.${setting("STATUS_BOOK")}")
        if (!await(20) { exists(cell) }) {
            capture("no-status-book")
            return record("statusLabel", false, "\"${setting("STATUS_TITLE")}\" is not in the library")
        }
        compose.onAllNodes(cell)[0].performClick()
        val pill = hasContentDescription("Change reading status") or hasContentDescription("Set reading status")
        if (!await(20) { exists(pill) }) {
            capture("no-status")
            return record("statusLabel", false, "no status pill")
        }
        settle()
        capture("status")
        val shown = compose.onAllNodes(pill, useUnmergedTree = true)[0].fetchSemanticsNode().config
            .getOrNull(SemanticsProperties.StateDescription).orEmpty()
        record("statusLabel", shown == expected, "\"${setting("STATUS_TITLE")}\" shows \"$shown\", expected \"$expected\"")
        compose.onNode(hasContentDescription("Back"), useUnmergedTree = true).performClick()
        settle()
    }

    /**
     * Opens a book over the network, turns three pages with taps, and jumps
     * two chapters on; then goes back to the page it jumped from, by Sync
     * history, as a reader does. The script asks the server where the book is.
     */
    private fun readAPage() {
        val uuid = checkNotNull(setting("READ_BOOK"))
        compose.runOnUiThread { app.open(URI("issareader://book/$uuid")) }
        val page = SemanticsMatcher("is the page") { it.config.getOrNull(SemanticsProperties.StateDescription)?.startsWith("Page") == true }
        if (!await(180) { app.visibleReader?.book?.uuid == uuid && exists(page) }) {
            capture("reader-never-ready")
            return record("readerOpened", false, "no page within 180 s")
        }
        settle()
        val model = checkNotNull(app.visibleReader)
        fun place() = model.chapterIndex to model.pageIndex
        val before = place()
        capture("reader")
        repeat(3) {
            compose.onAllNodes(page, useUnmergedTree = true)[0].performTouchInput { click(Offset(width - 24.dp.toPx(), centerY)) }
            await(2) { false }
        }
        val after = place()
        capture("reader-turned")
        record("readerOpened", after != before, "turned from $before to $after")

        await(5) { false }
        compose.runOnUiThread { app.scope.launch { model.go(toChapter = minOf(model.chapterIndex + 2, checkNotNull(model.epubPackage).spine.lastIndex)) } }
        val jumped = await(30) { place().first > after.first && events(uuid).any { it.kind == HistoryEvent.Kind.BEFORE_MOVE } }
        settle()
        if (!jumped) return record("historyBack", false, "the jump left no line")
        await(5) { false }
        if (!exists(hasTestTag("reader.more"))) compose.onRoot().performTouchInput { click(center) }
        await(5) { exists(hasTestTag("reader.more")) }
        compose.onNodeWithTag("reader.more").performClick()
        settle()
        compose.onNodeWithTag("reader.menu.history").performClick()
        await(10) { exists(hasTestTag("history.moment")) }
        settle()
        capture("history")
        val row = SemanticsMatcher("left by the jump") { it.tag() == "history.moment" && it.spoken()?.contains("Before going to") == true }
        compose.onAllNodes(row)[0].performScrollTo().performClick()
        val returned = await(30) { place() == after }
        settle()
        capture("history-back")
        val delivered = await(30) { runBlocking { app.history.standing(uuid) } is BookHistory.Standing.UpToDate }
        record(
            "historyBack", returned && delivered,
            "jumped from $after, back at ${place()}, ${if (delivered) "and the server has it" else "not delivered"}",
        )
        compose.runOnUiThread { compose.activity.onBackPressedDispatcher.onBackPressed() }
        val closed = await(15) { app.visibleReader == null }
        record("readerClosed", closed, if (closed) "Back closed the reader" else "Back left the reader up")
        await(5) { false }
    }

    // Helpers

    private fun events(uuid: String): List<HistoryEvent> = runBlocking { app.history.events(uuid) }

    private fun signedIn() = app.phase == AppModel.Phase.READY && !exists(hasTestTag("screen.signIn")) && !exists(hasText("Your session has ended."))

    /**
     * Runs the app in real time, its main thread's clock with the world's,
     * until [condition] holds or [seconds] are up: the server's answers come
     * when they come, and the pairing asks again on a timer.
     */
    private fun await(seconds: Int, condition: () -> Boolean): Boolean {
        val deadline = System.nanoTime() + seconds * 1_000_000_000L
        while (true) {
            letDownloadsRun()
            compose.mainClock.advanceTimeBy(STEP)
            shadowOf(Looper.getMainLooper()).idleFor(java.time.Duration.ofMillis(STEP))
            if (condition()) return true
            if (System.nanoTime() > deadline) return false
            Thread.sleep(STEP)
        }
    }

    /** WorkManager's test driver runs nothing until it is told the network is there. */
    private fun letDownloadsRun() {
        val context = ApplicationProvider.getApplicationContext<Context>()
        val waiting = WorkManager.getInstance(context).getWorkInfos(WorkQuery.fromStates(WorkInfo.State.ENQUEUED)).get()
        waiting.forEach { WorkManagerTestInitHelper.getTestDriver(context)?.setAllConstraintsMet(it.id) }
    }

    private fun settle() {
        await(1) { false }
    }

    private fun exists(matcher: SemanticsMatcher) = compose.onAllNodes(matcher, useUnmergedTree = true).fetchSemanticsNodes().isNotEmpty()

    private fun tab(title: String) {
        compose.onNode(hasText(title) and isSelectable()).performClick()
        settle()
    }

    private fun capture(name: String) {
        shots += 1
        compose.onRoot().captureRoboImage(File(out, "%02d-%s.png".format(shots, name)))
    }

    private fun record(check: String, passed: Boolean, detail: String) {
        File(out, "checks.txt").appendText("$check ${if (passed) "PASS" else "FAIL"} $detail\n")
        if (!passed) failures += "$check: $detail"
    }

    private fun SemanticsNode.tag() = config.getOrNull(SemanticsProperties.TestTag)

    private fun SemanticsNode.spoken() = config.getOrNull(SemanticsProperties.ContentDescription)?.firstOrNull()

    private companion object {
        const val STEP = 50L
    }
}
