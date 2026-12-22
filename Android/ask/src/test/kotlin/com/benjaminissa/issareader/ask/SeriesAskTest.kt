package com.benjaminissa.issareader.ask

import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test
import java.io.File

/**
 * Series Ask retrieval, spoiler guard, and paratext enforcement. Swift's
 * `SeriesAskTests` (1.11.0, PR #23), every test, over the same invented
 * books.
 *
 * Where Swift asks with its Apple's-servers profile, which Android has none
 * of, these ask with Gemini Nano's.
 */
class SeriesAskTest {
    private data class Series(val book1: BookSource, val book2: BookSource)

    private val filler =
        "The northern sea carried cold spray across the timber deck while the lanterns swung in the wind. ".repeat(35)

    /**
     * Book 1 has four story chapters and, at the back, a preview of Book 2
     * that names the villain of Book 2's unread second chapter and gives its
     * twist away. Book 2 starts after the crossing: its first chapter never
     * mentions Torin, and its second — past the boundary — introduces Lord
     * Varek and Mirella.
     */
    private fun makeSeriesBooks(dir: File): Series {
        val book1File = File(dir, "book1.epub")
        val book2File = File(dir, "book2.epub")
        TestEpub.write(
            book1File,
            title = "The Iron Crown",
            authors = listOf("Elena Vance"),
            chapters = listOf(
                TestEpub.Chapter("cover.xhtml", "Cover", "The Iron Crown"),
                TestEpub.Chapter(
                    "ch1.xhtml", "Chapter 1: The Harbor",
                    "Kestrel sailed out of Oakhaven at dawn beside her mentor Torin. Torin had been " +
                        "the captain of the Iron Watch for twenty years before retiring to teach Kestrel " +
                        "how to read the stars and navigate the northern shoals. Every sailor in Oakhaven " +
                        "knew Torin by his silver compass and scarred left hand. $filler",
                ),
                TestEpub.Chapter(
                    "ch2.xhtml", "Chapter 2: The Storm",
                    "Waves broke over the prow as the fleet rounded the granite headland. $filler",
                ),
                TestEpub.Chapter(
                    "ch3.xhtml", "Chapter 3: The Beacon",
                    "Watchfires flickered along the high ridge above the harbor mouth. $filler",
                ),
                TestEpub.Chapter(
                    "ch4.xhtml", "Chapter 4: The Crossing",
                    "At the end of the winter voyage, Torin gave Kestrel the silver compass and stayed " +
                        "behind to guard the beacon tower at Oakhaven while the fleet escaped through the " +
                        "ice channel toward the southern coast. $filler",
                ),
                TestEpub.Chapter(
                    "preview.xhtml", "Excerpt from The Amber Throne",
                    "Read on for an excerpt from the next book in the series, The Amber Throne, " +
                        "available now! In the shadowed citadel, Lord Varek unlocked the Obsidian Vault " +
                        "and revealed that he had poisoned High Chancellor Mirella three nights earlier. " +
                        "Varek laughed as the crimson banners rose over the capital.",
                ),
            ),
        )
        TestEpub.write(
            book2File,
            title = "The Amber Throne",
            authors = listOf("Elena Vance"),
            chapters = listOf(
                TestEpub.Chapter(
                    "ch1.xhtml", "Chapter 1: Southport",
                    "Kestrel stepped onto the stone quay of Southport under a pale autumn sky. " +
                        "She checked the brass sextant in her coat pocket and asked the harbor master " +
                        "Bramwell where the council scribes met each morning. Bramwell pointed up the " +
                        "hill toward the sunlit terrace.",
                ),
                TestEpub.Chapter(
                    "ch2.xhtml", "Chapter 2: The Obsidian Vault",
                    "Far inside the shadowed citadel, Lord Varek unlocked the Obsidian Vault and " +
                        "confessed to poisoning High Chancellor Mirella before seizing the throne.",
                ),
            ),
        )
        return Series(BookSource("series-book-1", book1File), BookSource("series-book-2", book2File))
    }

    private fun makeScope(
        book1: BookSource,
        book2: BookSource,
        book2Boundary: ReadingBoundary,
        missingNumbers: List<Int> = emptyList(),
    ): AskScope = AskScope(
        current = AskScope.Volume(book2, book2Boundary, bookNumber = 2),
        earlier = listOf(AskScope.Volume.earlier(book1, bookNumber = 1)),
        missingNumbers = missingNumbers,
    )

    private fun inDirectory(block: suspend (File) -> Unit) = runBlocking {
        val dir = AskFixture.temporaryDirectory()
        try {
            block(dir)
        } finally {
            AskFixture.remove(dir)
        }
    }

    /** The heuristic tagger's names, and every "The Broker" as one more. */
    private val taggingTheBroker = NameTagger { text ->
        val broker = Regex("The Broker").findAll(text).map { TaggedName(it.value, it.range.first) }
        (HeuristicNameTagger.personalNames(text) + broker).sortedBy { it.offset }
    }

    /** Runs [block] with [tagger] finding the names, and puts the usual one back after. */
    private fun withTagger(tagger: NameTagger, block: suspend (File) -> Unit) = inDirectory { dir ->
        val usual = NameFinder.tagger
        NameFinder.tagger = tagger
        try {
            block(dir)
        } finally {
            NameFinder.tagger = usual
        }
    }

    private fun found(retrieval: AskRetriever.Retrieval, otherwise: String): AskRetriever.Retrieval.Found {
        if (retrieval !is AskRetriever.Retrieval.Found) fail("$otherwise: $retrieval")
        return retrieval as AskRetriever.Retrieval.Found
    }

    private suspend fun answered(engine: AskEngine, question: String, source: BookSource, boundary: ReadingBoundary): AskAnswer {
        val drained = drain(engine.ask(question, source, boundary))
        assertNull(drained.failure)
        return answer(drained.events) ?: error("no answer to \"$question\"")
    }

