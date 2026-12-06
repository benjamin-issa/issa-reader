package com.benjaminissa.issareader.app.ask

import com.benjaminissa.issareader.app.ui.ask.AskDisclosure
import com.benjaminissa.issareader.ask.AskAnswerer
import com.benjaminissa.issareader.ask.ProviderKind
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * The design's rules for what Ask AI says (its spec, §2.1–2.3), as a test:
 * every sentence the screens can show about where a question goes says what
 * Issa Reader sends and to whom, or points at a privacy policy. None says what
 * another company does with it — stores, keeps, retains, trains on — or calls
 * anything private or secure, and none promises that the book's title, author
 * or chapter names are left out.
 */
class AskCopyRulesTest {
    /** Whole words that would break a rule wherever they appeared. */
    private val forbidden = setOf("store", "stored", "keep", "kept", "retain", "train", "private", "secure", "title", "author", "chapter")

    /** Every disclosure, for each thing the phone can be called, with every band and caption. */
    private fun everything(): List<String> = listOf("phone", "tablet").flatMap { noun ->
        AskAICopy.disclosures(noun) + listOf(
            AskDisclosure.device(noun).heading,
            AskDisclosure.accounts.heading,
            AskDisclosure.chatGpt.heading,
            AskDisclosure.caption(AskAnswerer.DEVICE, noun = noun).heading,
            AskDisclosure.caption(AskAnswerer.OPENAI, chatGptPlan = true, noun = noun).heading,
        ) + ProviderKind.entries.flatMap { kind ->
            listOf(
                AskDisclosure.provider(kind).heading,
                AskDisclosure.key(kind).heading,
                AskDisclosure.caption(AskAnswerer.of(kind), noun = noun).heading,
            )
        }
    }

    private fun words(sentence: String): List<String> =
        Regex("[\\p{L}]+").findAll(sentence.lowercase()).map { it.value }.toList()

    @Test
    fun `no disclosure says what another company does with what it is sent, or promises what is left out`() {
        val all = everything()
        assertTrue("the walk found the sentences", all.size > 60)
        for (sentence in all) {
            val found = words(sentence).filter { it in forbidden }
            assertTrue("\"$sentence\" says ${found.joinToString()}", found.isEmpty())
        }
    }

