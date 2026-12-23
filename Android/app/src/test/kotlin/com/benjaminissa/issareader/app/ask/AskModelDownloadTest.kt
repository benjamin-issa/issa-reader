package com.benjaminissa.issareader.app.ask

import com.benjaminissa.issareader.app.TestTokens
import com.benjaminissa.issareader.app.ask.AskHarness.Companion.boundary
import com.benjaminissa.issareader.app.ask.AskHarness.Companion.source
import com.benjaminissa.issareader.app.model.PlaybackSettings
import com.benjaminissa.issareader.app.ui.ask.AskAIPageState
import com.benjaminissa.issareader.ask.AskAnswerer
import com.benjaminissa.issareader.ask.AskAvailability
import com.benjaminissa.issareader.ask.AskFailure
import com.benjaminissa.issareader.ask.ProviderKind
import com.benjaminissa.issareader.ask.ProviderModel
import com.benjaminissa.issareader.ask.android.ModelDownload
import com.benjaminissa.issareader.core.InMemoryKeyValueStore
import com.benjaminissa.issareader.core.auth.TokenPersisting
import kotlinx.coroutines.delay
import okhttp3.HttpUrl.Companion.toHttpUrl
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * When Gemini Nano is downloaded (1.13.0): for a reader whose questions go to
 * this phone, and never behind one whose questions go to an account of their
 * own. The phone says a model can be downloaded to readers it could never
 * answer before, and an update must not fetch it for them unasked.
 *
 * And nothing says it is downloading while nothing is.
 */
class AskModelDownloadTest {
    private val anthropic = ProviderKind.ANTHROPIC
    private val openAi = ProviderKind.OPENAI
    private val server = ProviderKind.OPENAI_COMPATIBLE

    private fun model(kind: ProviderKind) = ProviderModel(id = "model-${kind.rawValue}", displayName = "Model", contextSize = 200_000)

    /** Preferences with [kinds] connected, added in that order, and [default] stored. */
    private fun connected(tokens: TokenPersisting, vararg kinds: ProviderKind, default: ProviderKind? = null): InMemoryKeyValueStore {
        val defaults = InMemoryKeyValueStore()
        var time = 1_000L
        val keys = AIKeys(tokens, defaults, now = { time++ })
        for (kind in kinds) assertTrue(keys.register(kind, "sk-test-${kind.rawValue}", model(kind)))
        default?.let { defaults.putString(PlaybackSettings.ASK_DEFAULT_ANSWERER_KEY, it.rawValue) }
        return defaults
    }

    /** A phone that could download the model, whose download the test feeds unless [events] scripts it. */
    private fun phone(events: List<ModelDownload>? = null) =
        CountingPlatform(availability = AskAvailability.MODEL_DOWNLOADABLE, scriptedDownload = events)

    /** The harness with [kinds] connected and [default] chosen, over a phone that could download the model. */
    private fun harness(
        vararg kinds: ProviderKind,
        default: ProviderKind? = null,
        tokens: TokenPersisting = TestTokens(),
        platform: CountingPlatform = phone(),
        askEnabled: Boolean = true,
    ) = AskHarness(platform = platform, defaults = connected(tokens, *kinds, default = default), keyStore = tokens, askEnabled = askEnabled)

    private suspend fun eventually(what: String, condition: () -> Boolean) {
        repeat(400) {
            if (condition()) return
            delay(5)
        }
        throw AssertionError("never came: $what")
    }

    /** How many downloads have been started, once one asked for just now has had its turn on the coordinator's thread. */
    private suspend fun AskHarness.downloads(): Int {
        delay(20)
        return platform.downloadCalls
    }

    /** Every sentence the app can show about the phone's model as things stand. */
    private fun AskHarness.sentences(): List<String> = listOfNotNull(
        coordinator.deviceNotice, coordinator.deviceNote, coordinator.sheetNotice, coordinator.settingsState.footer(),
        AskAIPageState.of(coordinator).device.note, AskAIPageState.of(coordinator).switchNote,
    )

    private fun AskHarness.assertNothingSaysDownloading() {
        assertFalse(coordinator.settingsState is AskSettingsState.Downloading)
        for (sentence in sentences()) assertFalse(sentence, sentence.contains("downloading", ignoreCase = true))
    }

    // Not behind an account