    /**
     * T1, T2 and T4: an earlier book is answered from, a character of the
     * open book the reader has not reached is refused, and Book 1's preview
     * at the back stays hidden even with the switch off.
     */
    @Test
    fun spoilerGuaranteesHoldEvenWithToggleOff() = inDirectory { dir ->
        val (book1, book2) = makeSeriesBooks(dir)
        val store = AskIndexStore(dir, paratextFilteringEnabled = false)
        store.prepare(book1)
        store.prepare(book2)

        val boundary = ReadingBoundary(spineIndex = 0, charOffset = 100_000)
        val scope = makeScope(book1, book2, boundary)

        assertEquals(listOf("torin"), store.unmetWords(listOf("torin"), book2.bookUuid, boundary))
        assertTrue(store.unmetWords(listOf("torin"), scope).isEmpty())

        assertEquals(setOf("varek", "mirella"), store.unmetWords(listOf("varek", "mirella"), scope).toSet())

        val retriever = SeriesRetriever(store, scope)
        val preview = retriever.retrieveWithSemantic("Who is Varek?", limit = 10).retrieval
        if (preview is AskRetriever.Retrieval.NotYet) {
            assertTrue("varek" in preview.unmet)
        } else {
            fail("Varek, from Book 1's preview, should be withheld: $preview")
        }

        val torin = found(retriever.retrieveWithSemantic("Who is Torin?", limit = 10).retrieval, "Torin should be found in Book 1")
        assertTrue(torin.ranked.isNotEmpty())
        assertTrue(torin.ranked.any { it.passage.bookUuid == book1.bookUuid && it.passage.text.contains("Torin") })
        assertFalse(torin.ranked.any { it.passage.text.contains("Varek") })
    }

    /** An earlier volume fails closed on direct store reads when its paratext classification is missing. */
    @Test
    fun unclassifiedEarlierVolumeFailsClosed() = inDirectory { dir ->
        val (book1, book2) = makeSeriesBooks(dir)
        val store1 = AskIndexStore(dir, paratextFilteringEnabled = false)
        store1.prepare(book1)
        store1.prepare(book2)

        // Book 1's stored classification is taken away, as a missing or
        // stale one on disk.
        AskIndexStore.openDatabase(AskIndexStore.indexUrl(dir, book1.bookUuid)).let { database ->
            database.write { db -> db.execute("DELETE FROM meta WHERE key = 'frontMatterSpines'") }
            database.close()
        }

        val store2 = AskIndexStore(dir, paratextFilteringEnabled = false)
        val boundary = ReadingBoundary(spineIndex = 0, charOffset = 100_000)
        val scope = makeScope(book1, book2, boundary)

        assertFalse(store2.isParatextClassified(book1.bookUuid))
        assertEquals(listOf("torin"), store2.unmetWords(listOf("torin"), scope))
        assertFalse("Torin" in store2.topNames(scope, limit = 20))
    }

    /**
     * The answer parser recognises "(Book 1, Section 3)" in a Sources footer,
     * without leaving it in the prose or citing the book and section numbers.
     */
    @Test
    fun answerParserStripsBookSectionCitations() {
        val parsed = AskAnswerParser.parse(
            "Torin taught Kestrel to navigate the shoals and gave her his compass.\nSources: 1 (Book 1, Section 2), 2 (Book 1, Section 5)",
        )
        assertEquals("Torin taught Kestrel to navigate the shoals and gave her his compass.", parsed.text)
        assertEquals(listOf(1, 2), parsed.citations)

        val plural = AskAnswerParser.parse("Torin sailed out at dawn.\nSources: 3 (Books 1, Section 4)")
        assertEquals("Torin sailed out at dawn.", plural.text)
        assertEquals(listOf(3), plural.citations)
    }

    /**
     * The engine, in a series, answers about a character of Book 1, scrubs
     * both books' titles, labels the excerpts, and vets a spoiler from the
     * unread part of Book 2.
     */
    @Test
    fun engineEndToEndAndVetting() = inDirectory { dir ->
        val (book1, book2) = makeSeriesBooks(dir)
        val store = AskIndexStore(dir, paratextFilteringEnabled = false)
        val boundary = ReadingBoundary(spineIndex = 0, charOffset = 100_000)
        val scope = makeScope(book1, book2, boundary)

        val model = ScriptedAnswerModel(
            turns = listOf(
                ScriptedAnswerModel.Turn.answer(
                    "Torin was Kestrel's mentor and former captain of the Iron Watch at Oakhaven.\nSources: 1 (Book 1, Section 2)",
                ),
                ScriptedAnswerModel.Turn.answer("Torin warned her about Varek seizing the throne.\nSources: 1"),
            ),
            contextSize = 200_000,
            runsItsOwnToolLoop = true,
        )
        val profile = AskProfile(
            name = "test-series",
            instructions = AskPromptBuilder.openAiInstructions,
            usesSearchTool = true,
            excerptLimit = 10,
            recencyPassages = 2,
            passageCeiling = 4_000,
            responseTokens = 250,
            scrubsBookIdentity = true,
            promptStyle = AskPromptBuilder.PromptStyle.SANDWICH,
            reminder = AskPromptBuilder.openAiReminder,
        )
        val engine = AskEngine.forQuestion(model, store, scope, profile = profile)

        val first = answered(engine, "Who is Torin?", book2, boundary)
        assertFalse(first.notYetRevealed)
        assertTrue(first.text.contains("Torin"))
        assertFalse(first.text.contains("Book 1"))
        assertEquals(book1.bookUuid, first.sources.firstOrNull()?.passage?.bookUuid)

        val received = model.received.first()
        assertTrue(received.prompt.contains("book='1'"))
        assertTrue(received.prompt.contains("partway through Book 2"))
        assertTrue(received.prompt.contains(AskPromptBuilder.seriesSearchNote))
        assertFalse(received.prompt.contains("The Iron Crown"))
        assertFalse(received.prompt.contains("The Amber Throne"))
        // Android's own, beside Swift's: the instructions carry the series'
        // paragraph, and the search is described as the series'.
        assertTrue(received.instructions.endsWith(AskPromptBuilder.seriesInstructionsAddendum))
        assertEquals(scope.footer, engine.effectiveScope()?.footer)

        val drained = drain(engine.followUp("Who did he warn her about?"))
        assertNull(drained.failure)
        val second = answer(drained.events) ?: error("no answer to the follow-up")
        assertTrue(second.notYetRevealed)
        assertEquals(AskAnswer.Origin.WITHHELD, second.origin)
        assertEquals(AskAnswerParser.notYetSentinel, second.text)

        // Android's own: this follow-up reached the model as one — it was the
        // answer that was withheld. A follow-up in a series carries the
        // follow-up reminder and then the series' search note, is asked under
        // the series' instructions, and is not told again where the reader is.
        //
        // Three: the withheld answer was asked for once more ([AskAgainTest]),
        // with the same prompt and the note.
        assertEquals(3, model.received.size)
        val followUp = model.received[1]
        assertEquals(withAskAgainNote(followUp.prompt, plain = false), model.received.last().prompt)
        assertTrue(followUp.prompt.contains(AskPromptBuilder.followUpReminder + " " + AskPromptBuilder.seriesSearchNote))
        assertFalse(followUp.prompt.contains("partway through Book 2"))
        assertTrue(followUp.instructions.endsWith(AskPromptBuilder.seriesInstructionsAddendum))
    }

