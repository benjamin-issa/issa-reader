package com.benjaminissa.issareader.app.ask

import androidx.compose.runtime.snapshots.Snapshot
import com.benjaminissa.issareader.app.TestTokens
import com.benjaminissa.issareader.core.InMemoryKeyValueStore
import com.benjaminissa.issareader.ask.ProviderKind
import com.benjaminissa.issareader.ask.ProviderModel
import com.benjaminissa.issareader.ask.android.EmbeddingModelError
import com.benjaminissa.issareader.ask.android.EmbeddingModelState
import kotlinx.coroutines.delay
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * The search model by default (1.12.1), as the coordinator carries it out:
 * Swift's `AskEmbeddingCoordinatorTests` for the automatic download, every
 * case, driven through the settings and the keys the way the screens write
 * them — never by calling the rule — so the one observation is what is
 * held. `SearchModelAutoDownloadTest` holds the rule alone.
 *
 * The model and its download are scripted ([FakeSearchModel],
 * [FakeDownloads]): nothing here, or in any suite, fetches the real file.
 */
class SearchModelByDefaultTest {
    private val gpt = ProviderModel(id = "gpt-test", displayName = "GPT Test", contextSize = 1_000_000, supportsEffort = true)
    private val claude = ProviderModel(id = "claude-test", displayName = "Claude Test", contextSize = 200_000, supportsEffort = true)

    /**
     * A coordinator over a scripted model, with [registered] accounts already
     * connected when it is made: what a launch finds.
     */
    private fun harness(
        installed: Boolean = false,
        supported: Boolean = true,
        askEnabled: Boolean = true,
        networkCost: NetworkCost = NetworkCost(),
        downloadActive: Boolean = false,
        registered: List<Pair<ProviderKind, ProviderModel>> = emptyList(),
    ): AskHarness {
        val tokens = TestTokens()
        val defaults = InMemoryKeyValueStore()
        AIKeys(tokens, defaults).apply { for ((kind, model) in registered) register(kind, "sk-test-${kind.rawValue}", model) }
        val model = FakeSearchModel(installed = installed, isSupported = supported)
        return AskHarness(
            askEnabled = askEnabled,
            defaults = defaults,
            keyStore = tokens,
            searchModel = model,
            downloads = FakeDownloads(model, active = downloadActive),
            networkCost = networkCost,
        )
    }

    private val AskHarness.fakeDownloads: FakeDownloads get() = downloads!!

    /**
     * Lets the observation see what was written, as a frame does in the
     * app: the snapshot system's apply notifications, then the collector's
     * turn on the coordinator's thread.
     */
    private suspend fun AskHarness.observed() {
        repeat(3) {
            Snapshot.sendApplyNotifications()
            delay(30)
        }
        coordinator.searchModelStarting()?.join()
        coordinator.searchModelSettling()?.join()
        delay(20)
    }

    @Test
    fun `an account connected on Wi-Fi starts the download at once, with no question`() = harness().use { harness ->
        harness.run {
            observed()
            assertEquals(0, fakeDownloads.starts.get())
            coordinator.registerKey(ProviderKind.ANTHROPIC, "sk-ant-test-1", claude)
            observed()
            assertEquals(1, fakeDownloads.starts.get())
            assertEquals("on Wi-Fi, and waits for it if the Wi-Fi goes", listOf(false), fakeDownloads.startedOverMetered)
            assertFalse("no question", coordinator.searchModelQuestion)
            assertTrue(coordinator.searchModelState is EmbeddingModelState.Downloading)
            assertTrue(defaults.getBoolean(AskCoordinator.SEARCH_MODEL_AUTOMATIC_KEY))

            // Installed, it is the reader's model like any other.
            fakeDownloads.succeed()
            observed()
            assertEquals(EmbeddingModelState.Ready, coordinator.searchModelState)
            assertFalse(defaults.getBoolean(AskCoordinator.SEARCH_MODEL_AUTOMATIC_KEY))
        }
    }

