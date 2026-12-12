package com.benjaminissa.issareader.app.ask

import com.benjaminissa.issareader.app.model.PlaybackSettings
import com.benjaminissa.issareader.app.model.SignOutCentre
import com.benjaminissa.issareader.ask.AskAnswerer
import com.benjaminissa.issareader.ask.ProviderKind
import com.benjaminissa.issareader.core.InMemoryKeyValueStore
import com.benjaminissa.issareader.core.KeyValueStore
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * Which places a question can go, and where a new one starts (Ask AI
 * settings, after 1.9.0 (13)): Swift's `AskPlacesTests`.
 *
 * Several places can be on at once and one of them is the default. The tests
 * hold the rules to the table in the design's spec (§4.3): which places are
 * offered and in what order, what the default falls back to, and how the
 * setting of builds up to 1.9.0 (13) is carried over. Apple's servers are not
 * here, as they are not on Android (`PORTING.md`).
 */
class AskPlacesTest {
    private fun settings(store: KeyValueStore = InMemoryKeyValueStore()) = PlaybackSettings(store, SignOutCentre())

    private val openAi = ProviderKind.OPENAI
    private val anthropic = ProviderKind.ANTHROPIC

    // Migration

    /** What builds up to 1.9.0 (13) could have stored, and what each should become. */
    private data class Legacy(val provider: String?, val expectedDefault: String?)

    private val legacies = listOf(
        Legacy(provider = null, expectedDefault = null),
        Legacy(provider = "openai", expectedDefault = "openai"),
        Legacy(provider = "anthropic", expectedDefault = "anthropic"),
        // An empty name names nothing, and is removed all the same.
        Legacy(provider = "", expectedDefault = null),
    )

    @Test
    fun `the old setting is carried over once, and the old key removed`() {
        for (legacy in legacies) {
            val store = InMemoryKeyValueStore()
            legacy.provider?.let { store.putString(PlaybackSettings.LEGACY_DEFAULT_PROVIDER_KEY, it) }

            val settings = settings(store)
            assertEquals("$legacy", legacy.expectedDefault, settings.askDefaultAnswerer)
            assertNull("$legacy", store.getString(PlaybackSettings.LEGACY_DEFAULT_PROVIDER_KEY))

            // A second launch changes nothing, and a reader who has since chosen
            // the phone keeps it.
            settings.askDefaultAnswerer = "device"
            settings.close()
            val relaunched = settings(store)
            assertEquals("$legacy", "device", relaunched.askDefaultAnswerer)
            relaunched.close()
        }
    }

    @Test
    fun `a default this build already wrote is not overwritten by an old key`() {
        val store = InMemoryKeyValueStore()
        store.putString(PlaybackSettings.ASK_DEFAULT_ANSWERER_KEY, "device")
        store.putString(PlaybackSettings.LEGACY_DEFAULT_PROVIDER_KEY, "openai")
        val settings = settings(store)
        assertEquals("device", settings.askDefaultAnswerer)
        assertNull(store.getString(PlaybackSettings.LEGACY_DEFAULT_PROVIDER_KEY))
        settings.close()
    }

    @Test
    fun `a reader who never chose has nothing stored`() {
        val settings = settings()
        assertNull(settings.askDefaultAnswerer)
        assertTrue(settings.askProvidersOff.isEmpty())
        assertFalse(settings.askSetupNudgeDismissed)
        settings.close()
    }

    @Test
    fun `every new setting is what a relaunch restores`() {
        val store = InMemoryKeyValueStore()
        val settings = settings(store)
        settings.askDefaultAnswerer = "anthropic"
        settings.askProvidersOff = listOf("openai")
        settings.askSetupNudgeDismissed = true
        settings.close()
        val relaunched = settings(store)
        assertEquals("anthropic", relaunched.askDefaultAnswerer)
        assertEquals(listOf("openai"), relaunched.askProvidersOff)
        assertTrue(relaunched.askSetupNudgeDismissed)
        relaunched.close()
    }

    // Offered, and in what order

    private data class Case(
        val deviceSupported: Boolean,
        val registered: List<ProviderKind>,
        val off: List<String>,
        val offered: List<AskAnswerer>,
    )

