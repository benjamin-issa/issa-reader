package com.benjaminissa.issareader.app.ui.settings

import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.ui.test.hasTestTag
import androidx.compose.ui.test.hasText
import androidx.compose.ui.test.junit4.createComposeRule
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.performClick
import com.benjaminissa.issareader.app.TestTokens
import com.benjaminissa.issareader.app.ask.AIKeys
import com.benjaminissa.issareader.app.ask.AskCoordinator
import com.benjaminissa.issareader.app.ask.AskHarness
import com.benjaminissa.issareader.app.ask.CountingPlatform
import com.benjaminissa.issareader.app.ask.FakeDownloads
import com.benjaminissa.issareader.app.ask.FakeSearchModel
import com.benjaminissa.issareader.app.ask.SearchModelCopy
import com.benjaminissa.issareader.app.model.AppModel
import com.benjaminissa.issareader.app.model.PlaybackSettings
import com.benjaminissa.issareader.app.model.SignOutCentre
import com.benjaminissa.issareader.app.ui.shell.AppEnvironment
import com.benjaminissa.issareader.app.ui.shell.LocalAppEnvironment
import com.benjaminissa.issareader.app.model.NowPlayingController
import com.benjaminissa.issareader.app.model.BrowserSignInModel
import com.benjaminissa.issareader.app.model.DeviceSignInModel
import com.benjaminissa.issareader.ask.AskIndexStore
import com.benjaminissa.issareader.core.InMemoryKeyValueStore
import com.benjaminissa.issareader.core.download.DownloadsInventory
import com.benjaminissa.issareader.core.model.ByteCountText
import com.benjaminissa.issareader.core.networking.MonitoredReachability
import com.benjaminissa.issareader.ui.IssaTheme
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.awaitCancellation
import kotlinx.coroutines.cancel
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
 * The search model on Downloads & storage (1.12.1): its own band in the
 * storage bar and a row with its size, whose Remove asks the card's
 * question and removes through Ask, remembered as declined. It may have
 * arrived with an account, so this is where a reader looking for the room
 * finds it.
 */