    /**
     * Varek and Mirella are in Book 2's unread chapter, and in the preview of
     * it at the back of Book 1. Torin is only in Book 1. Swift's is in
     * `AskAgainTests`.
     */
    @Test
    fun aSeriesQuestionsSecondAnswerIsHeldToEveryBookTheReaderHasRead() = inDirectory { dir ->
        val (book1, book2) = makeSeriesBooks(dir)
        val store = AskIndexStore(dir, paratextFilteringEnabled = false)
        val boundary = ReadingBoundary(spineIndex = 0, charOffset = 100_000)
        val scope = makeScope(book1, book2, boundary)

        for ((second, isAnswered) in listOf(
            "Torin was the captain of the Iron Watch, and taught Kestrel to read the stars.\nSources: 1" to true,
            "Torin was a captain, and is avenged when Mirella is found.\nSources: 1" to false,
        )) {
            val model = ScriptedAnswerModel(
                turns = listOf(
                    ScriptedAnswerModel.Turn.answer("Torin warned Kestrel about Varek.\nSources: 1"),
                    ScriptedAnswerModel.Turn.answer(second),
                    ScriptedAnswerModel.Turn.answer("Torin had a silver compass.\nSources: 1"),
                ),
                contextSize = 200_000,
                runsItsOwnToolLoop = true,
            )
            val engine = AskEngine.forQuestion(
                model, store, scope, profile = AskProfile.provider(ProviderKind.OPENAI, AskProfile.ContextShape.PASSAGES),
            )
            val answer = answered(engine, "Who is Torin?", book2, boundary)
            assertEquals(second, !isAnswered, answer.notYetRevealed)
            assertEquals(second, !isAnswered, answer.sources.isEmpty())
            val calls = model.received
            assertEquals(second, 2, calls.size)
            assertEquals(second, withAskAgainNote(calls[0].prompt, plain = false), calls[1].prompt)
        }
    }

    /** A recap that names someone, by keyword, searches for them instead of returning the last pages read. */
    @Test
    fun namedRecapSearchesCharacterInSeriesMode() = inDirectory { dir ->
        val (book1, book2) = makeSeriesBooks(dir)
        val store = AskIndexStore(dir, paratextFilteringEnabled = false)
        store.prepare(book1)
        store.prepare(book2)
        val boundary = ReadingBoundary(spineIndex = 0, charOffset = 100_000)
        val scope = makeScope(book1, book2, boundary)

        val retrieval = SeriesRetriever(store, scope).retrieveWithSemantic("What has happened to Torin so far?", limit = 10).retrieval
        val ranked = found(retrieval, "a recap that names Torin should return his passages from Book 1").ranked
        assertTrue(ranked.any { it.passage.bookUuid == book1.bookUuid && it.passage.text.contains("Torin") })
    }

    /** `asksAboutPreviousBook` matches whole tokens, and ignores substrings and questions about something in particular. */
    @Test
    fun asksAboutPreviousBookWholeTokensOnly() {
        for (question in listOf(
            "How did the previous book end?",
            "What happened at the end of the last book?",
            "What happened in the last book?",
            "Give me a recap of the last book",
            "Remind me how the previous book ended",
            "Quick summary of the previous book",
            "Briefly summarize the previous book",
            "Recap the last book quickly",
        )) {
            assertTrue(question, SeriesRetriever.asksAboutPreviousBook(question))
        }
        for (question in listOf(
            "Who was her friend in the previous book?",
            "Who did they defend in the last book?",
            "What happened to the ring in the last book?",
            "What happened to the sword in the previous book?",
        )) {
            assertFalse(question, SeriesRetriever.asksAboutPreviousBook(question))
        }
    }

    /**
     * "How did book 4 wrap up?": the book before this one by its number, as
     * a whole number, across any space a question can hold. The pattern is
     * spelled without `(?U)`, which Android's engine rejects; on a phone it
     * is run by the app's `SeriesPatternTest`.
     */
    @Test
    fun asksAboutPreviousBookByItsNumber() {
        for (question in listOf("How did book 4 end?", "How did Book 4 wrap up?", "How did book 4 end?", "Recap book  4")) {
            assertTrue(question, SeriesRetriever.asksAboutPreviousBook(question, previousNumber = 4))
        }
        for (question in listOf("How did book 45 end?", "How did book 3 end?")) {
            assertFalse(question, SeriesRetriever.asksAboutPreviousBook(question, previousNumber = 4))
        }
    }

    /** `Passage.isCovered` tells apart the same spine and offsets in two books. */
    @Test
    fun passageCoverageDoesNotCollideAcrossBooks() {
        val b1 = Passage(spineIndex = 2, ordinal = 0, start = 0, end = 120, words = 20, text = "Book 1", bookUuid = "book-1")
        val b2 = Passage(spineIndex = 2, ordinal = 0, start = 0, end = 120, words = 20, text = "Book 2", bookUuid = "book-2")
        assertTrue(b1.isCovered(listOf(b1)))
        assertFalse(b2.isCovered(listOf(b1)))
    }