    /** The finding: 1.12.1 with a key and nothing chosen, the check failing; then the update. */
    @Test
    fun `an update leaves a reader on their own account without a download`() {
        val tokens = TestTokens()
        val platform = phone()
        AskHarness(
            platform = platform, defaults = connected(tokens, anthropic), installState = InMemoryKeyValueStore(),
            inPlaceUpgrade = true, keyStore = tokens,
        ).use { harness ->
            harness.run {
                assertEquals(AskAnswerer.ANTHROPIC, coordinator.defaultAnswerer)
                // The app opens, goes away and comes back.
                repeat(3) {
                    coordinator.appDidBecomeActive()
                    coordinator.checkAvailability()?.join()
                    coordinator.appDidEnterBackground()
                }
                assertEquals(AskAvailability.MODEL_DOWNLOADABLE, coordinator.availability)
                assertEquals("nothing is fetched for a place they are not using", 0, downloads())
                assertEquals("the phone is still theirs to choose", listOf(AskAnswerer.DEVICE, AskAnswerer.ANTHROPIC), coordinator.offeredAnswerers)
                assertTrue(coordinator.isOffered)
                assertTrue(coordinator.canAsk)
                assertEquals(AskSettingsState.On, coordinator.settingsState)
                assertNull("the sheet takes a question for the account", coordinator.sheetNotice)
                assertEquals(AskCopy.notDownloaded(), coordinator.deviceNote)
                assertEquals(AskCopy.notDownloaded(), coordinator.deviceNotice)
                assertNothingSaysDownloading()
            }
        }
    }

    @Test
    fun `turning Ask on with an account as the default downloads nothing`() =
        harness(anthropic, default = anthropic, askEnabled = false).use { harness ->
            harness.run {
                coordinator.setEnabled(true)
                coordinator.checkAvailability()?.join()
                assertTrue(settings.askEnabled)
                assertEquals(0, downloads())
                assertNothingSaysDownloading()
            }
        }

    /** The sheet opens at the account, and says so before and after the check; so does the reader picking another account. */
    @Test
    fun `a question that starts at an account, or moves to another, downloads nothing`() = harness(anthropic, openAi, default = openAi).use { harness ->
        harness.run {
            val check = coordinator.checkAvailability()!!
            coordinator.questionGoesTo(AskAnswerer.OPENAI)
            check.join()
            coordinator.questionGoesTo(AskAnswerer.OPENAI)
            coordinator.questionGoesTo(AskAnswerer.ANTHROPIC, picked = true)
            assertEquals(0, downloads())
            assertNothingSaysDownloading()
        }
    }

    // For a reader whose place is the phone, as before

    @Test
    fun `with an account connected and the phone the default, the model is downloaded as it always was`() = harness(anthropic).use { harness ->
        harness.run {
            assertEquals(AskAnswerer.DEVICE, coordinator.defaultAnswerer)
            coordinator.appDidBecomeActive()
            coordinator.checkAvailability()?.join()
            assertEquals(1, downloads())
            assertEquals(AskSettingsState.Downloading(null), coordinator.settingsState)
            assertEquals(AskCopy.downloading(null), coordinator.deviceNotice)
            assertEquals(AskCopy.downloading(null), coordinator.deviceNote)

            platform.downloadEvents.send(ModelDownload.Started(1_000))
            platform.downloadEvents.send(ModelDownload.Progress(420, 1_000))
            eventually("its progress") { coordinator.deviceNote == AskCopy.downloading(0.42) }
            assertEquals(AskCopy.downloading(0.42), coordinator.deviceNotice)
            platform.downloadEvents.send(ModelDownload.Completed)
            eventually("the model") { coordinator.isReady }
            assertNull(coordinator.deviceNote)
        }
    }

    // As the phone becomes the place that answers

    @Test
    fun `making the phone the default starts the download`() = harness(anthropic, default = anthropic).use { harness ->
        harness.run {
            coordinator.checkAvailability()?.join()
            assertEquals(0, downloads())
            coordinator.setDefaultAnswerer(AskAnswerer.DEVICE)
            assertEquals(1, downloads())
            assertEquals(AskCopy.downloading(null), coordinator.deviceNote)
        }
    }

    @Test
    fun `making another account the default does not`() = harness(anthropic, openAi, default = anthropic).use { harness ->
        harness.run {
            coordinator.checkAvailability()?.join()
            coordinator.setDefaultAnswerer(AskAnswerer.OPENAI)
            coordinator.checkAvailability()?.join()
            assertEquals(0, downloads())
        }
    }