@RunWith(RobolectricTestRunner::class)
@GraphicsMode(GraphicsMode.Mode.NATIVE)
@Config(qualifiers = "w402dp-h2400dp-xxhdpi")
class DownloadsSearchModelTest {
    @get:Rule val compose = createComposeRule()

    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Unconfined)
    private val directory = AskHarness.temporaryDirectory()
    private val defaults = InMemoryKeyValueStore()
    private val settings = PlaybackSettings(defaults, SignOutCentre()).also { it.askEnabled = true }
    private val model = FakeSearchModel(installed = true)
    private val coordinator = AskCoordinator(
        settings = settings,
        platform = CountingPlatform(),
        defaults = defaults,
        scope = scope,
        store = AskIndexStore(directory),
        centre = SignOutCentre(),
        keys = AIKeys(TestTokens(), defaults),
        searchModel = model,
        searchModelDownloads = FakeDownloads(model),
    )
    private val app = AppModel(keychain = TestTokens(), defaults = defaults, reachability = MonitoredReachability(), scope = scope)

    @After
    fun tearDown() {
        coordinator.close()
        settings.close()
        scope.cancel()
        directory.deleteRecursively()
    }

    private val bytes = 164_626_432L
    private val inventory = DownloadsInventory.make(
        books = emptyList(),
        downloaded = emptySet(),
        sizes = DownloadsInventory.Sizes(searchModelBytes = bytes, freeBytes = 10_000_000_000),
    )

    private fun show(inventory: DownloadsInventory = this.inventory) {
        val environment = AppEnvironment(
            app = app,
            nowPlaying = NowPlayingController(scope),
            settings = settings,
            browserSignIn = { url -> BrowserSignInModel(url, scope) { awaitCancellation() } },
            deviceSignIn = { url -> DeviceSignInModel(url, scope) },
            isBrowserSupported = { true },
            ask = coordinator,
        )
        compose.setContent {
            IssaTheme(darkTheme = false) {
                CompositionLocalProvider(LocalAppEnvironment provides environment) {
                    DownloadsScreen(app, onBack = {}, scanned = inventory)
                }
            }
        }
        compose.waitForIdle()
    }

    private fun exists(matcher: androidx.compose.ui.test.SemanticsMatcher) =
        compose.onAllNodes(matcher, useUnmergedTree = true).fetchSemanticsNodes().isNotEmpty()

    @Test
    fun `the search model has its band and its row, and Remove asks first and removes it through Ask`() {
        show()
        val size = ByteCountText.text(bytes)
        // Its band in the legend, named and sized.
        assertTrue(exists(hasText(SEARCH_MODEL_HEADER)))
        assertEquals(listOf(SEARCH_MODEL_HEADER), DownloadsStorage.segments(inventory, accountsForLibrary = true).map { it.label })

        compose.onNodeWithTag("downloads.searchModel.remove", useUnmergedTree = true).performClick()
        compose.waitForIdle()
        assertTrue("asked first", exists(hasText(SearchModelCopy.REMOVE_TITLE)))
        assertTrue(exists(hasText(SearchModelCopy.removeMessage(size))))
        assertEquals("nothing removed before the answer", 0, model.removals.get())

        compose.onNodeWithTag("downloads.searchModel.remove.confirm", useUnmergedTree = true).performClick()
        compose.waitUntil(5_000) { model.removals.get() == 1 }
        assertTrue("remembered: it will not download again unless Download is tapped", coordinator.searchModelDeclined)
    }

    /**
     * For reading by eye: the storage bar with the search model's band, its
     * row, and the hidden copies under "For Ask across a series" beneath the
     * rows a reader sees. Written to `app/build/settings-shots/`.
     */
    @OptIn(com.github.takahirom.roborazzi.ExperimentalRoborazziApi::class)
    @Test
    @Config(qualifiers = "w402dp-h1600dp-xxhdpi")
    fun screenshot() {
        val shown = com.benjaminissa.issareader.app.SharedFixtures.book("Peter and Wendy", uuid = "11111111-1111-4111-8111-111111111111", readaloud = true, authors = listOf("J. M. Barrie"))
        val first = com.benjaminissa.issareader.app.SharedFixtures.book("Dracula", uuid = "44444444-4444-4444-8444-444444444444", authors = listOf("Bram Stoker"))
        val second = com.benjaminissa.issareader.app.SharedFixtures.book("Frankenstein", uuid = "22222222-2222-4222-8222-222222222222", authors = listOf("Mary Shelley"))
        app.books = listOf(shown, first, second)
        val key = { book: com.benjaminissa.issareader.core.model.Book, format: com.benjaminissa.issareader.core.download.BookContentService.Format ->
            DownloadsInventory.FileKey(book.uuid, format)
        }
        val files = mapOf(
            key(shown, com.benjaminissa.issareader.core.download.BookContentService.Format.READALOUD) to 412_000_000L,
            key(first, com.benjaminissa.issareader.core.download.BookContentService.Format.EBOOK) to 902_000L,
            key(second, com.benjaminissa.issareader.core.download.BookContentService.Format.EBOOK) to 474_000L,
        )
        show(
            DownloadsInventory.make(
                books = app.books,
                downloaded = setOf(shown.uuid, first.uuid, second.uuid),
                sizes = DownloadsInventory.Sizes(
                    files = files,
                    booksDirectoryBytes = files.values.sum(),
                    askIndexBytes = 14_200_000,
                    freeBytes = 41_700_000_000,
                    hidden = setOf(first.uuid, second.uuid),
                    searchModelBytes = bytes,
                ),
            ),
        )
        assertTrue(exists(hasText(SERIES_COPIES_HEADER)))
        assertTrue(exists(hasTestTag("downloads.seriesCopy.${first.uuid}")))
        com.github.takahirom.roborazzi.captureScreenRoboImage("build/settings-shots/downloads-series-model-402.png")
    }
}