    /** The search tool searches the earlier books, labels its excerpts by book, and keeps to Book 2's boundary. */
    @Test
    fun searchToolCoversSeriesSafely() = inDirectory { dir ->
        val (book1, book2) = makeSeriesBooks(dir)
        val store = AskIndexStore(dir, paratextFilteringEnabled = false)
        store.prepare(book1)
        store.prepare(book2)

        val boundary = ReadingBoundary(spineIndex = 0, charOffset = 100_000)
        val scope = makeScope(book1, book2, boundary)

        val tool = BookSearchTool(
            store, book2.bookUuid, boundary,
            callLimit = 4, passageLimit = 4, tokenCap = 1_000, scope = AskScopeBox(scope),
        )
        tool.beginGeneration(numberingFrom = 5)

        val foundTorin = tool.call("Torin silver compass")
        assertTrue(foundTorin, foundTorin.contains("[5] (Book 1, Section"))
        assertTrue(foundTorin.contains("Torin"))

        assertEquals(BookSearchTool.NO_MATCHES, tool.call("Varek Obsidian Vault"))

        // A character in both books ("Kestrel"): with no floor kept for the
        // open book, the tool takes Book 2 turn about with Book 1 rather
        // than starve it.
        val bothBooks = tool.call("Kestrel")
        assertTrue(bothBooks, bothBooks.contains("Book 2, Section"))
        assertTrue(bothBooks, bothBooks.contains("Book 1, Section"))

        // Android's own, beside Swift's: the description a provider is sent
        // says the search is the series'.
        assertTrue(tool.toolDescription.startsWith("Search the earlier books the reader has finished"))
        assertTrue(tool.toolDescription.endsWith("You may search at most 4 times."))
    }

    /** With the book before this one missing, "Recap the previous book" is not answered from another book. */
    @Test
    fun missingPreviousBookReturnsNotYet() = inDirectory { dir ->
        val (book1, book3) = makeSeriesBooks(dir)
        val store = AskIndexStore(dir, paratextFilteringEnabled = false)
        store.prepare(book1)
        store.prepare(book3)

        val boundary = ReadingBoundary(spineIndex = 0, charOffset = 100_000)
        val scope = AskScope(
            current = AskScope.Volume(book3, boundary, bookNumber = 3),
            earlier = listOf(AskScope.Volume.earlier(book1, bookNumber = 1)),
            missingNumbers = listOf(2),
        )
        val retrieval = SeriesRetriever(store, scope).retrieveWithSemantic("Recap the previous book", limit = 10).retrieval
        // Book 2 is missing, so neither Book 3 nor Book 1 is recapped as it.
        assertTrue("$retrieval", retrieval is AskRetriever.Retrieval.NotYet)
    }

    /**
     * The previous book's ending is found though a name like "The Broker"
     * makes "the" a name.
     *
     * [HeuristicNameTagger] never takes a capital after "the" for a person,
     * so the book is indexed here by a tagger that does what the system's
     * does on the iPhone and calls "The Broker" one: the name table then
     * holds it, and the question's "the" is promoted to a name, which is the
     * case the route has to see through.
     */
    @Test
    fun previousBookEndingRouteIgnoresStopWordNames() = withTagger(taggingTheBroker) { dir ->
        val book1File = File(dir, "b1_stopword.epub")
        val book2File = File(dir, "b2_stopword.epub")
        val rain = "Rain fell steadily over the quiet harbor stones as lanterns flickered along the quay. ".repeat(20)
        TestEpub.write(
            book1File,
            title = "Book One",
            authors = listOf("Test Author"),
            chapters = listOf(
                TestEpub.Chapter(
                    "ch1.xhtml", "Chapter 1",
                    "The Broker met Kestrel in the alley. The Broker offered him a deal. $rain",
                ),
                TestEpub.Chapter(
                    "ch2.xhtml", "Chapter 2",
                    "At the finale, Kestrel and Maren parted ways at the northern lighthouse after the crossing succeeded. $rain",
                ),
            ),
        )
        val sunlight =
            "Warm afternoon sunlight slanted across the tiled courtyard where cypress shadows lengthened slowly. ".repeat(20)
        TestEpub.write(
            book2File,
            title = "Book Two",
            authors = listOf("Test Author"),
            chapters = listOf(
                TestEpub.Chapter("ch1.xhtml", "Chapter 1", "Years later, a new courier named Corbin woke in a quiet inn. $sunlight"),
            ),
        )
        val book1 = BookSource("stopword-b1", book1File)
        val book2 = BookSource("stopword-b2", book2File)
        val store = AskIndexStore(dir, paratextFilteringEnabled = false)
        store.prepare(book1)
        store.prepare(book2)

        val boundary = ReadingBoundary(spineIndex = 0, charOffset = 100_000)
        val scope = AskScope(
            current = AskScope.Volume(book2, boundary, bookNumber = 2),
            earlier = listOf(AskScope.Volume.earlier(book1, bookNumber = 1)),
        )
        assertTrue("The Broker" in store.topNames(scope, limit = 20))
        assertTrue("the" in QueryTerms.extract("How did the previous book end?", knownNames = store.topNames(scope, limit = 20)).names)

        val (retrieval, usedSemantic) = SeriesRetriever(store, scope).retrieveWithSemantic("How did the previous book end?", limit = 10)
        assertFalse(usedSemantic)
        val evidence = found(retrieval, "the previous book's ending should be found")
        assertEquals(QuestionKind.Recap, evidence.kind)
        assertTrue(evidence.ranked.any { it.passage.text.contains("northern lighthouse") })
    }

