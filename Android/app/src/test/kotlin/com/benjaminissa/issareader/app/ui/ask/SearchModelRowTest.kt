package com.benjaminissa.issareader.app.ui.ask

import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.test.assertCountEquals
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.hasTestTag
import androidx.compose.ui.test.junit4.createComposeRule
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import com.benjaminissa.issareader.app.TestTokens
import com.benjaminissa.issareader.app.ask.AIKeys
import com.benjaminissa.issareader.app.ask.AskCoordinator
import com.benjaminissa.issareader.app.ask.AskDevice
import com.benjaminissa.issareader.app.ask.AskHarness
import com.benjaminissa.issareader.app.ask.AskAICopy
import com.benjaminissa.issareader.app.ask.CountingPlatform
import com.benjaminissa.issareader.app.ask.FakeDownloads
import com.benjaminissa.issareader.app.ask.FakeSearchModel
import com.benjaminissa.issareader.app.ask.NetworkCost
import com.benjaminissa.issareader.app.ask.NoKeys
import com.benjaminissa.issareader.app.ask.SearchModelRow
import com.benjaminissa.issareader.app.model.PlaybackSettings
import com.benjaminissa.issareader.app.model.SignOutCentre
import com.benjaminissa.issareader.ask.AskAvailability
import com.benjaminissa.issareader.ask.AskIndexStore
import com.benjaminissa.issareader.ask.ProviderKind
import com.benjaminissa.issareader.ask.ProviderModel
import com.benjaminissa.issareader.ask.android.EmbeddingModelError
import com.benjaminissa.issareader.ask.android.EmbeddingModelState
import com.benjaminissa.issareader.core.InMemoryKeyValueStore
import com.benjaminissa.issareader.ui.IssaTheme
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.runBlocking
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
 * The search model's card on Ask AI's page: its states in the design's words
 * with the Android download's size, when it is there at all, and the two
 * questions it asks before it spends the reader's data or deletes 164 MB.
 * At the narrowest phone's width, tall enough to hold the whole page.
 */