    @Test
    fun `an account connected on mobile data asks first, and Wait for Wi-Fi queues it for Wi-Fi`() =
        harness(networkCost = NetworkCost(isOnline = true, isMetered = true)).use { harness ->
            harness.run {
                observed()
                coordinator.registerKey(ProviderKind.OPENAI, "sk-test-1", gpt)
                observed()
                assertTrue("the reader is asked", coordinator.searchModelQuestion)
                assertEquals("and nothing starts before they answer", 0, fakeDownloads.starts.get())

                coordinator.answerSearchModelQuestion(downloadNow = false)
                observed()
                assertFalse(coordinator.searchModelQuestion)
                assertEquals(listOf(false), fakeDownloads.startedOverMetered)
                val row = coordinator.searchModelRow!!
                assertTrue("the card says it is waiting", row.waiting)
                assertTrue(row.state is EmbeddingModelState.Downloading)

                // On Wi-Fi it is a download like any other.
                networkCost = NetworkCost()
                assertFalse(coordinator.searchModelRow!!.waiting)
            }
        }

    @Test
    fun `Download now, the reader's word, may use mobile data`() =
        harness(networkCost = NetworkCost(isOnline = true, isMetered = true)).use { harness ->
            harness.run {
                observed()
                coordinator.registerKey(ProviderKind.OPENAI, "sk-test-1", gpt)
                observed()
                coordinator.answerSearchModelQuestion(downloadNow = true)
                observed()
                assertEquals(listOf(true), fakeDownloads.startedOverMetered)
                assertFalse(coordinator.searchModelRow!!.waiting)
            }
        }

    @Test
    fun `the question put away starts nothing`() = harness(networkCost = NetworkCost(isOnline = true, isMetered = true)).use { harness ->
        harness.run {
            observed()
            coordinator.registerKey(ProviderKind.OPENAI, "sk-test-1", gpt)
            observed()
            coordinator.answerSearchModelQuestion(downloadNow = null)
            observed()
            assertFalse(coordinator.searchModelQuestion)
            assertEquals(0, fakeDownloads.starts.get())
        }
    }

    @Test
    fun `replacing an account's key, or choosing another model, starts nothing`() = harness(registered = listOf(ProviderKind.OPENAI to gpt)).use { harness ->
        harness.run {
            observed()
            coordinator.registerKey(ProviderKind.OPENAI, "sk-test-2", gpt)
            coordinator.chooseModel(ProviderKind.OPENAI, gpt.copy(id = "gpt-other"))
            observed()
            assertEquals(0, fakeDownloads.starts.get())
            assertFalse(coordinator.searchModelQuestion)
        }
    }

    @Test
    fun `a launch with an account already on starts nothing`() = harness(registered = listOf(ProviderKind.ANTHROPIC to claude)).use { harness ->
        harness.run {
            observed()
            observed()
            assertEquals("the first reading is only the baseline", 0, fakeDownloads.starts.get())
            assertFalse(coordinator.searchModelQuestion)
        }
    }

    @Test
    fun `Ask switched on with an account already on starts it, and off starts nothing`() = harness(askEnabled = false, registered = listOf(ProviderKind.ANTHROPIC to claude)).use { harness ->
        harness.run {
            observed()
            assertEquals(0, fakeDownloads.starts.get())
            coordinator.setEnabled(true)
            observed()
            assertEquals(1, fakeDownloads.starts.get())
            coordinator.setEnabled(false)
            observed()
            assertEquals(1, fakeDownloads.starts.get())
        }
    }

    @Test
    fun `an account switched back on is a member gained, and one switched off is not`() = harness(registered = listOf(ProviderKind.ANTHROPIC to claude)).use { harness ->
        harness.run {
            observed()
            coordinator.setProvider(ProviderKind.ANTHROPIC, false)
            observed()
            assertEquals(0, fakeDownloads.starts.get())
            coordinator.setProvider(ProviderKind.ANTHROPIC, true)
            observed()
            assertEquals(1, fakeDownloads.starts.get())
        }
    }