    /**
     * A recap that names a character pins the newest mention inside the
     * bound — one by surname alone included — and none past the reader's
     * place.
     */
    @Test
    fun namedRecapPinsNewestBoundedUpdate() = inDirectory { dir ->
        val book1File = File(dir, "b1_recap.epub")
        val book2File = File(dir, "b2_recap.epub")
        val council =
            "Daniel Whitcombe debated trade routes with the harbor council while Daniel Whitcombe reviewed ledgers. ".repeat(25)
        val snow = "Snow drifted silently across the mountain pass while the watchmen tended their braziers. ".repeat(25)
        TestEpub.write(
            book1File,
            title = "Northern Ledger",
            authors = listOf("Test Author"),
            chapters = listOf(
                TestEpub.Chapter("ch1.xhtml", "Chapter 1", council),
                TestEpub.Chapter("ch2.xhtml", "Chapter 2", council),
                TestEpub.Chapter("ch3.xhtml", "Chapter 3", council),
                TestEpub.Chapter(
                    "ch4.xhtml", "Chapter 4",
                    "$snow Word reached the port that Mr. Whitcombe had fled south to the islands.",
                ),
            ),
        )
        val bells = "Copper bells chimed softly along the southern harbor while dockhands unloaded crates of spices. ".repeat(25)
        TestEpub.write(
            book2File,
            title = "Southern Tide",
            authors = listOf("Test Author"),
            chapters = listOf(
                TestEpub.Chapter("ch1.xhtml", "Chapter 1", "The new season opened quietly at the southern docks. $bells"),
                TestEpub.Chapter(
                    "ch2.xhtml", "Chapter 2",
                    "SECRET UNREAD TWIST: Whitcombe secretly returned in disguise as the Admiral.",
                ),
            ),
        )
        val book1 = BookSource("recap-pin-b1", book1File)
        val book2 = BookSource("recap-pin-b2", book2File)
        val store = AskIndexStore(dir, paratextFilteringEnabled = false)
        store.prepare(book1)
        store.prepare(book2)

        // The reader has finished Chapter 1 of Book 2 (spine 0) and no more:
        // Chapter 2 (spine 1) is unread.
        val boundary = ReadingBoundary(spineIndex = 0, charOffset = 100_000)
        val scope = AskScope(
            current = AskScope.Volume(book2, boundary, bookNumber = 2),
            earlier = listOf(AskScope.Volume.earlier(book1, bookNumber = 1)),
        )
        val retrieval = SeriesRetriever(store, scope)
            .retrieveWithSemantic("Remind me what happened with Daniel Whitcombe?", limit = 4).retrieval
        val ranked = found(retrieval, "a named recap should pin the newest mention").ranked
        assertTrue(ranked.any { it.passage.text.contains("fled south to the islands") })
        assertFalse(ranked.any { it.passage.text.contains("SECRET UNREAD TWIST") })
    }

    /** "Who is X?" in a series pins the earliest introduction, from Book 1. */
    @Test
    fun identityPinsEarliestIntroduction() = inDirectory { dir ->
        val book1File = File(dir, "b1_id.epub")
        val book2File = File(dir, "b2_id.epub")
        val canyon = "Torin marched through the canyon with the vanguard as Torin checked the map. ".repeat(25)
        val siege = "At the siege of Highwall, Torin commanded the eastern gate and Torin held the breach. ".repeat(25)
        TestEpub.write(
            book1File,
            title = "First Watch",
            authors = listOf("Test Author"),
            chapters = listOf(
                TestEpub.Chapter(
                    "ch1.xhtml", "Chapter 1",
                    "Torin was introduced as a retired lighthouse keeper from Oakhaven with a silver compass.",
                ),
                TestEpub.Chapter("ch2.xhtml", "Chapter 2", canyon),
                TestEpub.Chapter("ch3.xhtml", "Chapter 3", canyon),
            ),
        )
        TestEpub.write(
            book2File,
            title = "Second Watch",
            authors = listOf("Test Author"),
            chapters = listOf(
                TestEpub.Chapter("ch1.xhtml", "Chapter 1", siege),
                TestEpub.Chapter("ch2.xhtml", "Chapter 2", siege),
            ),
        )
        val book1 = BookSource("id-pin-b1", book1File)
        val book2 = BookSource("id-pin-b2", book2File)
        val store = AskIndexStore(dir, paratextFilteringEnabled = false)
        store.prepare(book1)
        store.prepare(book2)

        val boundary = ReadingBoundary(spineIndex = 1, charOffset = 100_000)
        val scope = AskScope(
            current = AskScope.Volume(book2, boundary, bookNumber = 2),
            earlier = listOf(AskScope.Volume.earlier(book1, bookNumber = 1)),
        )
        val retrieval = SeriesRetriever(store, scope).retrieveWithSemantic("Who is Torin?", limit = 4).retrieval
        val ranked = found(retrieval, "the earliest introduction, in Book 1, should be pinned").ranked
        assertTrue(ranked.any { it.passage.text.contains("retired lighthouse keeper") })
    }

    /** A scope leaves out the open book itself, a book named twice, and a volume numbered at or after the open one. */
    @Test
    fun scopeInitExcludesInvalidEarlierVolumes() = inDirectory { dir ->
        val (book1, book2) = makeSeriesBooks(dir)
        val boundary = ReadingBoundary(spineIndex = 0, charOffset = 50)
        val scope = AskScope(
            current = AskScope.Volume(book2, boundary, bookNumber = 2),
            earlier = listOf(
                AskScope.Volume.earlier(book2, bookNumber = 1), // the open book's own uuid: refused
                AskScope.Volume.earlier(book1, bookNumber = 2), // at or after the open book's number: refused
                AskScope.Volume.earlier(book1, bookNumber = 1), // kept
                AskScope.Volume.earlier(book1, bookNumber = 1), // named twice: refused
            ),
        )
        assertEquals(1, scope.earlier.size)
        assertEquals(book1.bookUuid, scope.earlier.firstOrNull()?.bookUuid)
    }

    /** One broken earlier book is dropped without failing the question, and is said not to have been searched. */
    @Test
    fun brokenEarlierVolumeDoesNotFailQuestion() = inDirectory { dir ->
        val (book1, book2) = makeSeriesBooks(dir)
        // Book 1 is indexed, its classification taken away, and its index
        // made unwritable, so `prepare` cannot classify it again.
        val seedStore = AskIndexStore(dir, paratextFilteringEnabled = false)
        seedStore.prepare(book1)
        val indexFile = seedStore.indexUrl(book1.bookUuid)
        AskIndexStore.openDatabase(indexFile).let { database ->
            database.write { db -> db.execute("DELETE FROM meta WHERE key = 'frontMatterSpines'") }
            database.close()
        }
        makeUnclassifiable(indexFile)
        try {
            val store = AskIndexStore(dir, paratextFilteringEnabled = false)
            val boundary = ReadingBoundary(spineIndex = 0, charOffset = 100_000)
            val scope = AskScope(
                current = AskScope.Volume(book2, boundary, bookNumber = 2),
                earlier = listOf(AskScope.Volume.earlier(book1, bookNumber = 1)),
            )
            val model = ScriptedAnswerModel(
                turns = listOf(ScriptedAnswerModel.Turn.answer("Bramwell is the harbor master of Southport.\nSources: 1")),
            )
            val engine = AskEngine.forQuestion(model, store, scope, profile = AskProfile.DEVICE)

            val answered = answered(engine, "Who is Bramwell?", book2, boundary)
            assertFalse(answered.notYetRevealed)
            assertTrue(answered.text.contains("Bramwell"))
            val effective = engine.effectiveScope()
            assertNotNull(effective)
            assertFalse(effective!!.isSeries)
            assertEquals(listOf(1), effective.missingNumbers)
            assertTrue(effective.footer.contains("Book 1 wasn't searched."))
            // And the question was asked as one about a single book.
            assertFalse(model.received.first().prompt.contains("Book "))
        } finally {
            indexFile.setWritable(true)
        }
    }

