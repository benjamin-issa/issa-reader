package com.benjaminissa.issareader.app.ask

import com.benjaminissa.issareader.app.SharedFixtures
import com.benjaminissa.issareader.app.ui.ask.AskDisclosure
import com.benjaminissa.issareader.app.ui.ask.AskSentFact
import com.benjaminissa.issareader.ask.AskAnswerer
import com.benjaminissa.issareader.ask.ProviderKind
import com.benjaminissa.issareader.core.sync.SeriesGroup
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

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

    /**
     * Every disclosure, for each thing the phone can be called, with every
     * band and caption as TalkBack reads it — the heading and every label
     * under it — and the caption under the Ask sheet's send buttons.
     */
    private fun everything(): List<String> = listOf("phone", "tablet").flatMap { noun ->
        AskAICopy.disclosures(noun) + bandsThatSend.map { it.spoken } + AskDisclosure.device(noun).spoken +
            sheetBands(noun).map { it.spoken } + AskSentFact.entries.map { it.text(noun) }
    } + seriesCaptions

    /**
     * Every band a place that sends something is drawn with, outside the Ask
     * sheet: the accounts' card, the ChatGPT page, the key pages and the
     * manage pages.
     */
    private val bandsThatSend: List<AskDisclosure> =
        listOf(AskDisclosure.accounts, AskDisclosure.chatGpt) + ProviderKind.entries.flatMap { listOf(AskDisclosure.provider(it), AskDisclosure.key(it)) } +
            AskDisclosure.server("192.168.1.20:11434")

    /** The Ask sheet's band, for every place, either way of paying, with the series offered and not. */
    private fun sheetBands(noun: String): List<AskDisclosure> = AskAnswerer.entries.flatMap { answerer ->
        listOf(false, true).flatMap { chatGptPlan ->
            listOf(null, "192.168.1.20:11434").flatMap { host ->
                listOf(false, true).map { offered ->
                    AskDisclosure.caption(answerer, chatGptPlan = chatGptPlan, noun = noun, serverHost = host).offeringSeries(offered)
                }
            }
        }
    }

    /**
     * `AskSeriesResolution.scopeCaption`, as the sheet can show it: one
     * earlier book or several, with a book that is not downloaded, and with
     * one that could not be opened. Its words come from the books' numbers
     * alone, so the books are stubs.
     */
    private val seriesCaptions: List<String>
        get() {
            fun entry(number: Int) = SeriesGroup.EarlierBooks.Entry(
                SharedFixtures.decodeBook(
                    mapOf(
                        "uuid" to "book-$number", "title" to "Book",
                        "authors" to emptyList<Any>(), "narrators" to emptyList<Any>(), "creators" to emptyList<Any>(),
                        "collections" to emptyList<Any>(), "identifiers" to emptyList<Any>(), "tags" to emptyList<Any>(),
                        "series" to emptyList<Any>(),
                    ),
                ),
                number,
                File("/dev/null"),
            )
            val one = AskSeriesResolution(currentNumber = 2, usable = listOf(entry(1)), missingNumbers = emptyList())
            val gaps = AskSeriesResolution(
                currentNumber = 5, usable = listOf(entry(1), entry(2)), missingNumbers = listOf(3), failedNumbers = listOf(4),
            )
            return listOf(
                one.scopeCaption(omittingMissing = false),
                gaps.scopeCaption(omittingMissing = false),
                gaps.scopeCaption(omittingMissing = true),
            )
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
     * "Never sent" is how a promise that something is left out is worded.
     * Two sentences say it, and both promise what Issa Reader itself does.
     * One is the accounts card's "It’s never sent elsewhere.": where it
     * sends a question a provider could not answer — nowhere — in the
     * deck's own words. The other closes "What is sent when you ask", and
     * names only what no request is built from: text past the reading
     * boundary, which every read of the index is bounded by; books outside
     * the series, which a question never opens; and the reader's server and
     * sign-in, which the Ask engine is never handed. Neither is the promise
     * the rule is about, that a book's name is left out of its own text.
     */
    @Test
    fun `never sent is said twice, each time of Issa Reader's own behaviour`() {
        val saying = everything().filter { it.lowercase().contains("never sent") }.toSet()
        assertEquals(setOf(AskAICopy.ACCOUNTS_FACT_FALLBACK, AskAICopy.SENT_NEVER), saying)
        assertTrue(AskAICopy.ACCOUNTS_FACT_FALLBACK.endsWith("It’s never sent elsewhere."))
        assertTrue(AskAICopy.SENT_NEVER.startsWith("Never sent: "))
    }

    // What each band lists

    @Test
    fun `every place that sends something names all three things it can be sent`() {
        assertEquals(9, bandsThatSend.size)
        for (band in bandsThatSend) {
            assertEquals(band.heading, listOf(AskDisclosure.Sent.QUESTION, AskDisclosure.Sent.BOOK, AskDisclosure.Sent.EARLIER_BOOKS), band.sent)
            assertEquals(
                band.heading,
                listOf("Your question", "The book so far", "Earlier books, if you ask across the series"),
                band.sent.map { it.title },
            )
            assertTrue(band.heading, band.carriesLabels)
        }
        for (noun in listOf("phone", "tablet")) {
            assertEquals("nothing leaves the $noun, so nothing is listed", emptyList<AskDisclosure.Sent>(), AskDisclosure.device(noun).sent)
            assertFalse(AskDisclosure.device(noun).carriesLabels)
            assertEquals(emptyList<AskDisclosure.Sent>(), AskDisclosure.warning(AskAICopy.deviceUnavailableBand(noun)).sent)
        }
        // Each label has an icon of its own to be told by.
        assertEquals(3, AskDisclosure.Sent.entries.map { it.symbol }.toSet().size)
    }

    @Test
    fun `TalkBack hears the heading and every label as one sentence`() {
        assertEquals(
            "Sent to the account you ask with: Your question, The book so far, Earlier books, if you ask across the series",
            AskDisclosure.accounts.spoken,
        )
        assertEquals(
            "Sent to Anthropic when you ask with this key: Your question, The book so far, Earlier books, if you ask across the series",
            AskDisclosure.key(ProviderKind.ANTHROPIC).spoken,
        )
        for (band in bandsThatSend) {
            for (label in band.sent) assertTrue(band.heading, band.spoken.contains(label.title))
        }
        assertEquals("nothing is listed after it", AskAICopy.bandDevice("phone"), AskDisclosure.device("phone").spoken)
    }

    /**
     * The sheet speaks for one book. Where that book has earlier ones on the
     * phone to send, its band names them; where it has none, it does not
     * name what this question cannot send.
     */
    @Test
    fun `the Ask sheet's band names earlier books only where it offers to send them`() {
        val oneBook = listOf(AskDisclosure.Sent.QUESTION, AskDisclosure.Sent.BOOK)
        for (answerer in listOf(AskAnswerer.OPENAI, AskAnswerer.ANTHROPIC, AskAnswerer.OPENAI_COMPATIBLE)) {
            for (chatGptPlan in listOf(false, true)) {
                val band = AskDisclosure.caption(answerer, chatGptPlan = chatGptPlan, noun = "phone")
                assertEquals("$answerer, as the sheet opens on a book", oneBook, band.sent)
                assertEquals("$answerer", oneBook + AskDisclosure.Sent.EARLIER_BOOKS, band.offeringSeries(true).sent)
                assertEquals("$answerer", oneBook, band.offeringSeries(false).sent)
                // Offered and then not, as when the reader picks the phone and
                // comes back: the label goes with the offer.
                assertEquals("$answerer", oneBook, band.offeringSeries(true).offeringSeries(false).sent)
                assertEquals(band.heading, band.offeringSeries(true).heading)
                assertEquals(
                    "${band.heading}: Your question, The book so far, Earlier books, if you ask across the series",
                    band.offeringSeries(true).spoken,
                )
                assertEquals("${band.heading}: Your question, The book so far", band.offeringSeries(false).spoken)
            }
        }
        for (offered in listOf(false, true)) {
            val device = AskDisclosure.caption(AskAnswerer.DEVICE, noun = "phone").offeringSeries(offered)
            assertEquals("the phone is sent nothing, series or not", emptyList<AskDisclosure.Sent>(), device.sent)
            assertEquals(AskAICopy.bandDevice("phone"), device.spoken)
        }
    }

    // What a reader agrees to

    /**
     * The two halves every consent has: what a question sends and to whom,
     * and what a question across a series adds. A review of 1.11.0 found the
     * second half said nowhere but under the Ask sheet's send buttons.
     */
    @Test
    fun `every consent says what a question sends, and what a series question adds`() {
        for (noun in listOf("phone", "tablet")) {
            // A reader's own server by its address, or as "your AI server" —
            // in sentence case, where Swift's test lowered both sides.
            val consents = listOf(AskAICopy.chatGptConsent(noun) to "OpenAI", AskAICopy.serverConsent("192.168.1.20:11434", noun) to "192.168.1.20:11434") +
                ProviderKind.entries.map { AskAICopy.keyConsent(it, noun) to it.nameInSentence }
            assertEquals(5, consents.size)
            for ((sentence, company) in consents) {
                assertTrue(sentence, sentence.contains("your question and the book up to your place are sent to $company."))
                assertTrue(sentence, sentence.endsWith("If you ask across a series, passages from the earlier books on this $noun are sent too."))
                assertTrue("\"$sentence\" is not among the sentences the rules are held to", sentence in AskAICopy.disclosures(noun))
            }
        }
        // The iPhone's sentences, but for the machine they name.
        assertEquals(
            "When you ask with ChatGPT, your question and the book up to your place are sent to OpenAI. " +
                "If you ask across a series, passages from the earlier books on this phone are sent too.",
            AskAICopy.chatGptConsent("phone"),
        )
        assertEquals(
            "When you ask with this key, your question and the book up to your place are sent to Anthropic. " +
                "If you ask across a series, passages from the earlier books on this tablet are sent too.",
            AskAICopy.keyConsent(ProviderKind.ANTHROPIC, "tablet"),
        )
    }

    // What is sent when you ask

    /**
     * The section's sentences are the iPhone's, word for word but for the
     * phone's noun, wherever the phone does what the iPhone does. Two are
     * Android's own, because the facts are: Gemini Nano answers through ML
     * Kit, which reports diagnostics of its own to Google, so the phone's row
     * says what Issa Reader sends; and a spoken question is heard by
     * Android's recogniser, not by the app, so the voice row says who turns
     * it into text and what Issa Reader does with the audio. There is no row
     * for Apple's servers.
     */
    @Test
    fun `what is sent is worded as the iPhone words it, but for the phone's own facts`() {
        val rows = listOf(
            AskSentFact.DEVICE to "On this phone: Issa Reader sends nothing. The answer is made here.",
            AskSentFact.ACCOUNTS to "To your AI account: your question, and the book up to your place.",
            AskSentFact.SERIES to "Across a series: passages from anywhere in the earlier books on this phone, with their book numbers.",
            AskSentFact.OWN_FILES to "Books you added from your files are sent the same way when you ask about them.",
            AskSentFact.FOLLOW_UP to "In a follow-up: the earlier questions and answers of that conversation.",
            AskSentFact.VOICE to "Spoken questions are turned into text on this phone by Android’s speech recognition. " +
                "Issa Reader doesn’t save or send the audio.",
            AskSentFact.OPENAI_CODE to "OpenAI also gets a random caching code with each question, the same for one book while the app is open. " +
                "It’s made on this phone and says nothing about you or the book.",
            AskSentFact.NEVER_SENT to "Never sent: anything past your place in the book you’re reading, any book outside its series, " +
                "or your server’s address and sign-in.",
        )
        assertEquals("every row is worded here", AskSentFact.entries, rows.map { it.first })
        val walked = AskAICopy.disclosures("phone")
        assertEquals("What is sent when you ask", AskAICopy.SENT_HEADER)
        assertTrue(AskAICopy.SENT_HEADER in walked)
        for ((fact, expected) in rows) {
            assertEquals(expected, fact.text("phone"))
            assertTrue("\"$expected\" is not among the sentences the rules are held to", expected in walked)
        }
        // A tablet's rows name the tablet, and are walked too.
        assertEquals("On this tablet: Issa Reader sends nothing. The answer is made here.", AskSentFact.DEVICE.text("tablet"))
        for (fact in AskSentFact.entries) assertTrue(fact.name, fact.text("tablet") in AskAICopy.disclosures("tablet"))
        assertTrue(rows.none { (_, sentence) -> sentence.contains("Apple") })
    }

    @Test
    fun `the section lists the phone only where its card says it answers, and voice only where it is offered`() {
        val everything = AskSentFact.shown(deviceAnswers = true, voiceOffered = true)
        assertEquals(AskSentFact.entries, everything)
        assertEquals(AskSentFact.DEVICE, everything.first())
        assertEquals(AskSentFact.NEVER_SENT, everything.last())

        // A phone that cannot run Gemini Nano still draws its card, to say
        // so: the row that says the answer is made here goes.
        val noDeviceModel = AskSentFact.shown(deviceAnswers = false, voiceOffered = true)
        assertEquals(AskSentFact.entries - AskSentFact.DEVICE, noDeviceModel)
        assertEquals(AskSentFact.ACCOUNTS, noDeviceModel.first())

        // A phone with no speech recogniser of its own draws no microphone,
        // and the section does not say what a spoken question sends.
        val noVoice = AskSentFact.shown(deviceAnswers = true, voiceOffered = false)
        assertEquals(AskSentFact.entries - AskSentFact.VOICE, noVoice)

        // Whatever the phone, the rest is listed, in the same order: a
        // reader with nothing connected sees what an account would be sent.
        val always = listOf(
            AskSentFact.ACCOUNTS, AskSentFact.SERIES, AskSentFact.OWN_FILES, AskSentFact.FOLLOW_UP, AskSentFact.OPENAI_CODE,
            AskSentFact.NEVER_SENT,
        )
        for (deviceAnswers in listOf(false, true)) {
            for (voiceOffered in listOf(false, true)) {
                val rows = AskSentFact.shown(deviceAnswers = deviceAnswers, voiceOffered = voiceOffered)
                assertEquals("device $deviceAnswers, voice $voiceOffered", always, rows.filter { it in always })
                assertEquals(deviceAnswers, AskSentFact.DEVICE in rows)
                assertEquals(voiceOffered, AskSentFact.VOICE in rows)
            }
        }
    }

    @Test
    fun `every row has its own sentence, tag and icon`() {
        for (noun in listOf("phone", "tablet")) {
            val sentences = AskSentFact.entries.map { it.text(noun) }
            assertEquals(sentences.size, sentences.toSet().size)
            assertTrue(sentences.none { it.isEmpty() })
        }
        assertEquals(AskSentFact.entries.size, AskSentFact.entries.map { it.tag }.toSet().size)
        assertEquals(AskSentFact.entries.size, AskSentFact.entries.map { it.symbol }.toSet().size)
    }

    @Test
    fun `every policy is linked, and only by what it is`() {
        for (kind in listOf(ProviderKind.OPENAI, ProviderKind.ANTHROPIC)) {
            val governed = AskAICopy.governedOne(kind)
            assertEquals("Governed by ${kind.displayName}’s privacy policy.", governed.text)
            assertEquals(listOf(kind.privacyPolicyUrl), governed.parts.mapNotNull { it.url })
        }
        // A reader's own server has no policy to link: whoever runs it sets its terms.
        val server = AskAICopy.governedOne(ProviderKind.OPENAI_COMPATIBLE)
        assertEquals("Governed by whoever operates this server.", server.text)
        assertTrue(server.parts.none { it.url != null })
        assertEquals(
            listOf(ProviderKind.OPENAI.privacyPolicyUrl, ProviderKind.ANTHROPIC.privacyPolicyUrl),
            AskAICopy.governedAccounts.parts.mapNotNull { it.url },
        )
        assertEquals(listOf("https://policies.google.com/privacy"), AskAICopy.governedGoogle.parts.mapNotNull { it.url })
    }

    /**
     * Finding 13: the accounts card lists the reader's own server, so its
     * policy line names that server's operator too. Swift's line kept naming
     * OpenAI's and Anthropic's policies alone.
     */
    @Test
    fun `the accounts card's policy line names the reader's own server too`() {
        assertEquals(
            "Governed by OpenAI’s or Anthropic’s privacy policy, or by whoever operates your own server.",
            AskAICopy.governedAccounts.text,
        )
        assertEquals("ChatGPT, OpenAI, Anthropic or your own server", AskAICopy.ACCOUNTS_SUB)
        assertTrue("a key is still said to be billed", AskAICopy.ACCOUNTS_FACT_COST.contains("billed to your API key"))
    }

    /**
     * Finding 15: "your AI server" inside a sentence is in lower case,
     * wherever the app says it — the bands, the sheet's caption, the picker's
     * chip, the account's switch and the consent. Swift capitalised it in
     * several.
     */
    @Test
    fun `a reader's own server is named in sentence case inside a sentence`() {
        val server = ProviderKind.OPENAI_COMPATIBLE
        val sentences = listOf(
            AskAICopy.bandProvider(server), AskAICopy.bandKey(server), AskAICopy.captionKey(server), AskAICopy.pickerChipProvider(server),
            AskAICopy.accountSwitch(server), AskAICopy.keyConsent(server, "phone"), AskDisclosure.caption(AskAnswerer.OPENAI_COMPATIBLE).heading,
        )
        assertEquals(
            listOf(
                "Sent to your AI server when you ask with it", "Sent to your AI server when you ask with it", "Sent to your AI server",
                "Sent to your AI server", "Use your AI server in Ask AI",
                "When you ask with this server, your question and the book up to your place are sent to your AI server. " +
                    "If you ask across a series, passages from the earlier books on this phone are sent too.",
                "Sent to your AI server",
            ),
            sentences,
        )
        for (sentence in sentences + AskAICopy.disclosures("phone")) assertFalse(sentence, sentence.drop(1).contains("Your AI server"))
        // Named by its address, once one is known.
        assertEquals("Sent to 192.168.1.20:11434", AskDisclosure.caption(AskAnswerer.OPENAI_COMPATIBLE, serverHost = "192.168.1.20:11434").heading)
        assertEquals("Sent to 192.168.1.20:11434 when you ask with it", AskDisclosure.server("192.168.1.20:11434").heading)
        // The address field's example is a computer on the network, never this phone's localhost.
        assertFalse(AskAICopy.SERVER_ADDRESS_PLACEHOLDER.contains("localhost"))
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

    /**
     * Highlight-to-Ask (PR #27): the field and the strip in the iPhone's
     * words, and the bubble as TalkBack hears it in Android's — "selected",
     * as the strip says, since Highlight is the selection menu's other
     * button. None of them says anything the rules forbid.
     */
    @Test
    fun `the Highlight-to-Ask sentences are the iPhone's, and held to the rules`() {
        assertEquals("Ask about this selection…", AskAICopy.SHEET_FIELD_HIGHLIGHTED)
        assertEquals("Remove selected text", AskAICopy.SHEET_CLEAR_HIGHLIGHT)
        assertEquals("You asked: Why?", AskAICopy.sheetYouAsked("Why?", about = null))
        assertEquals("Selected text: She did not.\nYou asked: Why?", AskAICopy.sheetYouAsked("Why?", about = "She did not."))
        assertEquals("Selected text: She did not.", AskAICopy.sheetSelectedText("She did not."))
        for (sentence in listOf(AskAICopy.SHEET_FIELD_HIGHLIGHTED, AskAICopy.SHEET_CLEAR_HIGHLIGHT, AskAICopy.sheetSelectedText(""))) {
            assertTrue(sentence, words(sentence).none { it in forbidden })
        }
    }
}