    private val cases = listOf(
        // Nothing connected.
        Case(deviceSupported = true, registered = emptyList(), off = emptyList(), offered = listOf(AskAnswerer.DEVICE)),
        // A phone that cannot run Gemini Nano offers nothing of its own.
        Case(deviceSupported = false, registered = emptyList(), off = emptyList(), offered = emptyList()),
        // Providers, always OpenAI before Anthropic before the reader's own server, whatever order they came in.
        Case(
            deviceSupported = true, registered = listOf(ProviderKind.OPENAI_COMPATIBLE, anthropic, openAi), off = emptyList(),
            offered = listOf(AskAnswerer.DEVICE, AskAnswerer.OPENAI, AskAnswerer.ANTHROPIC, AskAnswerer.OPENAI_COMPATIBLE),
        ),
        Case(
            deviceSupported = false, registered = listOf(ProviderKind.OPENAI_COMPATIBLE, openAi), off = listOf("openai"),
            offered = listOf(AskAnswerer.OPENAI_COMPATIBLE),
        ),
        Case(
            deviceSupported = true, registered = listOf(anthropic, openAi), off = emptyList(),
            offered = listOf(AskAnswerer.DEVICE, AskAnswerer.OPENAI, AskAnswerer.ANTHROPIC),
        ),
        Case(deviceSupported = true, registered = listOf(anthropic), off = emptyList(), offered = listOf(AskAnswerer.DEVICE, AskAnswerer.ANTHROPIC)),
        // One switched off.
        Case(
            deviceSupported = true, registered = listOf(anthropic, openAi), off = listOf("anthropic"),
            offered = listOf(AskAnswerer.DEVICE, AskAnswerer.OPENAI),
        ),
        Case(deviceSupported = false, registered = listOf(anthropic, openAi), off = listOf("openai"), offered = listOf(AskAnswerer.ANTHROPIC)),
        // Switched off, on a phone that cannot answer: nowhere.
        Case(deviceSupported = false, registered = listOf(openAi), off = listOf("openai"), offered = emptyList()),
        // A name in the off list that is not connected changes nothing.
        Case(deviceSupported = true, registered = listOf(openAi), off = listOf("anthropic"), offered = listOf(AskAnswerer.DEVICE, AskAnswerer.OPENAI)),
    )

    @Test
    fun `the places offered, in order`() {
        for (case in cases) {
            assertEquals("$case", case.offered, AskDefaults.offered(case.registered, case.off, case.deviceSupported))
        }
    }

    // The default

    @Test
    fun `the stored default while it is on, otherwise the phone`() {
        val all = listOf(AskAnswerer.DEVICE, AskAnswerer.OPENAI, AskAnswerer.ANTHROPIC)
        val both = listOf(openAi, anthropic)
        assertEquals(AskAnswerer.DEVICE, AskDefaults.defaultAnswerer(null, all, both))
        assertEquals(AskAnswerer.OPENAI, AskDefaults.defaultAnswerer("openai", all, both))
        assertEquals(AskAnswerer.ANTHROPIC, AskDefaults.defaultAnswerer("anthropic", all, both))
        // Off, not connected, or a name nothing knows: the fallback.
        assertEquals(AskAnswerer.DEVICE, AskDefaults.defaultAnswerer("anthropic", listOf(AskAnswerer.DEVICE, AskAnswerer.OPENAI), both))
        assertEquals("Apple's servers are not a place here", AskAnswerer.DEVICE, AskDefaults.defaultAnswerer("cloud", all, both))
        assertEquals(AskAnswerer.DEVICE, AskDefaults.defaultAnswerer("mistral", all, both))
        // Nothing at all: nowhere.
        assertNull(AskDefaults.defaultAnswerer(null, emptyList(), emptyList()))
        assertNull(AskDefaults.defaultAnswerer(null, emptyList(), both))
    }

    /**
     * On a phone that cannot run Gemini Nano, builds up to 1.9.0 (13) started
     * a question on the provider the reader added first. The fallback keeps
     * that, whatever order the lists show the providers in, so an upgrade
     * never moves the reader's questions to another bill.
     */
    @Test
    fun `with no phone to fall back on, the provider added first that is on`() {
        val offered = listOf(AskAnswerer.OPENAI, AskAnswerer.ANTHROPIC)
        assertEquals(AskAnswerer.ANTHROPIC, AskDefaults.defaultAnswerer(null, offered, registered = listOf(anthropic, openAi)))
        assertEquals(AskAnswerer.OPENAI, AskDefaults.defaultAnswerer(null, offered, registered = listOf(openAi, anthropic)))
        assertEquals(AskAnswerer.ANTHROPIC, AskDefaults.defaultAnswerer("device", offered, registered = listOf(anthropic, openAi)))
        // The first added is off: the next added that is on.
        assertEquals(AskAnswerer.OPENAI, AskDefaults.defaultAnswerer(null, listOf(AskAnswerer.OPENAI), registered = listOf(anthropic, openAi)))
        // A choice that is on still wins.
        assertEquals(AskAnswerer.OPENAI, AskDefaults.defaultAnswerer("openai", offered, registered = listOf(anthropic, openAi)))
        // The lists keep their own order regardless.
        assertEquals(offered, AskDefaults.offered(listOf(anthropic, openAi), emptyList(), deviceSupported = false))
    }