    @Test
    fun `Remove and Cancel are both remembered, and only Download starts it again`() = harness().use { harness ->
        harness.run {
            observed()
            coordinator.registerKey(ProviderKind.ANTHROPIC, "sk-ant-test-1", claude)
            observed()
            assertEquals(1, fakeDownloads.starts.get())

            // Cancel: declined.
            coordinator.cancelSearchModelDownload()
            observed()
            assertTrue(coordinator.searchModelDeclined)
            assertTrue(defaults.getBoolean(AskCoordinator.SEARCH_MODEL_DECLINED_KEY))
            coordinator.registerKey(ProviderKind.OPENAI, "sk-test-1", gpt)
            observed()
            assertEquals("a second account after a cancel starts nothing", 1, fakeDownloads.starts.get())
            assertNull("and the add-account screens no longer say it will", coordinator.searchModelDisclosure(ProviderKind.OPENAI_COMPATIBLE))

            // Download clears it; Remove declines it again.
            coordinator.downloadSearchModel()
            observed()
            assertFalse(coordinator.searchModelDeclined)
            fakeDownloads.succeed()
            observed()
            coordinator.removeSearchModel()
            observed()
            assertTrue(coordinator.searchModelDeclined)
            coordinator.setProvider(ProviderKind.OPENAI, false)
            observed()
            coordinator.setProvider(ProviderKind.OPENAI, true)
            observed()
            assertEquals("after Remove, nothing but Download", 2, fakeDownloads.starts.get())
        }
    }

    @Test
    fun `an automatic download that stops short waits quietly, and goes on in front on Wi-Fi`() = harness().use { harness ->
        harness.run {
            observed()
            coordinator.registerKey(ProviderKind.ANTHROPIC, "sk-ant-test-1", claude)
            observed()
            fakeDownloads.fail(EmbeddingModelError.Offline(), partial = 1_000_000)
            observed()
            val row = coordinator.searchModelRow!!
            assertTrue("never Couldn't download", row.state is EmbeddingModelState.Downloading)
            assertTrue("it says it is waiting", row.waiting)

            // In front, not on Wi-Fi: it waits on.
            networkCost = NetworkCost(isOnline = true, isMetered = true)
            coordinator.appDidBecomeActive()
            observed()
            assertEquals(1, fakeDownloads.starts.get())

            // In front on Wi-Fi: it goes on, as a download that waits for Wi-Fi.
            networkCost = NetworkCost()
            coordinator.appDidBecomeActive()
            observed()
            assertEquals(2, fakeDownloads.starts.get())
            assertEquals(listOf(false, false), fakeDownloads.startedOverMetered)
        }
    }

    @Test
    fun `a download the reader started still says it failed`() = harness(registered = listOf(ProviderKind.ANTHROPIC to claude)).use { harness ->
        harness.run {
            observed()
            coordinator.downloadSearchModel()
            observed()
            fakeDownloads.fail(EmbeddingModelError.Offline())
            observed()
            val row = coordinator.searchModelRow!!
            assertTrue(row.state is EmbeddingModelState.Failed)
            assertFalse(row.waiting)
        }
    }

    @Test
    fun `nothing starts where the model cannot run, or is already here`() {
        harness(supported = false).use { harness ->
            harness.run {
                observed()
                coordinator.registerKey(ProviderKind.ANTHROPIC, "sk-ant-test-1", claude)
                observed()
                assertEquals(0, fakeDownloads.starts.get())
                assertNull(coordinator.searchModelDisclosure(ProviderKind.OPENAI))
            }
        }
        harness(installed = true).use { harness ->
            harness.run {
                observed()
                coordinator.registerKey(ProviderKind.ANTHROPIC, "sk-ant-test-1", claude)
                observed()
                assertEquals(0, fakeDownloads.starts.get())
            }
        }
    }

    @Test
    fun `the add-account screens say it downloads only where connecting would`() = harness().use { harness ->
        harness.run {
            observed()
            assertEquals(
                "Also downloads the on-device search model (164.6 MB) on Wi-Fi. You can remove it in Ask AI.",
                coordinator.searchModelDisclosure(ProviderKind.ANTHROPIC),
            )
            coordinator.registerKey(ProviderKind.ANTHROPIC, "sk-ant-test-1", claude)
            observed()
            assertNull("replacing a key brings nothing new", coordinator.searchModelDisclosure(ProviderKind.ANTHROPIC))
            assertNull("and the model is on its way", coordinator.searchModelDisclosure(ProviderKind.OPENAI))
        }
    }

    @Test
    fun `with Ask off, connecting an account starts nothing and says nothing`() = harness(askEnabled = false).use { harness ->
        harness.run {
            observed()
            assertNull(coordinator.searchModelDisclosure(ProviderKind.ANTHROPIC))
            coordinator.registerKey(ProviderKind.ANTHROPIC, "sk-ant-test-1", claude)
            observed()
            assertEquals(0, fakeDownloads.starts.get())
        }
    }
}
