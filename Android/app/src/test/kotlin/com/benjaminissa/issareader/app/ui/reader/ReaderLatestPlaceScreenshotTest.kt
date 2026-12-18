package com.benjaminissa.issareader.app.ui.reader

import androidx.compose.ui.test.hasTestTag
import androidx.compose.ui.test.hasText
import androidx.compose.ui.test.junit4.createComposeRule
import com.benjaminissa.issareader.app.OpeningServer
import com.benjaminissa.issareader.app.SharedFixtures
import com.benjaminissa.issareader.app.model.PlaybackSettings
import com.benjaminissa.issareader.app.reader.ReaderModel
import com.benjaminissa.issareader.app.reader.ReaderServices
import com.benjaminissa.issareader.app.temporaryDirectory
import com.benjaminissa.issareader.app.ui.fixture.AppDriver
import com.benjaminissa.issareader.app.ui.fixture.Sweep
import com.benjaminissa.issareader.core.InMemoryKeyValueStore
import com.benjaminissa.issareader.core.download.BookContentService
import com.benjaminissa.issareader.core.model.ReadiumLocator
import com.benjaminissa.issareader.core.model.StoredPosition
import com.benjaminissa.issareader.testing.Fixtures
import com.benjaminissa.issareader.ui.IssaTheme
import com.github.takahirom.roborazzi.captureScreenRoboImage
import androidx.compose.ui.unit.dp
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import org.junit.After
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode
import java.io.File

/**
 * The question asked when another device has read further in the open book
 * (1.12.1, build 85): the reader on a page of Alice with the dialog up, at the
 * layout sweep's six widths, for reading by eye beside the iPhone's alert.
 * Written to `build/sweep/<width>/readerLatestPlace.png`, beside the sweep's
 * own pictures, though not one of its classes: the sweep's script runs only
 * `*Sweep*ScreenshotTest`, so its contact sheets are not changed by this.
 *
 * A dialog is a window of its own, so the whole screen is captured.
 */
@RunWith(RobolectricTestRunner::class)
@GraphicsMode(GraphicsMode.Mode.NATIVE)
abstract class ReaderLatestPlaceScreenshotTest(private val device: Sweep.Device, fold: Boolean = false) {
    @get:Rule val compose = Sweep.display(createComposeRule(), fold = fold)

    @get:Rule val temp = TemporaryFolder()

    private val driver by lazy { AppDriver(compose, temp.root, "build/sweep/${device.width}/timed-out.png") }

    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main)
    private val uuid = "latest-place-shot-${device.width}"
    private val directory: File = temporaryDirectory("issa-latest-place-shot")

    /** Where this phone left the book: a page into Chapter I. */
    private val here = StoredPosition(
        locator = ReadiumLocator(
            href = "OEBPS/6260297267691793459_11-h-1.htm.xhtml",
            type = "application/xhtml+xml",
            locations = ReadiumLocator.Locations(progression = 0.1),
        ),
        timestamp = 1_766_000_000_000.0,
    )
    private val server = OpeningServer(here)

    @After
    fun tearDown() {
        scope.cancel()
        server.close()
        directory.deleteRecursively()
    }

    @Test
    fun readerLatestPlace() {
        BookContentService.localUrl(directory, uuid, BookContentService.Format.EBOOK).writeBytes(Fixtures.epub("alice.epub").readBytes())
        val services = ReaderServices(
            scope = scope, fonts = testFonts, makeMediaBackend = { QuietBackend() },
            scale = compose.density.density.toDouble(), io = Dispatchers.Main,
        )
        val model = ReaderModel(SharedFixtures.book("Alice’s Adventures in Wonderland", uuid = uuid), server.session(), services)
        model.booksDirectory = directory
        model.enqueuePosition = { _, _, _ -> true }
        val defaults = InMemoryKeyValueStore().apply {
            putBoolean(SEEN_COACH_KEY, true)
            putBoolean(SEEN_NARRATION_TIP_KEY, true)
        }
        val settings = PlaybackSettings(InMemoryKeyValueStore())
        compose.setContent {
            IssaTheme(darkTheme = false) {
                ReaderView(
                    model, ReaderEnvironment(settings, testFonts, defaults, appScope = scope),
                    onClose = {},
                    insets = ReaderInsets.Edges(AppDriver.STATUS_BAR, 24.dp),
                )
            }
        }
        driver.waitFor { model.phase == ReaderModel.Phase.Ready || model.phase is ReaderModel.Phase.Failed }
        check(model.phase == ReaderModel.Phase.Ready) { "the book did not open: ${model.phase}" }

        // Another device has since read on into Chapter V, and saved it later.
        val epubPackage = checkNotNull(model.epubPackage)
        val chapterFive = 6
        val there = StoredPosition(
            locator = ReadiumLocator(
                href = epubPackage.spine[chapterFive].href,
                type = "application/xhtml+xml",
                title = "CHAPTER V. Advice from a Caterpillar",
                locations = ReadiumLocator.Locations(progression = 0.4, totalProgression = epubPackage.bookProgress(chapterFive, 0.4)),
            ),
            timestamp = here.timestamp + 3_600_000,
        )
        model.fetchLatestPosition = { there }
        compose.runOnIdle { model.checkLatestPlace() }
        driver.waitFor { model.latestPlaceOffer != null }
        driver.waitForNode(hasTestTag("reader.latestPlace.goThere"))
        driver.waitForNode(hasText(ReaderModel.LATEST_PLACE_TITLE))

        compose.mainClock.advanceTimeBy(1_000)
        driver.waitFor { true }
        captureScreenRoboImage("build/sweep/${device.width}/readerLatestPlace.png")
    }
}

@Config(qualifiers = "w360dp-h800dp-xxhdpi")
class ReaderLatestPlace360ScreenshotTest : ReaderLatestPlaceScreenshotTest(Sweep.COMPACT)

@Config(qualifiers = "w375dp-h667dp-xxhdpi")
class ReaderLatestPlace375ScreenshotTest : ReaderLatestPlaceScreenshotTest(Sweep.SE)

@Config(qualifiers = "w402dp-h874dp-xxhdpi")
class ReaderLatestPlace402ScreenshotTest : ReaderLatestPlaceScreenshotTest(Sweep.PRO)

@Config(qualifiers = "w412dp-h915dp-xxhdpi")
class ReaderLatestPlace412ScreenshotTest : ReaderLatestPlaceScreenshotTest(Sweep.PIXEL)

@Config(qualifiers = "w440dp-h956dp-xxhdpi")
class ReaderLatestPlace440ScreenshotTest : ReaderLatestPlaceScreenshotTest(Sweep.PRO_MAX)

/** A foldable's inner display, open flat: the reader in a spread either side of the hinge. */
@Config(qualifiers = "w707dp-h823dp-xxhdpi")
class ReaderLatestPlace707ScreenshotTest : ReaderLatestPlaceScreenshotTest(Sweep.FOLD, fold = true)