    /**
     * 1.11.0's sentences — the series' card and Ask by voice — are among the
     * ones the rules are held to, word for word as the iPhone has them but
     * for the machine they name: the phone's noun, and a speech model that is
     * Android's own.
     */
    @Test
    fun `the series and voice sentences are held to the rules, as the iPhone words them`() {
        val added = listOf(
            AskAICopy.SKIP_PARATEXT_NOTE to "Leaves out introductions, character lists, glossaries and previews in the book you’re reading.",
            AskAICopy.SERIES_DOWNLOAD_ACTION to "Download",
            AskAICopy.SERIES_DOWNLOAD_ALL_TITLE to "Ask across the series",
            AskAICopy.seriesDownloadPartialTitle("Book 2") to "Include Book 2",
            AskAICopy.SERIES_DOWNLOAD_NOT_DOWNLOADED to "Not downloaded",
            AskAICopy.SERIES_DOWNLOADING_DETAIL to "You can still ask about this book.",
            AskAICopy.seriesDownloadAll("Books 1–3") to "Download Books 1–3 to ask across the series",
            AskAICopy.seriesDownloadPartial("Book 2", count = 1) to "Download Book 2 to include it",
            AskAICopy.seriesDownloadPartial("Books 1–2", count = 2) to "Download Books 1–2 to include them",
            AskAICopy.seriesDownloading("Books 1–3") to "Downloading Books 1–3…",
            AskAICopy.seriesDownloadFailed("Book 2") to "Book 2 didn’t download.",
            AskAICopy.VOICE_PREPARING to "Starting microphone…",
            AskAICopy.VOICE_LISTENING to "Listening…",
            AskAICopy.VOICE_DOWNLOADING to "Preparing on-device speech…",
            AskAICopy.VOICE_DIDNT_CATCH_THAT to "Didn’t catch that. Tap the mic to try again.",
            AskAICopy.voiceMicDenied("phone") to "Microphone access is turned off for Issa Reader. Turn it on in Settings on this phone to ask by voice.",
            AskAICopy.VOICE_UNSUPPORTED to "On-device voice isn’t available for this language.",
            AskAICopy.VOICE_DOWNLOAD_FAILED to "Couldn’t download Android’s on-device speech model. Check your connection and try again.",
            AskAICopy.VOICE_AUDIO_UNAVAILABLE to "Couldn’t start the microphone right now.",
            AskAICopy.VOICE_ACTION_LABEL to "Ask by voice",
            AskAICopy.VOICE_STOP_LABEL to "Stop listening",
            AskAICopy.VOICE_CANCEL_LABEL to "Cancel voice input",
            AskAICopy.VOICE_OPEN_SETTINGS to "Open Settings",
            AskAICopy.voiceOnDeviceNote("phone") to "Transcribed on this phone",
            AskAICopy.voiceDidYouMean("Alice") to "Did you mean Alice?",
        )
        val walked = AskAICopy.disclosures("phone")
        for ((sentence, expected) in added) {
            assertEquals(expected, sentence)
            assertTrue("\"$sentence\" is not among the sentences the rules are held to", sentence in walked)
        }
        assertEquals("Transcribed on this tablet", AskAICopy.voiceOnDeviceNote("tablet"))
        assertTrue(AskAICopy.voiceMicDenied("tablet") in AskAICopy.disclosures("tablet"))
    }

    /**
     * "Never sent" is how a promise that something is left out is worded,
     * and none is made. The deck's one use of the words is the accounts
     * card's "It’s never sent elsewhere.": what Issa Reader does when a
     * provider cannot answer — it does not send the question on — which is
     * the app's own behaviour, not a promise about the book's text.
     */
    @Test
    fun `never sent is said once, of Issa Reader's own behaviour`() {
        val saying = everything().filter { it.lowercase().contains("never sent") }.toSet()
        assertEquals(setOf(AskAICopy.ACCOUNTS_FACT_FALLBACK), saying)
        assertTrue(AskAICopy.ACCOUNTS_FACT_FALLBACK.endsWith("It’s never sent elsewhere."))
    }

    @Test
    fun `every policy is linked, and only by what it is`() {
        for (kind in ProviderKind.entries) {
            val governed = AskAICopy.governedOne(kind)
            assertEquals("Governed by ${kind.displayName}’s privacy policy.", governed.text)
            assertEquals(listOf(kind.privacyPolicyUrl), governed.parts.mapNotNull { it.url })
        }
        assertEquals(
            listOf(ProviderKind.OPENAI.privacyPolicyUrl, ProviderKind.ANTHROPIC.privacyPolicyUrl),
            AskAICopy.governedAccounts.parts.mapNotNull { it.url },
        )
        assertEquals(listOf("https://policies.google.com/privacy"), AskAICopy.governedGoogle.parts.mapNotNull { it.url })
    }

    /**
     * Android's sentence about Gemini Nano once described Google's
     * diagnostics. Now it says what Issa Reader sends — nothing — and whose
     * policy governs the model (the design's open decision 1).
     */
    @Test
    fun `the phone's promise says what Issa Reader sends, and points at Google's policy`() {
        assertEquals(
            "Answered on this phone. Issa Reader sends nothing. Gemini Nano is part of Android, governed by Google’s privacy " +
                "policy. Answers stay within what you’ve read, but they can include spoilers and mistakes.",
            AskCopy.promise("phone"),
        )
        assertTrue(words(AskCopy.promise("phone")).none { it == "diagnostics" })
    }
}