    /** The default is the middle account of three, and then the last: only switching that one off counts. */
    @Test
    fun `switching off the default account starts it, and switching off another does not`() {
        for ((default, others) in listOf(anthropic to listOf(openAi, server), server to listOf(openAi, anthropic))) {
            val tokens = TestTokens()
            val defaults = connected(tokens, openAi, anthropic, default = default)
            assertTrue(AIKeys(tokens, defaults).registerOpenAiCompatible("http://192.0.2.1:11434/v1".toHttpUrl(), key = null, model = model(server)))
            val platform = phone()
            AskHarness(platform = platform, defaults = defaults, keyStore = tokens).use { harness ->
                harness.run {
                    coordinator.checkAvailability()?.join()
                    assertEquals(AskAnswerer.of(default), coordinator.defaultAnswerer)
                    for (kind in others) {
                        coordinator.setProvider(kind, on = false)
                        coordinator.setProvider(kind, on = true)
                    }
                    assertEquals("$default is still the default", 0, downloads())
                    coordinator.setProvider(default, on = false)
                    assertEquals(AskAnswerer.DEVICE, coordinator.defaultAnswerer)
                    assertEquals("$default was switched off", 1, downloads())
                    assertEquals(AskCopy.downloading(null), coordinator.deviceNotice)
                }
            }
        }
    }

    @Test
    fun `removing the default account starts it, and removing another does not`() = harness(openAi, anthropic, default = anthropic).use { harness ->
        harness.run {
            coordinator.checkAvailability()?.join()
            coordinator.removeKey(openAi)
            assertEquals("the default is still connected", 0, downloads())
            coordinator.removeKey(anthropic)
            assertTrue("the phone can still answer", settings.askEnabled)
            assertEquals(AskAnswerer.DEVICE, coordinator.defaultAnswerer)
            assertEquals(1, downloads())
            assertEquals(AskCopy.sheetStillDownloading(), coordinator.sheetNotice)
        }
    }

    @Test
    fun `an account whose new key is not made the default starts it`() = harness(anthropic, default = anthropic).use { harness ->
        harness.run {
            coordinator.checkAvailability()?.join()
            assertTrue(coordinator.registerKey(anthropic, "sk-test-2", model(anthropic), makeDefault = true))
            assertEquals(0, downloads())
            assertTrue(coordinator.registerKey(anthropic, "sk-test-3", model(anthropic), makeDefault = false))
            assertEquals(AskAnswerer.DEVICE, coordinator.defaultAnswerer)
            assertEquals(1, downloads())
        }
    }

    @Test
    fun `picking the phone in the sheet starts it, and the default stays the account's`() = harness(anthropic, default = anthropic).use { harness ->
        harness.run {
            coordinator.checkAvailability()?.join()
            coordinator.questionGoesTo(AskAnswerer.ANTHROPIC)
            coordinator.questionGoesTo(AskAnswerer.DEVICE, picked = true)
            assertEquals(1, downloads())
            assertEquals(AskCopy.downloading(null), coordinator.deviceNotice)
            assertEquals(AskAnswerer.ANTHROPIC, coordinator.defaultAnswerer)
            // Nor is it started twice while it runs.
            coordinator.questionGoesTo(AskAnswerer.DEVICE, picked = true)
            coordinator.checkAvailability()?.join()
            assertEquals(1, downloads())
        }
    }

    /** The sheet can be used while the phone is still being asked: the pick is remembered, unless it is taken back. */
    @Test
    fun `a pick made before the phone has said counts once it does, and one taken back does not`() {
        harness(anthropic, default = anthropic).use { harness ->
            harness.run {
                coordinator.questionGoesTo(AskAnswerer.DEVICE, picked = true)
                coordinator.checkAvailability()?.join()
                assertEquals(1, downloads())
                assertEquals("and it was asked once", 1, platform.availabilityCalls)
            }
        }
        harness(anthropic, default = anthropic).use { harness ->
            harness.run {
                coordinator.questionGoesTo(AskAnswerer.DEVICE, picked = true)
                coordinator.questionGoesTo(AskAnswerer.ANTHROPIC, picked = true)
                coordinator.checkAvailability()?.join()
                assertEquals(0, downloads())
            }
        }
    }

    /** "Try again" on a question the phone was asked goes straight to the coordinator. */
    @Test
    fun `a question asked of the phone all the same starts it`() = harness(anthropic, default = anthropic).use { harness ->
        harness.run {
            coordinator.checkAvailability()?.join()
            coordinator.ask("What did Alice follow?", source(), boundary(), AskAnswerer.ANTHROPIC)
            assertEquals(0, downloads())
            coordinator.ask("What did Alice follow?", source(), boundary(), AskAnswerer.DEVICE)
            assertEquals(1, downloads())
        }
    }

