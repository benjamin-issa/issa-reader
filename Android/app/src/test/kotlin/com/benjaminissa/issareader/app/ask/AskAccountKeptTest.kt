package com.benjaminissa.issareader.app.ask

import com.benjaminissa.issareader.app.TestTokens
import com.benjaminissa.issareader.app.model.PlaybackSettings
import com.benjaminissa.issareader.app.model.SignOutCentre
import com.benjaminissa.issareader.ask.AskAnswerer
import com.benjaminissa.issareader.ask.AskAvailability
import com.benjaminissa.issareader.ask.ProviderKind
import com.benjaminissa.issareader.ask.ProviderModel
import com.benjaminissa.issareader.core.InMemoryKeyValueStore
import com.benjaminissa.issareader.core.auth.TokenPersisting
import okhttp3.HttpUrl.Companion.toHttpUrl
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * Gemini Nano starts working in 1.13.0, on phones where a reader's own account
 * has been answering because it never did. Their questions stay with the
 * account: the update must not send them somewhere else without a word.
 *
 * Launches are played out over the same stores, as the app reopens them. The
 * phone here can answer, which is what makes an unset default the phone.
 */
class AskAccountKeptTest {
    private val anthropic = ProviderKind.ANTHROPIC
    private val openAi = ProviderKind.OPENAI
    private val server = ProviderKind.OPENAI_COMPATIBLE

    companion object {
        private fun model(kind: ProviderKind) = ProviderModel(id = "model-${kind.rawValue}", displayName = "Model", contextSize = 200_000)
    }

    /** One phone: the preferences a backup carries, the ones it does not, and the sealed keys. */
    private class Phone(var tokens: TokenPersisting = TestTokens()) {
        val defaults = InMemoryKeyValueStore()
        val install = InMemoryKeyValueStore()

        fun connect(vararg kinds: ProviderKind) {
            // Added in the order given, a moment apart.
            var time = 1_000L
            val keys = AIKeys(tokens, defaults, now = { time++ })
            for (kind in kinds) {
                assertTrue(
                    if (kind == ProviderKind.OPENAI_COMPATIBLE) {
                        keys.registerOpenAiCompatible("http://192.0.2.1:11434/v1".toHttpUrl(), key = null, model = model(kind))
                    } else {
                        keys.register(kind, "sk-test-${kind.rawValue}", model(kind))
                    },
                )
            }
        }

        fun switchOff(vararg names: String) {
            val settings = PlaybackSettings(defaults, SignOutCentre())
            settings.askProvidersOff = names.toList()
            settings.close()
        }

        /** Opens the app once, lets it check the phone, and says where a new question then starts. */
        fun launch(inPlaceUpgrade: Boolean, body: AskHarness.() -> Unit = {}): AskAnswerer? =
            AskHarness(defaults = defaults, installState = install, inPlaceUpgrade = inPlaceUpgrade, keyStore = tokens).use { harness ->
                harness.run {
                    coordinator.checkAvailability()?.join()
                    assertEquals("the phone can answer now", AskAvailability.AVAILABLE, coordinator.availability)
                    val start = coordinator.defaultAnswerer
                    body()
                    start
                }
            }

        var stored: String?
            get() = defaults.getString(PlaybackSettings.ASK_DEFAULT_ANSWERER_KEY)
            set(value) = defaults.putString(PlaybackSettings.ASK_DEFAULT_ANSWERER_KEY, value)
    }

    @Test
    fun `an update with one account keeps questions going to it`() {
        val phone = Phone().apply { connect(anthropic) }
        assertEquals(AskAnswerer.ANTHROPIC, phone.launch(inPlaceUpgrade = true))
        assertEquals("anthropic", phone.stored)
    }

    /** The one that has been answering: the first added, whatever order the lists show them in. */
    @Test
    fun `an update with several accounts keeps the first added`() {
        val phone = Phone().apply { connect(server, anthropic, openAi) }
        assertEquals(AskAnswerer.OPENAI_COMPATIBLE, phone.launch(inPlaceUpgrade = true))
        assertEquals("openai-compatible", phone.stored)
    }

    @Test
    fun `an account switched off is passed over, for the middle one and for the last`() {
        val middle = Phone().apply { connect(server, anthropic, openAi) }
        middle.switchOff("openai-compatible")
        assertEquals(AskAnswerer.ANTHROPIC, middle.launch(inPlaceUpgrade = true))
        assertEquals("anthropic", middle.stored)

        val last = Phone().apply { connect(server, anthropic, openAi) }
        last.switchOff("openai-compatible", "anthropic")
        assertEquals(AskAnswerer.OPENAI, last.launch(inPlaceUpgrade = true))
        assertEquals("openai", last.stored)

        val phone = Phone().apply { connect(anthropic) }
        phone.switchOff("anthropic")
        assertEquals("every account off: the phone", AskAnswerer.DEVICE, phone.launch(inPlaceUpgrade = true))
        assertNull(phone.stored)
    }

    @Test
    fun `an update with no account leaves the phone, now and for an account connected later`() {
        val phone = Phone()
        assertEquals(
            AskAnswerer.DEVICE,
            phone.launch(inPlaceUpgrade = true) {
                assertTrue(coordinator.registerKey(anthropic, "sk-ant-test-1", model(anthropic), makeDefault = false))
            },
        )
        assertNull(phone.stored)
        assertEquals("they were asked, and left it on the phone", AskAnswerer.DEVICE, phone.launch(inPlaceUpgrade = true))
        assertNull(phone.stored)
    }

