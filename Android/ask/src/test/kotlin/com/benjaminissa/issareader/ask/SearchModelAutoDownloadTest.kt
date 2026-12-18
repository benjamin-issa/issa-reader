package com.benjaminissa.issareader.ask

import com.benjaminissa.issareader.ask.SearchModelAutoDownload.Decision
import com.benjaminissa.issareader.ask.SearchModelAutoDownload.Network
import org.junit.Assert.assertEquals
import org.junit.Test

/**
 * When the search model downloads without being asked (1.12.1): Swift's
 * `SearchModelAutoDownloadTests`, the rule alone. The coordinator's suites
 * hold it to its one caller.
 */
class SearchModelAutoDownloadTest {
    private fun decide(
        before: Set<String>?,
        after: Set<String>,
        supported: Boolean = true,
        installedOrDownloading: Boolean = false,
        declined: Boolean = false,
        network: Network = Network.UNMETERED,
    ) = SearchModelAutoDownload.decide(before, after, supported, installedOrDownloading, declined, network)

    @Test
    fun `the set gaining a member on Wi-Fi starts the download with no question`() {
        assertEquals(Decision.START, decide(before = emptySet(), after = setOf("anthropic")))
        assertEquals("a second account as well", Decision.START, decide(before = setOf("anthropic"), after = setOf("anthropic", "openai")))
    }

    @Test
    fun `on a metered connection the reader is asked, and with none it waits for Wi-Fi`() {
        assertEquals(Decision.ASK, decide(before = emptySet(), after = setOf("openai"), network = Network.METERED))
        assertEquals(Decision.WAIT_FOR_WIFI, decide(before = emptySet(), after = setOf("openai"), network = Network.OFFLINE))
    }

    @Test
    fun `with Data Saver holding background data back there is no question, and it waits for Wi-Fi`() {
        assertEquals(Decision.WAIT_FOR_WIFI, decide(before = emptySet(), after = setOf("openai"), network = Network.RESTRICTED))
        assertEquals("declined is declined there too", Decision.NOTHING, decide(before = emptySet(), after = setOf("openai"), declined = true, network = Network.RESTRICTED))
    }

    @Test
    fun `the first reading, at launch or after an update, only sets the baseline`() {
        assertEquals(Decision.NOTHING, decide(before = null, after = setOf("anthropic")))
        assertEquals(Decision.NOTHING, decide(before = null, after = setOf("anthropic"), network = Network.METERED))
    }

    @Test
    fun `an edit to an account already in the set, or one leaving it, starts nothing`() {
        assertEquals("a new key for the same account", Decision.NOTHING, decide(before = setOf("openai"), after = setOf("openai")))
        assertEquals("one switched off", Decision.NOTHING, decide(before = setOf("openai", "anthropic"), after = setOf("openai")))
        assertEquals("Ask switched off", Decision.NOTHING, decide(before = setOf("openai"), after = emptySet()))
    }

    @Test
    fun `nothing where the model cannot run, is here or coming, or was declined`() {
        val gained = setOf("anthropic")
        assertEquals(Decision.NOTHING, decide(before = emptySet(), after = gained, supported = false))
        assertEquals(Decision.NOTHING, decide(before = emptySet(), after = gained, installedOrDownloading = true))
        assertEquals(Decision.NOTHING, decide(before = emptySet(), after = gained, declined = true))
        assertEquals(Decision.NOTHING, decide(before = emptySet(), after = gained, declined = true, network = Network.METERED))
    }
}