    @Test
    fun `with Ask off, no change to the accounts starts it`() = harness(anthropic, default = anthropic, askEnabled = false).use { harness ->
        harness.run {
            coordinator.setProvider(anthropic, on = false)
            coordinator.setDefaultAnswerer(AskAnswerer.DEVICE)
            coordinator.questionGoesTo(AskAnswerer.DEVICE, picked = true)
            coordinator.removeKey(anthropic)
            delay(20)
            assertEquals("no call into Gemini Nano with Ask off", 0, platform.calls)
        }
    }

    // One that fails

    @Test
    fun `a download that fails behind an account is tried again only when the phone is picked again`() {
        val failure = AskFailure.Other("no room")
        val platform = phone(events = listOf(ModelDownload.Started(100), ModelDownload.Failed(failure)))
        harness(anthropic, default = anthropic, platform = platform).use { harness ->
            harness.run {
                coordinator.checkAvailability()?.join()
                coordinator.questionGoesTo(AskAnswerer.DEVICE, picked = true)
                eventually("the failure") { coordinator.deviceNotice == "no room" }
                assertTrue("the account keeps Ask on", settings.askEnabled)
                assertEquals(1, downloads())

                coordinator.appDidBecomeActive()
                coordinator.checkAvailability()?.join()
                coordinator.questionGoesTo(AskAnswerer.ANTHROPIC)
                assertEquals("not by itself", 1, downloads())
                assertEquals("and the page still says what happened", "no room", coordinator.deviceNote)
                assertNothingSaysDownloading()

                coordinator.questionGoesTo(AskAnswerer.DEVICE, picked = true)
                assertEquals("while it is tried, that is what is said", AskCopy.downloading(null), coordinator.deviceNotice)
                assertEquals(2, downloads())
            }
        }
    }

    /** What needed an update has had it: the page does not go on asking for one. */
    @Test
    fun `an update the phone needed is not asked for once the model can be downloaded`() {
        val platform = CountingPlatform(availability = AskAvailability.NEEDS_SYSTEM_UPDATE, scriptedDownload = null)
        harness(anthropic, default = anthropic, platform = platform).use { harness ->
            harness.run {
                coordinator.checkAvailability()?.join()
                assertEquals(AskCopy.needsSystemUpdate(), coordinator.deviceNote)
                platform.availability = AskAvailability.MODEL_DOWNLOADABLE
                coordinator.appDidBecomeActive()
                coordinator.checkAvailability()?.join()
                assertEquals(AskCopy.notDownloaded(), coordinator.deviceNote)
                assertEquals(0, downloads())
            }
        }
    }

    // An account that does not read back just now

    /**
     * A Keystore fault at the launch after the update leaves the phone
     * standing in for the chosen account. That is not the reader choosing it.
     * Asking there is: with the sheet open at the phone, it is what answers.
     */
    @Test
    fun `an account that does not read back for now is no reason to download, until the sheet stands at the phone`() {
        val tokens = TestTokens()
        val defaults = connected(tokens, anthropic, default = anthropic)
        val key = tokens.read("anthropic")!!
        tokens.delete("anthropic")
        val platform = phone()
        AskHarness(platform = platform, defaults = defaults, keyStore = tokens).use { harness ->
            harness.run {
                assertEquals("nothing else can answer for now", AskAnswerer.DEVICE, coordinator.defaultAnswerer)
                coordinator.checkAvailability()?.join()
                assertEquals(0, downloads())
                assertEquals(AskCopy.sheetNotDownloaded(), coordinator.sheetNotice)
                assertNothingSaysDownloading()

                // It reads again: the account answers, and nothing was fetched.
                tokens.write(key, "anthropic")
                coordinator.refreshKeys()
                assertEquals(AskAnswerer.ANTHROPIC, coordinator.defaultAnswerer)
                coordinator.checkAvailability()?.join()
                assertEquals(0, downloads())

                tokens.delete("anthropic")
                coordinator.refreshKeys()
                coordinator.questionGoesTo(coordinator.defaultAnswerer!!)
                assertEquals(1, downloads())
                assertEquals(AskCopy.sheetStillDownloading(), coordinator.sheetNotice)
            }
        }
    }

    // The words

    @Test
    fun `the sentence for a model that is not here says what would bring it`() {
        assertEquals("Gemini Nano isn't on this phone yet. It downloads when you choose this phone to answer.", AskCopy.notDownloaded("phone"))
        assertEquals("Gemini Nano isn't on this tablet yet. It downloads when you choose this tablet to answer.", AskCopy.notDownloaded("tablet"))
        assertEquals("${AskCopy.notDownloaded("phone")} ${AskCopy.HIDE_BUTTON}", AskCopy.sheetNotDownloaded("phone"))
        assertTrue(AskCopy.notDownloaded("phone") in AskAICopy.disclosures("phone"))
    }
}