    @Test
    fun `replacing a key keeps its switch, and sets or clears the default as asked`() {
        val settings = settings()
        AskDefaults.setProvider(anthropic, on = false, settings = settings)
        AskDefaults.providerReplaced(anthropic, makeDefault = true, settings = settings)
        assertEquals("anthropic", settings.askDefaultAnswerer)
        assertEquals("the switch is the reader's", listOf("anthropic"), settings.askProvidersOff)

        AskDefaults.providerReplaced(anthropic, makeDefault = false, settings = settings)
        assertNull(settings.askDefaultAnswerer)

        // Another provider's default is not touched, and null touches nothing.
        AskDefaults.setDefault(AskAnswerer.OPENAI, settings)
        AskDefaults.providerReplaced(anthropic, makeDefault = false, settings = settings)
        assertEquals("openai", settings.askDefaultAnswerer)
        AskDefaults.providerReplaced(openAi, makeDefault = null, settings = settings)
        assertEquals("openai", settings.askDefaultAnswerer)
        assertEquals(listOf("anthropic"), settings.askProvidersOff)
        settings.close()
    }

    @Test
    fun `lists put the default first, then the rest in order`() {
        val all = listOf(AskAnswerer.DEVICE, AskAnswerer.OPENAI, AskAnswerer.ANTHROPIC)
        assertEquals(listOf(AskAnswerer.OPENAI, AskAnswerer.DEVICE, AskAnswerer.ANTHROPIC), AskDefaults.defaultFirst(all, AskAnswerer.OPENAI))
        assertEquals(all, AskDefaults.defaultFirst(all, AskAnswerer.DEVICE))
        assertEquals(all, AskDefaults.defaultFirst(all, null))
        assertEquals(listOf(AskAnswerer.DEVICE), AskDefaults.defaultFirst(listOf(AskAnswerer.DEVICE), AskAnswerer.ANTHROPIC))
    }

    @Test
    fun `a stored value names each place, and only those`() {
        for (answerer in AskAnswerer.entries) {
            assertEquals(answerer, AskDefaults.answerer(AskDefaults.settingsValue(answerer)))
        }
        assertEquals(ProviderKind.OPENAI.rawValue, AskDefaults.settingsValue(AskAnswerer.OPENAI))
        assertEquals("openai-compatible", AskDefaults.settingsValue(AskAnswerer.OPENAI_COMPATIBLE))
        assertNull(AskDefaults.answerer(null))
        assertNull("the provider's raw name, not the case's", AskDefaults.answerer("OPENAI"))
    }

    // Turning things off and on

    @Test
    fun `turning off the default falls back, and turning it on again restores it`() {
        val settings = settings()
        val registered = listOf(openAi, anthropic)
        fun start(): AskAnswerer? =
            AskDefaults.defaultAnswerer(settings.askDefaultAnswerer, AskDefaults.offered(settings, registered, deviceSupported = true), registered)
        AskDefaults.setDefault(AskAnswerer.ANTHROPIC, settings)
        assertEquals(AskAnswerer.ANTHROPIC, start())
        AskDefaults.setProvider(anthropic, on = false, settings = settings)
        assertEquals(AskAnswerer.DEVICE, start())
        assertEquals(listOf(anthropic), AskDefaults.switchedOff(registered, settings.askProvidersOff))
        AskDefaults.setProvider(anthropic, on = true, settings = settings)
        assertEquals(AskAnswerer.ANTHROPIC, start())
        assertTrue(settings.askProvidersOff.isEmpty())
        settings.close()
    }

    @Test
    fun `switching a provider off twice lists it once`() {
        val settings = settings()
        AskDefaults.setProvider(openAi, on = false, settings = settings)
        AskDefaults.setProvider(openAi, on = false, settings = settings)
        assertEquals(listOf("openai"), settings.askProvidersOff)
        settings.close()
    }

    @Test
    fun `signing out of the default clears it, and forgets its switch`() {
        val settings = settings()
        AskDefaults.setDefault(AskAnswerer.OPENAI, settings)
        AskDefaults.setProvider(openAi, on = false, settings = settings)
        AskDefaults.providerRemoved(openAi, settings)
        assertNull(settings.askDefaultAnswerer)
        assertTrue(settings.askProvidersOff.isEmpty())

        // Another provider's default is not touched.
        AskDefaults.setDefault(AskAnswerer.ANTHROPIC, settings)
        AskDefaults.providerRemoved(openAi, settings)
        assertEquals("anthropic", settings.askDefaultAnswerer)
        settings.close()
    }

    @Test
    fun `a provider just connected is on, and the default only when asked`() {
        val settings = settings()
        settings.askProvidersOff = listOf("anthropic")
        AskDefaults.providerConnected(anthropic, makeDefault = false, settings = settings)
        assertTrue(settings.askProvidersOff.isEmpty())
        assertNull(settings.askDefaultAnswerer)
        AskDefaults.providerConnected(openAi, makeDefault = true, settings = settings)
        assertEquals("openai", settings.askDefaultAnswerer)
        settings.close()
    }

    @Test
    fun `Ask is offered on a phone without Gemini Nano only while a provider is on`() {
        assertFalse(AskDefaults.hasProviderOn(emptyList(), emptyList()))
        assertTrue(AskDefaults.hasProviderOn(listOf(openAi), emptyList()))
        assertFalse(AskDefaults.hasProviderOn(listOf(openAi), listOf("openai")))
        assertTrue(AskDefaults.hasProviderOn(listOf(openAi, anthropic), listOf("openai")))
    }
}