@RunWith(RobolectricTestRunner::class)
@Config(qualifiers = "w360dp-h2600dp-xxhdpi")
class SearchModelRowTest {
    @get:Rule val compose = createComposeRule()

    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Unconfined)
    private val directory = AskHarness.temporaryDirectory()
    private val defaults = InMemoryKeyValueStore()
    private val settings = PlaybackSettings(defaults, SignOutCentre())
    private val size = "164.6 MB"

    @After
    fun tearDown() {
        scope.cancel()
        directory.deleteRecursively()
    }

    /** What the row was asked to do, in order. */
    private val asked = ArrayList<String>()
    private var metered = false

    private fun actions() = SearchModelActions(
        needsMobileDataConsent = { metered },
        download = { asked += "download" },
        cancel = { asked += "cancel" },
        remove = { asked += "remove" },
    )

    private fun show(
        state: EmbeddingModelState,
        preparing: Boolean = false,
        waiting: Boolean = false,
        question: Boolean = false,
    ) = compose.setContent {
        IssaTheme(darkTheme = false) {
            AskAISettingsContent(
                AskAIPageState(
                    switchOn = true,
                    searchModel = SearchModelRow(state, size, waiting = waiting),
                    searchPreparing = preparing,
                    searchModelQuestion = question,
                ),
                AskAIPageActions(
                    searchModel = actions(),
                    howItWorks = { asked += "how" },
                    answerSearchModelQuestion = { asked += "answer:$it" },
                ),
            )
        }
    }

    private fun count(tag: String) = compose.onAllNodes(hasTestTag(tag), useUnmergedTree = true).fetchSemanticsNodes().size

    // The four states

    @Test
    fun `not installed, the card says why it is recommended, with the size on its Download`() {
        show(EmbeddingModelState.NotInstalled)
        compose.onNodeWithText("On-device search model").assertIsDisplayed()
        compose.onNodeWithText("164.6 MB · one-time download").assertIsDisplayed()
        compose.onNodeWithText("Recommended").assertIsDisplayed()
        compose.onNodeWithText("Finds the passages a question needs, for better answers").assertIsDisplayed()
        compose.onNodeWithText("Runs on this ${AskDevice.noun}. Doesn’t change what can leave it.").assertIsDisplayed()
        compose.onNodeWithText("Can use fewer of your AI account’s tokens").assertIsDisplayed()
        compose.onNodeWithText("Download · 164.6 MB").assertIsDisplayed()

        compose.onNodeWithTag("settings.ask.searchModel.download").performClick()
        assertEquals(listOf("download"), asked)
        assertEquals("nothing to ask on Wi-Fi", 0, count("settings.ask.searchModel.mobileData.download"))

        compose.onNodeWithTag("settings.ask.searchModel.howItWorks").performClick()
        assertEquals(listOf("download", "how"), asked)
    }

    @Test
    fun `downloading, the card says how far and offers Cancel`() {
        show(EmbeddingModelState.Downloading(0.42))
        compose.onNodeWithText("Downloading…").assertIsDisplayed()
        compose.onNodeWithText("42%").assertIsDisplayed()
        compose.onNodeWithText("Cancel").assertIsDisplayed()
        compose.onNodeWithText("Recommended").assertDoesNotExist()

        compose.onNodeWithTag("settings.ask.searchModel.cancel").performClick()
        assertEquals(listOf("cancel"), asked)
    }

    /** 1.12.1: an automatic download waiting for Wi-Fi says so, keeps its Cancel, and never says it failed. */
    @Test
    fun `an automatic download waiting for Wi-Fi says so, and can still be cancelled`() {
        show(EmbeddingModelState.Downloading(0.3), waiting = true)
        compose.onNodeWithText("Waiting for Wi-Fi").assertIsDisplayed()
        compose.onNodeWithText("Downloading…").assertDoesNotExist()
        compose.onNodeWithText("Couldn’t download").assertDoesNotExist()
        compose.onNodeWithTag("settings.ask.searchModel.cancel").performClick()
        assertEquals(listOf("cancel"), asked)
    }

    /** 1.12.1: a place turned on away from Wi-Fi asks Download now or Wait for Wi-Fi, and each answer is passed on. */
    @Test
    fun `the question after a place is turned on away from Wi-Fi offers Download now and Wait for Wi-Fi`() {
        show(EmbeddingModelState.NotInstalled, question = true)
        compose.onNodeWithText("Download the search model now?").assertIsDisplayed()
        compose.onNodeWithText("The search model is 164.6 MB. You’re not on Wi-Fi, so downloading it now will use your mobile data.").assertIsDisplayed()
        compose.onNodeWithTag("settings.ask.searchModel.question.wait", useUnmergedTree = true).performClick()
        assertEquals(listOf("answer:false"), asked)
        compose.onNodeWithTag("settings.ask.searchModel.question.now", useUnmergedTree = true).performClick()
        assertEquals(listOf("answer:false", "answer:true"), asked)
    }

    @Test
    fun `the percentage is the nearest whole one`() {
        var state: EmbeddingModelState by mutableStateOf(EmbeddingModelState.Downloading(0.0))
        compose.setContent {
            IssaTheme(darkTheme = false) { AskAISettingsContent(AskAIPageState(switchOn = true, searchModel = SearchModelRow(state, size)), AskAIPageActions()) }
        }
        compose.onNodeWithText("0%").assertIsDisplayed()
        state = EmbeddingModelState.Downloading(0.996)
        compose.onNodeWithText("100%").assertIsDisplayed()
        state = EmbeddingModelState.Downloading(0.074)
        compose.onNodeWithText("7%").assertIsDisplayed()
    }

    @Test
    fun `ready, the row says so and Remove asks first, in these words`() {
        show(EmbeddingModelState.Ready)
        compose.onNodeWithText("On-device search model").assertIsDisplayed()
        compose.onNodeWithText("Ready").assertIsDisplayed()

        compose.onNodeWithTag("settings.ask.searchModel.remove").performClick()
        assertEquals("removed without asking", emptyList<String>(), asked)
        compose.onNodeWithText("Remove on-device search model?").assertIsDisplayed()
        // What it does, where questions go without it, and that it stays away (1.12.1).
        compose.onNodeWithText(
            "Ask AI uses it to find the parts of a book a question needs. Without it, questions use keyword search. " +
                "Removing it frees 164.6 MB on this phone, and it won’t download again unless you tap Download.",
        ).assertIsDisplayed()
        compose.onNodeWithText("Remove (164.6 MB)").assertIsDisplayed()

        // Cancel keeps it.
        compose.onNodeWithText("Cancel").performClick()
        compose.onNodeWithText("Remove on-device search model?").assertDoesNotExist()
        assertEquals(emptyList<String>(), asked)

        compose.onNodeWithTag("settings.ask.searchModel.remove").performClick()
        compose.onNodeWithText("Remove (164.6 MB)").performClick()
        assertEquals(listOf("remove"), asked)
        compose.onNodeWithText("Remove on-device search model?").assertDoesNotExist()
    }

    /** 1.12.1: ready, the card says why the model is there, for a reader who never tapped Download. */
    @Test
    fun `ready, the card says what the model is for`() {
        show(EmbeddingModelState.Ready)
        compose.onNodeWithTag("settings.ask.searchModel.why", useUnmergedTree = true).assertExists()
        compose.onNodeWithText("Helps Ask AI find the parts of a book a question needs. It runs on this ${AskDevice.noun}.").assertExists()
    }

    @Test
    fun `while a book is indexed with it, the card says so`() {
        show(EmbeddingModelState.Ready, preparing = true)
        compose.onNodeWithText("Indexing this book for search").assertIsDisplayed()
        assertEquals(1, count("settings.ask.searchModel.preparing"))
    }

    @Test
    fun `failed, the row offers Try again with the reason under it`() {
        val reason = EmbeddingModelError.InsufficientStorage().userFacingMessage
        show(EmbeddingModelState.Failed(reason))
        compose.onNodeWithText("On-device search model").assertIsDisplayed()
        compose.onNodeWithText("Couldn’t download").assertIsDisplayed()
        compose.onNodeWithText("Try again").assertIsDisplayed()
        compose.onNodeWithText("Not enough free storage to download the search model.").assertIsDisplayed()

        compose.onNodeWithTag("settings.ask.searchModel.retry").performClick()
        assertEquals(listOf("download"), asked)
    }

    @Test
    fun `no row where none is offered`() {
        compose.setContent { IssaTheme(darkTheme = false) { AskAISettingsContent(AskAIPageState(switchOn = true), AskAIPageActions()) } }
        compose.onNodeWithText("On-device search model").assertDoesNotExist()
        compose.onNodeWithText(AskAICopy.BETTER_HEADER).assertDoesNotExist()
    }

    // Mobile data

    @Test
    fun `on a metered network Download asks first, and Cancel starts nothing`() {
        metered = true
        show(EmbeddingModelState.NotInstalled)
        compose.onNodeWithTag("settings.ask.searchModel.download").performClick()

        assertEquals("started over mobile data without asking", emptyList<String>(), asked)
        compose.onNodeWithText("Download over mobile data?").assertIsDisplayed()
        compose.onNodeWithText("The search model is 164.6 MB. Downloading it now will use your mobile data.").assertIsDisplayed()
        compose.onNodeWithText("Download").assertIsDisplayed()

        compose.onNodeWithText("Cancel").performClick()
        compose.onNodeWithText("Download over mobile data?").assertDoesNotExist()
        assertEquals(emptyList<String>(), asked)

        compose.onNodeWithTag("settings.ask.searchModel.download").performClick()
        compose.onNodeWithTag("settings.ask.searchModel.mobileData.download", useUnmergedTree = true).performClick()
        assertEquals(listOf("download"), asked)
        compose.onNodeWithText("Download over mobile data?").assertDoesNotExist()
    }

    @Test
    fun `Try again asks about mobile data as Download does`() {
        metered = true
        show(EmbeddingModelState.Failed(EmbeddingModelError.DownloadFailed().userFacingMessage))
        compose.onNodeWithTag("settings.ask.searchModel.retry").performClick()

        assertEquals(emptyList<String>(), asked)
        compose.onNodeWithText("Download over mobile data?").assertIsDisplayed()
        compose.onNodeWithTag("settings.ask.searchModel.mobileData.download", useUnmergedTree = true).performClick()
        assertEquals(listOf("download"), asked)
    }

    // Wired to the coordinator

    private class Wired(val coordinator: AskCoordinator, val model: FakeSearchModel, val downloads: FakeDownloads) {
        var cost = NetworkCost()
    }

    private fun wired(
        installed: Boolean = false,
        supported: Boolean = true,
        askEnabled: Boolean = true,
        availability: AskAvailability = AskAvailability.AVAILABLE,
        keys: AIKeys = AIKeys(NoKeys, defaults),
        howItWorks: Boolean = false,
    ): Wired {
        settings.askEnabled = askEnabled
        val model = FakeSearchModel(installed = installed, isSupported = supported)
        val downloads = FakeDownloads(model)
        lateinit var wired: Wired
        val coordinator = AskCoordinator(
            settings = settings,
            platform = CountingPlatform(availability = availability),
            defaults = defaults,
            scope = scope,
            store = AskIndexStore(directory),
            centre = SignOutCentre(),
            keys = keys,
            searchModel = model,
            searchModelDownloads = downloads,
            networkCost = { wired.cost },
        )
        wired = Wired(coordinator, model, downloads)
        runBlocking { coordinator.checkAvailability()?.join() }
        compose.setContent {
            IssaTheme(darkTheme = false) {
                if (howItWorks) SearchModelPage(coordinator, onBack = {}) else AskAISettingsPage(coordinator, onBack = {}, onNavigate = {})
            }
        }
        compose.waitForIdle()
        return wired
    }

    private fun keysWith(kind: ProviderKind): AIKeys = AIKeys(TestTokens(), defaults).also { keys ->
        keys.register(kind, "sk-test-1", ProviderModel(id = "m-${kind.rawValue}", displayName = "Model", contextSize = 200_000))
    }

    @Test
    fun `the card is offered with Ask on and the phone able to answer`() {
        wired()
        compose.onNodeWithTag("settings.ask.searchModel.download").assertIsDisplayed()
    }

    @Test
    fun `its page says where it comes from`() {
        wired(howItWorks = true)
        compose.onNodeWithText("From Google Play, or from Issa Reader’s GitHub releases.").assertExists()
        compose.onNodeWithText("On mobile data, you’ll be asked first.").assertExists()
        compose.onNodeWithText("Download (164.6 MB)").assertExists()
    }

    @Test
    fun `no card with Ask off, or on with nothing that could answer, and no word of it on the page`() {
        wired(askEnabled = false)
        assertEquals(0, count("settings.ask.searchModel.download"))
        compose.onNodeWithText("GitHub", substring = true).assertDoesNotExist()
    }

    @Test
    fun `no row while the phone's own model is still coming down and there is no key`() {
        wired(availability = AskAvailability.MODEL_DOWNLOADING)
        assertEquals(0, count("settings.ask.searchModel.download"))
    }

    @Test
    fun `a key is enough for the row on a phone whose own model cannot answer yet`() {
        wired(availability = AskAvailability.MODEL_DOWNLOADING, keys = keysWith(ProviderKind.OPENAI))
        compose.onNodeWithTag("settings.ask.searchModel.download").assertExists()
    }

    @Test
    fun `an installed model keeps its row with Ask off, so it can always be removed`() {
        val wired = wired(installed = true, askEnabled = false)
        compose.onNodeWithTag("settings.ask.searchModel.ready").assertIsDisplayed()

        compose.onNodeWithTag("settings.ask.searchModel.remove").performClick()
        compose.onNodeWithText("Remove (164.6 MB)").performClick()
        compose.waitUntil(5_000) { wired.model.removals.get() == 1 }
        compose.waitForIdle()
        // Gone, and with Ask off there is nothing left to offer.
        assertEquals(0, count("settings.ask.searchModel.ready"))
        assertEquals(0, count("settings.ask.searchModel.download"))
        assertFalse(wired.model.installed)
    }

    @Test
    fun `Remove returns the row to Download where Ask is on`() {
        val wired = wired(installed = true)
        compose.onNodeWithTag("settings.ask.searchModel.remove").performClick()
        compose.onNodeWithText("Remove (164.6 MB)").performClick()
        compose.waitUntil(5_000) { wired.model.removals.get() == 1 }
        compose.waitForIdle()
        compose.onNodeWithTag("settings.ask.searchModel.download").assertIsDisplayed()
        compose.onNodeWithText("Download · 164.6 MB").assertIsDisplayed()
    }

    @Test
    fun `where the runtime cannot run nothing is offered for download, and a model on disk can only be removed`() {
        val wired = wired(installed = true, supported = false)
        compose.onNodeWithTag("settings.ask.searchModel.ready").assertIsDisplayed()
        compose.onNodeWithText("Not used on this ${AskDevice.noun}").assertIsDisplayed()
        compose.onNodeWithText("Ready").assertDoesNotExist()
        assertEquals(0, count("settings.ask.searchModel.download"))

        compose.onNodeWithTag("settings.ask.searchModel.remove").performClick()
        compose.onNodeWithText("Remove (164.6 MB)").performClick()
        compose.waitUntil(5_000) { wired.model.removals.get() == 1 }
        compose.waitForIdle()
        // Gone, and not to be had again here: no row at all.
        assertEquals(0, count("settings.ask.searchModel.ready"))
        assertEquals(0, count("settings.ask.searchModel.download"))
        compose.onNodeWithText("GitHub", substring = true).assertDoesNotExist()
    }

    @Test
    fun `on mobile data the tap asks, Download starts the work, and Cancel frees what arrived`() {
        val wired = wired()
        wired.cost = NetworkCost(isMetered = true)

        compose.onNodeWithTag("settings.ask.searchModel.download").performClick()
        compose.onNodeWithText("Download over mobile data?").assertIsDisplayed()
        assertEquals(0, wired.downloads.starts.get())

        compose.onNodeWithTag("settings.ask.searchModel.mobileData.download", useUnmergedTree = true).performClick()
        compose.waitUntil(5_000) { wired.downloads.starts.get() == 1 }
        compose.waitForIdle()
        compose.onNodeWithTag("settings.ask.searchModel.downloading").assertIsDisplayed()

        // Half of it has arrived when the reader changes their mind.
        wired.model.partialBytes = 82_000_000
        compose.onNodeWithTag("settings.ask.searchModel.cancel").performClick()
        compose.waitUntil(5_000) { wired.downloads.cancels.get() == 1 && wired.coordinator.searchModelSettling() == null }
        compose.waitForIdle()
        assertEquals("Cancel left the partial file with no way to remove it", 0, wired.model.partialBytes)
        compose.onNodeWithTag("settings.ask.searchModel.download").assertIsDisplayed()
    }

    @Test
    fun `with no network the tap asks nothing, starts nothing, and the row says why`() {
        val wired = wired()
        wired.cost = NetworkCost(isOnline = false)
        compose.onNodeWithTag("settings.ask.searchModel.download").performClick()
        compose.waitForIdle()

        assertEquals(0, count("settings.ask.searchModel.mobileData.download"))
        assertEquals(0, wired.downloads.starts.get())
        compose.onNodeWithText("No internet connection. Try again when you're back online.").assertIsDisplayed()
        compose.onNodeWithText("Try again").assertIsDisplayed()
    }

    @Test
    fun `with Data Saver holding background data back the row names it, and nothing is asked or started`() {
        val wired = wired()
        wired.cost = NetworkCost(isMetered = true, restrictsBackgroundData = true)
        compose.onNodeWithTag("settings.ask.searchModel.download").performClick()
        compose.waitForIdle()

        compose.onNodeWithText("Download over mobile data?").assertDoesNotExist()
        assertEquals(0, wired.downloads.starts.get())
        compose.onNodeWithText("Data Saver is on. Turn it off or join Wi‑Fi to download the search model.").assertIsDisplayed()
        assertTrue(wired.coordinator.searchModelState is EmbeddingModelState.Failed)
    }
}