    @Test
    fun `a fresh install is left alone, and so is the update after it`() {
        // A restored backup: the account is there, and so is a key for it.
        val phone = Phone().apply { connect(anthropic) }
        assertEquals(AskAnswerer.DEVICE, phone.launch(inPlaceUpgrade = false))
        assertNull(phone.stored)
        assertEquals("it has had its one look", AskAnswerer.DEVICE, phone.launch(inPlaceUpgrade = true))
        assertNull(phone.stored)
    }

    @Test
    fun `it runs once, so a reader who then chooses the phone keeps it`() {
        val phone = Phone().apply { connect(anthropic) }
        phone.launch(inPlaceUpgrade = true) { coordinator.setDefaultAnswerer(AskAnswerer.DEVICE) }
        assertEquals(AskAnswerer.DEVICE, phone.launch(inPlaceUpgrade = true))
        assertEquals("device", phone.stored)
        // Nor does a default that has since been cleared bring it back.
        phone.defaults.remove(PlaybackSettings.ASK_DEFAULT_ANSWERER_KEY)
        assertEquals(AskAnswerer.DEVICE, phone.launch(inPlaceUpgrade = true))
        assertNull(phone.stored)
    }

    @Test
    fun `a choice already made is left alone, the phone and an account alike`() {
        for ((stored, start) in listOf("device" to AskAnswerer.DEVICE, "openai" to AskAnswerer.OPENAI)) {
            val phone = Phone().apply { connect(anthropic, openAi) }
            phone.stored = stored
            assertEquals(start, phone.launch(inPlaceUpgrade = true))
            assertEquals(stored, phone.stored)
        }
    }

    /**
     * Switching the default account off left it stored, and the next account
     * answering. The phone is asked before any account that is not the stored
     * one, so without this their questions would move to it.
     */
    @Test
    fun `a default that was switched off gives way to the account that has been answering since`() {
        val two = Phone().apply { connect(openAi, anthropic) }
        two.stored = "openai"
        two.switchOff("openai")
        assertEquals(AskAnswerer.ANTHROPIC, two.launch(inPlaceUpgrade = true))
        assertEquals("anthropic", two.stored)

        // The middle one of three stored and off: the first added answers. The
        // first two off, with the first stored: the last does.
        val middle = Phone().apply { connect(server, anthropic, openAi) }
        middle.stored = "anthropic"
        middle.switchOff("anthropic")
        assertEquals(AskAnswerer.OPENAI_COMPATIBLE, middle.launch(inPlaceUpgrade = true))
        assertEquals("openai-compatible", middle.stored)

        val last = Phone().apply { connect(server, anthropic, openAi) }
        last.stored = "openai-compatible"
        last.switchOff("openai-compatible", "anthropic")
        assertEquals(AskAnswerer.OPENAI, last.launch(inPlaceUpgrade = true))
        assertEquals("openai", last.stored)
    }

    @Test
    fun `with every account switched off, the stored default is left as it was`() {
        val phone = Phone().apply { connect(openAi, anthropic) }
        phone.stored = "openai"
        phone.switchOff("openai", "anthropic")
        assertEquals("nothing else is on", AskAnswerer.DEVICE, phone.launch(inPlaceUpgrade = true))
        assertEquals("and switching it on again makes it the default again", "openai", phone.stored)
    }

    @Test
    fun `the phone chosen with accounts switched off is still the reader's choice`() {
        val phone = Phone().apply { connect(openAi, anthropic) }
        phone.stored = "device"
        phone.switchOff("openai")
        assertEquals(AskAnswerer.DEVICE, phone.launch(inPlaceUpgrade = true))
        assertEquals("device", phone.stored)
    }

    /** A fault that passes must not replace the account they chose with another. */
    @Test
    fun `a chosen account whose key does not read back at that launch is not replaced`() {
        val sealed = TestTokens()
        val phone = Phone(sealed).apply { connect(anthropic, openAi) }
        phone.stored = "openai"
        val key = sealed.read("openai")!!
        sealed.delete("openai")
        phone.launch(inPlaceUpgrade = true)
        assertEquals("openai", phone.stored)
        sealed.write(key, "openai")
        assertEquals("and it answers again once it reads", AskAnswerer.OPENAI, phone.launch(inPlaceUpgrade = true))
    }

    /** A Keystore fault that passes must not cost the reader the account they have been asking. */
    @Test
    fun `an account whose key does not read back at that launch is kept, behind one that does`() {
        val sealed = TestTokens()
        val phone = Phone(sealed).apply { connect(anthropic) }
        phone.tokens = NoKeys
        assertEquals("nothing else can answer for now", AskAnswerer.DEVICE, phone.launch(inPlaceUpgrade = true))
        assertEquals("anthropic", phone.stored)
        phone.tokens = sealed
        assertEquals("and it answers again once it reads", AskAnswerer.ANTHROPIC, phone.launch(inPlaceUpgrade = true))

        val both = Phone().apply { connect(anthropic, openAi) }
        both.tokens.delete("anthropic")
        assertEquals("the one that has been answering", AskAnswerer.OPENAI, both.launch(inPlaceUpgrade = true))
        assertEquals("openai", both.stored)
    }
}