    /**
     * Leaves an index readable and impossible to classify. Read-only, as the
     * Swift suite makes it; and where permissions do not bind — a privileged
     * user — a trigger that refuses the one row a classification is.
     */
    private fun makeUnclassifiable(indexFile: File) {
        indexFile.setWritable(false, false)
        if (!indexFile.canWrite()) return
        indexFile.setWritable(true)
        AskIndexStore.openDatabase(indexFile).let { database ->
            database.write { db ->
                db.execute(
                    "CREATE TRIGGER refuse_classification BEFORE INSERT ON meta WHEN NEW.key = 'frontMatterSpines' " +
                        "BEGIN SELECT RAISE(ABORT, 'this index cannot be classified'); END",
                )
            }
            database.close()
        }
    }

    private fun span(volumeIndex: Int, ordinal: Int, width: Int, vector: FloatArray) = SemanticRetriever.PooledSpan(
        volumeIndex,
        EmbeddedSpan(
            spineIndex = 0, spanOrdinal = ordinal, startOrdinal = ordinal, endOrdinal = ordinal,
            startOffset = ordinal * width, endOffset = ordinal * width + 100, vector = vector,
        ),
    )

    /** The pooled selection keeps the open book its floor while pooling the volumes. */
    @Test
    fun pooledSpansEnforcesCurrentBookFloor() {
        val query = floatArrayOf(1f, 0f, 0f)
        val book1Spans = (0 until 8).map { i -> span(0, i, 100, floatArrayOf(0.99f - i * 0.01f, 0.1f, 0f)) }
        val book2Spans = (0 until 4).map { i -> span(1, i, 100, floatArrayOf(0.5f - i * 0.01f, 0.8f, 0f)) }

        val selected = SemanticRetriever.selectPooledSpans(
            queryVector = query,
            admittedSpans = book1Spans + book2Spans,
            ftsHitsByVolume = emptyList(),
            currentVolumeIndex = 1,
            currentBoundary = ReadingBoundary(spineIndex = 1, charOffset = 0),
            limit = 10,
            currentFloor = 4,
            neighbourRadius = 0,
            recencySpans = 0,
        )
        assertEquals(10, selected.size)
        assertEquals(4, selected.count { it.volumeIndex == 1 })
        assertEquals(6, selected.count { it.volumeIndex == 0 })
    }

    /**
     * Every primary has a priority of its own, in rank order, and the floor
     * holds with neighbours on.
     */
    @Test
    fun pooledSpanPrioritiesNeverCollideOrInvert() {
        val query = floatArrayOf(1f, 0f, 0f)
        // Twelve spans of an earlier book that all outrank the open book's six.
        val earlier = (0 until 12).map { i -> span(0, i * 3, 100, floatArrayOf(0.99f - i * 0.01f, 0.1f, 0f)) }
        val current = (0 until 6).map { i -> span(1, i * 3, 100, floatArrayOf(0.5f - i * 0.01f, 0.8f, 0f)) }

        val selected = SemanticRetriever.selectPooledSpans(
            queryVector = query,
            admittedSpans = earlier + current,
            ftsHitsByVolume = emptyList(),
            currentVolumeIndex = 1,
            currentBoundary = ReadingBoundary(spineIndex = 9, charOffset = 0),
            limit = 10,
            currentFloor = 4,
            neighbourRadius = 0,
            recencySpans = 0,
        )
        // No two spans share a priority: a tie is broken on book order, which
        // would put an earlier book's weaker hit ahead of the open book's.
        val priorities = selected.map { it.priority }
        assertEquals(priorities.size, priorities.toSet().size)

        // The pooled hits and the promoted ones take turn about, each in its
        // own rank order, and a hit that only fills the room left over ranks
        // behind them all.
        val ranked = selected.sortedBy { it.priority }
        assertEquals(listOf(0, 1, 0, 1, 0, 1, 0, 1, 0, 0), ranked.map { it.volumeIndex })
        assertEquals(listOf(0, 3, 6, 9, 12, 15), ranked.filter { it.volumeIndex == 0 }.map { it.span.spanOrdinal })
        assertEquals(listOf(0, 3, 6, 9), ranked.filter { it.volumeIndex == 1 }.map { it.span.spanOrdinal })

        // With neighbours on, an earlier book's hits and their neighbours
        // fill only the room the floor leaves them.
        val dense = (0 until 12).map { i ->
            span(0, i, 100, floatArrayOf(0.99f - kotlin.math.abs(i - 6) * 0.01f, 0.1f, 0f))
        }
        val withNeighbours = SemanticRetriever.selectPooledSpans(
            queryVector = query,
            admittedSpans = dense + current,
            ftsHitsByVolume = emptyList(),
            currentVolumeIndex = 1,
            currentBoundary = ReadingBoundary(spineIndex = 9, charOffset = 0),
            limit = 10,
            currentFloor = 4,
            neighbourRadius = 1,
            recencySpans = 0,
        )
        assertEquals(10, withNeighbours.size)
        assertEquals(4, withNeighbours.count { it.volumeIndex == 1 })
    }

    /** `interleave` takes every list's best before any list's second, up to the limit. */
    @Test
    fun interleaveIsRoundRobin() {
        assertEquals(listOf(1, 10, 20, 2, 21, 3), interleave(listOf(listOf(1, 2, 3), listOf(10), listOf(20, 21))))
        assertEquals(listOf(1, 10, 20, 2), interleave(listOf(listOf(1, 2, 3), listOf(10), listOf(20, 21)), limit = 4))
        assertEquals(listOf(7, 8), interleave(listOf(emptyList(), listOf(7, 8))))
        assertTrue(interleave(emptyList<List<Int>>(), limit = 3).isEmpty())
        assertTrue(interleave(listOf(listOf(1, 2)), limit = 0).isEmpty())
    }

    /** A finished book's story ends at its closing apparatus, which stays searchable. */
    @Test
    fun storyEndStopsAtClosingApparatus() = inDirectory { dir ->
        val hrefs = (0 until 8).map { "s$it.xhtml" }
        val weights = List(8) { 10_000.0 }
        fun storyEnd(titles: Map<Int, String>, back: Set<Int> = emptySet(), openingText: Map<Int, String> = emptyMap()): Int =
            FrontMatterClassifier.storyEnd(
                spineHrefs = hrefs,
                navigation = titles.toSortedMap().map { (spine, title) -> FrontMatterClassifier.NavEntry(title, hrefs[spine]) },
                spineWeights = weights,
                back = back,
                openingText = openingText,
            )
        val chapters = mapOf(0 to "Chapter 1", 1 to "Chapter 2", 2 to "Chapter 3", 3 to "Chapter 4", 4 to "Chapter 5")

        // An appendix is never hidden from search, and is never the ending.
        assertEquals(6, storyEnd(chapters + mapOf(5 to "Epilogue", 6 to "Appendix A: The Great Houses", 7 to "Notes")))
        // Nor is an afterword nobody corroborated, or a reference section.
        assertEquals(6, storyEnd(chapters + mapOf(5 to "Chapter 6", 6 to "Afterword", 7 to "Chapter 1")))
        assertEquals(7, storyEnd(chapters + mapOf(5 to "Chapter 6", 6 to "Chapter 7", 7 to "Terminology")))
        // Classified back matter ends the story wherever it starts.
        assertEquals(6, storyEnd(chapters + mapOf(5 to "Chapter 6", 6 to "Chapter 7", 7 to "Chapter 8"), back = setOf(6, 7)))
        // A closing section the contents does not list is known by its
        // heading, but a paragraph of prose that opens on the same word is
        // story.
        assertEquals(6, storyEnd(chapters, openingText = mapOf(6 to "GLOSSARY\nAldric: a river town.")))
        assertEquals(
            8,
            storyEnd(
                chapters + mapOf(5 to "Chapter 6", 6 to "Chapter 7", 7 to "Chapter 8"),
                openingText = mapOf(6 to "Notes\nThe clerk kept them in a ledger."),
            ),
        )
        assertEquals(
            8,
            storyEnd(
                chapters,
                openingText = mapOf(
                    6 to "Notes were pinned to every door along the quay that morning, and nobody in the harbour could say who had written them.",
                ),
            ),
        )
        // The first half of the book is never the closing apparatus.
        assertEquals(8, storyEnd(mapOf(0 to "Acknowledgments", 1 to "Chapter 1", 2 to "Chapter 2", 3 to "Chapter 3")))
        // A story that runs to the last spine.
        assertEquals(8, storyEnd(chapters + mapOf(5 to "Chapter 6", 6 to "Chapter 7", 7 to "Epilogue")))

        // And the recap of such a book is its last chapter, not its appendix.
        val marsh = "Grey rain crossed the salt marsh while the ferry bell rang twice. ".repeat(30)
        val file = File(dir, "ending.epub")
        TestEpub.write(
            file,
            title = "The Salt Road",
            authors = listOf("Test Author"),
            chapters = listOf(
                TestEpub.Chapter("ch1.xhtml", "Chapter 1", "Maren left the marsh at dawn. $marsh"),
                TestEpub.Chapter("ch2.xhtml", "Chapter 2", "Maren crossed the causeway. $marsh"),
                TestEpub.Chapter("ch3.xhtml", "Chapter 3", "At the last, Maren lit the beacon on the sea wall. $marsh"),
                TestEpub.Chapter("app.xhtml", "Appendix: The Tide Tables", "Spring tides fall on the ninth day. $marsh"),
            ),
        )
        val book = BookSource("ending-b1", file)
        val store = AskIndexStore(dir)
        store.prepare(book)
        val ending = store.lastStoryRecapPassages(book.bookUuid, book.epubPackage, limit = 60, paratext = ParatextPolicy.FORCED)
        assertTrue(ending.any { it.passage.text.contains("lit the beacon") })
        assertFalse(ending.any { it.passage.text.contains("Spring tides") })
        val searchable = store.unmetWords(listOf("tides"), book.bookUuid, ReadingBoundary.END_OF_BOOK, ParatextPolicy.FORCED)
        assertTrue(searchable.isEmpty())
    }

    /** The scope's footer says which books were searched, one or several or with one missing, and which were not. */
    @Test
    fun scopeFooterFormatting() = inDirectory { dir ->
        val (book1, book2) = makeSeriesBooks(dir)
        val boundary = ReadingBoundary(spineIndex = 0, charOffset = 50)

        val single = AskScope(current = AskScope.Volume(book2, boundary))
        assertEquals(boundary.footer, single.footer)

        val stub1 = BookSource("footer-b1", book1.file, book1.epubPackage)
        val stub2 = BookSource("footer-b2", book1.file, book1.epubPackage)
        val stub3 = BookSource("footer-b3", book1.file, book1.epubPackage)

        val contiguous = AskScope(
            current = AskScope.Volume(book2, boundary, bookNumber = 4),
            earlier = listOf(
                AskScope.Volume.earlier(stub1, bookNumber = 1),
                AskScope.Volume.earlier(stub2, bookNumber = 2),
                AskScope.Volume.earlier(stub3, bookNumber = 3),
            ),
        )
        assertTrue(contiguous.footer, contiguous.footer.contains("Searched Books 1–3 and this book up to this point."))
        assertFalse(contiguous.footer.contains("wasn't searched"))

        val gapped = AskScope(
            current = AskScope.Volume(book2, boundary, bookNumber = 4),
            earlier = listOf(
                AskScope.Volume.earlier(stub1, bookNumber = 1),
                AskScope.Volume.earlier(stub3, bookNumber = 3),
            ),
            missingNumbers = listOf(2),
        )
        assertTrue(gapped.footer, gapped.footer.contains("Searched Books 1, 3 and this book up to this point."))
        assertTrue(gapped.footer.contains("Book 2 wasn't searched."))

        // Android's own, beside Swift's: the sentences whole, since a reader
        // is shown the first three and a model the last two.
        val warning = "The AI model can hallucinate or generate incorrect answers."
        assertEquals("Searched Books 1\u20133 and this book up to this point. $warning", contiguous.footer)
        assertEquals("Searched Books 1, 3 and this book up to this point. Book 2 wasn't searched. $warning", gapped.footer)
        val alone = AskScope(current = AskScope.Volume(book2, boundary, bookNumber = 3), missingNumbers = listOf(2, 1, 2))
        assertEquals("Searched this book up to this point. Books 1\u20132 weren't searched. $warning", alone.footer)
        assertEquals(
            "The reader is partway through Book 3 now and has finished Books 1\u20132. " +
                "\"Now\" and \"so far\" mean their latest place in Book 3.",
            AskPromptBuilder.seriesContextLine(currentNumber = 3, earlierNumbers = listOf(1, 2)),
        )
        assertEquals(
            "The reader is partway through Book 4 now and has finished Books 1, 3. Book 2 wasn't searched. " +
                "\"Now\" and \"so far\" mean their latest place in Book 4.",
            AskPromptBuilder.seriesContextLine(currentNumber = 4, earlierNumbers = listOf(1, 3), missingNumbers = listOf(2)),
        )
    }

    /**
     * With no series in the scope, the engine and the prompt builder ask
     * byte for byte what they always did. On Gemini Nano's profile, and on a
     * provider's, which scrubs the book's name through the same factory.
     */
    @Test
    fun singleBookPromptStaysIdentical() = inDirectory { dir ->
        val (_, book2) = makeSeriesBooks(dir)
        val store = AskIndexStore(dir)
        val boundary = ReadingBoundary(spineIndex = 0, charOffset = 100_000)

        for (profile in listOf(AskProfile.DEVICE, AskProfile.provider(ProviderKind.OPENAI))) {
            val modelSingle = ScriptedAnswerModel(turns = listOf(ScriptedAnswerModel.Turn.answer("Bramwell is the harbor master.\nSources: 1")))
            val modelScope = ScriptedAnswerModel(turns = listOf(ScriptedAnswerModel.Turn.answer("Bramwell is the harbor master.\nSources: 1")))

            val engineSingle = AskEngine.forQuestion(
                modelSingle, store, book2.bookUuid, boundary, profile = profile, epubPackage = book2.epubPackage,
            )
            val engineScope = AskEngine.forQuestion(
                modelScope, store, AskScope(current = AskScope.Volume(book2, boundary)), profile = profile,
            )

            drain(engineSingle.ask("Who is Bramwell?", book2, boundary))
            drain(engineScope.ask("Who is Bramwell?", book2, boundary))

            val single = modelSingle.received.first()
            val scoped = modelScope.received.first()
            assertEquals(profile.name, single.prompt, scoped.prompt)
            assertEquals(profile.name, single.instructions, scoped.instructions)
            assertFalse(profile.name, single.prompt.contains("Book "))
            assertNull(engineSingle.effectiveScope())
        }

        // Each of the three prompt styles writes one book's excerpt as it
        // always has, with no book on it.
        val sample = Passage(spineIndex = 2, ordinal = 0, start = 0, end = 11, words = 2, text = "Hello world")
        assertEquals("[1] (Section 3) Hello world", AskPromptBuilder.excerpt(1, sample, sample.text, AskPromptBuilder.PromptStyle.PLAIN))
        assertTrue(
            AskPromptBuilder.excerpt(1, sample, sample.text, AskPromptBuilder.PromptStyle.TAGGED).contains("<source>Section 3</source>"),
        )
        assertEquals(
            "<doc id='1' section='3'>\nHello world\n</doc>",
            AskPromptBuilder.excerpt(1, sample, sample.text, AskPromptBuilder.PromptStyle.SANDWICH),
        )
    }

    /**
     * A follow-up's contextual query puts the earlier question's subject
     * first, its hits are taken turn about with the raw ones, and a series
     * keeps its nudge to search.
     */
    @Test
    fun seriesFollowUpAnchorsInterleaveAndKeepSearchNote() = inDirectory { dir ->
        // 1. The earlier question's words come before the names of its
        //    answer, whichever sorts first.
        val query = AskFollowUp.contextualQuery(
            "How did she escape?",
            AskFollowUp.Exchange(
                question = "Was Maren a traitor?",
                answer = "No. Aldric explained that Corbin framed Maren while Bramwell watched.",
            ),
        )
        val maren = query.indexOf("maren")
        val aldric = query.indexOf("aldric")
        assertTrue(query, maren >= 0 && aldric >= 0)
        assertTrue(query, maren < aldric)

        // 2. Taken turn about, the raw question's hits survive a tight cap.
        fun hits(spine: Int, label: String) = (0 until 4).map { i ->
            PassageRanker.Ranked(
                RetrievedPassage(
                    Passage(
                        spineIndex = spine, ordinal = i, start = i * 100, end = (i + 1) * 100, words = 10,
                        text = "$label $i", bookUuid = "b1",
                    ),
                    bm25 = -(10 - i).toDouble(), isTruncated = false,
                ),
                priority = i,
            )
        }
        val merged = AskFollowUp.mergingRanked(primary = hits(0, "ctx"), secondary = hits(1, "raw"), interleaving = true)
        val top4 = PassageRanker.best(merged, 4)
        assertEquals(2, top4.count { it.passage.text.startsWith("raw") })
        assertEquals(2, top4.count { it.passage.text.startsWith("ctx") })

        // 3. A follow-up in a series keeps the search note while the series'
        //    search is offered.
        val (book1, book2) = makeSeriesBooks(dir)
        val store = AskIndexStore(dir)
        val boundary = ReadingBoundary(spineIndex = 0, charOffset = 100_000)
        val scope = AskScope(
            current = AskScope.Volume(book2, boundary, bookNumber = 2),
            earlier = listOf(AskScope.Volume.earlier(book1, bookNumber = 1)),
        )
        val model = ScriptedAnswerModel(
            turns = listOf(
                ScriptedAnswerModel.Turn.answer("Aldric is the harbour clerk.\nSources: 1"),
                ScriptedAnswerModel.Turn.answer("Aldric warned them about the storm.\nSources: 1"),
            ),
            runsItsOwnToolLoop = true,
        )
        val engine = AskEngine.forQuestion(model, store, scope, profile = AskProfile.provider(ProviderKind.OPENAI))
        drain(engine.ask("Who is Aldric?", book2, boundary))
        drain(engine.followUp("What did he warn them about?"))

        val followUpPrompt = model.received.lastOrNull()?.prompt
        assertNotNull(followUpPrompt)
        assertTrue(followUpPrompt!!.contains(AskPromptBuilder.seriesSearchNote))
    }
}
