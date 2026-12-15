package com.benjaminissa.issareader.ask

import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.runBlocking
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * Swift's `AskHighlightTests` (PR #27, Highlight-to-Ask), and one test of
 * Android's own for each confirmed finding of the 11 Dec review the port does
 * not copy — each would fail on the Swift behaviour.
 *
 * Swift's two Apple's-servers tests are re-expressed on a provider's engine:
 * Android has no restated history, so what they hold — the first turn's
 * highlight stays in the conversation and the second turn's prompt carries
 * none — is asked of the provider's thread.
 */
class AskHighlightTest {
    private fun prepared(block: suspend CoroutineScope.(Prepared) -> Unit): Unit = runBlocking(Dispatchers.Default) {
        val prepared = AskFixture.preparedStore()
        try {
            block(prepared)
        } finally {
            AskFixture.remove(prepared.directory)
        }
    }

    /** [phrase] where Alice prints it, in chapter [spine]: the highlight a reader would make of it. */
    private fun highlight(phrase: String, spine: Int = AskFixture.Spine.chapterI): AskHighlight {
        val at = AskFixture.text(spine).indexOf(phrase)
        check(at >= 0) { "\"$phrase\" is not in spine $spine" }
        return AskHighlight(phrase, spine, at + phrase.length)
    }

    /** A provider's model: a 200,000-token window, its own tool loop, a conversation. */
    private fun providerModel(vararg turns: ScriptedAnswerModel.Turn) =
        ScriptedAnswerModel(turns = turns.toList(), contextSize = 200_000, runsItsOwnToolLoop = true)

    private fun providerEngine(
        model: ScriptedAnswerModel,
        prepared: Prepared,
        boundary: ReadingBoundary,
        profile: AskProfile = AskProfile.provider(ProviderKind.OPENAI, shape = AskProfile.ContextShape.PASSAGES),
        embedder: EmbeddingModel? = null,
    ) = AskEngine.forQuestion(
        model, prepared.store, prepared.source.bookUuid, boundary, profile = profile,
        epubPackage = prepared.source.epubPackage, embedder = embedder,
    )

    // The boundary

    @Test
    fun `reaching lifts the boundary to a later highlight in the same chapter only`() {
        val base = ReadingBoundary(spineIndex = 2, charOffset = 400, kind = ReadingBoundary.Kind.NARRATED_SENTENCE)
        val laterSame = AskHighlight("rabbit", spineIndex = 2, end = 650)
        val earlierSame = AskHighlight("alice", spineIndex = 2, end = 200)
        val nextChapter = AskHighlight("future", spineIndex = 3, end = 900)

        assertEquals(650, base.reaching(laterSame).charOffset)
        assertEquals(2, base.reaching(laterSame).spineIndex)
        assertEquals(ReadingBoundary.Kind.NARRATED_SENTENCE, base.reaching(laterSame).kind)
        assertEquals(400, base.reaching(earlierSame).charOffset)
        assertEquals(400, base.reaching(nextChapter).charOffset)
        assertEquals(2, base.reaching(nextChapter).spineIndex)
    }

    /** Android's own (finding 7): what a send keeps of a highlight is what is before its boundary. */
    @Test
    fun `a highlight is clamped to the boundary it is sent at`() {
        val boundary = ReadingBoundary(spineIndex = 4, charOffset = 1_000)
        val earlier = AskHighlight("Down, down, down.", spineIndex = 3, end = 9_000)
        assertSame("an earlier chapter is all read", earlier, earlier.clamped(boundary))
        assertNull("a later chapter is none of it read", AskHighlight("She ran", spineIndex = 5, end = 10).clamped(boundary))
        val inside = AskHighlight("all of it", spineIndex = 4, end = 1_000)
        assertSame(inside, inside.clamped(boundary))

        // Runs on four characters past the boundary: the four go, and the space before them.
        val over = AskHighlight("The Rabbit ran", spineIndex = 4, end = 1_004).clamped(boundary)
        assertEquals(AskHighlight("The Rabbit", spineIndex = 4, end = 1_000), over)
        // Wholly past it, in its own chapter.
        assertNull(AskHighlight("later", spineIndex = 4, end = 1_400).clamped(boundary))
        // Never through a surrogate pair: the emoji goes whole.
        val emoji = "ok 🐇!"
        assertEquals("ok", AskHighlight(emoji, spineIndex = 4, end = 1_002).clamped(boundary)?.text)
    }

    // Window-proportional sizing

    @Test
    fun `fittedHighlight keeps whole sentences, never trims a large window, and bounds CJK on 4K`() {
        val sentences = (1..120).map { "Sentence number $it describes an ordinary detail in the room." }
        val longParagraph = sentences.joinToString(" ")

        // Large windows keep the whole highlight.
        assertEquals(longParagraph, AskPromptBuilder.fittedHighlight(longParagraph, contextSize = 32_768))
        assertEquals(longParagraph, AskPromptBuilder.fittedHighlight(longParagraph, contextSize = 128_000))

        // The 4K window trims at sentence boundaries, within 1,024 tokens.
        val fitted4K = AskPromptBuilder.fittedHighlight(longParagraph, contextSize = 4_096)
        assertNotEquals(longParagraph, fitted4K)
        assertTrue(fitted4K.contains(". … "))
        assertTrue(fitted4K.startsWith("Sentence number 1 "))
        assertTrue(fitted4K.endsWith("Sentence number 120 describes an ordinary detail in the room."))
        assertTrue(AskPromptBuilder.conservativeTokens(fitted4K) <= 1_024)

        // An unspaced CJK block, one sentence to the splitter, also stays within the quarter.
        val longCjk = "物語".repeat(1_200)
        assertEquals(longCjk, AskPromptBuilder.fittedHighlight(longCjk, contextSize = 32_768))
        val fittedCjk = AskPromptBuilder.fittedHighlight(longCjk, contextSize = 4_096)
        assertTrue(fittedCjk.contains(" … "))
        assertTrue(AskPromptBuilder.conservativeTokens(fittedCjk) <= 1_024)
    }

    /**
     * Android's own (finding 4): a first sentence longer than half the budget
     * left Swift's end sized as if the beginning had cost nothing — about
     * 1,520 tokens of a promised 1,024 for the review's case. And the end
     * starts after the first sentence, so its cut half is never sent twice.
     */
    @Test
    fun `fittedHighlight keeps to its budget when the first sentence is longer than half of it`() {
        val first = "Opening" + " word".repeat(398) + " end."
        assertTrue(first.length >= 2_000)
        val rest = (1..40).map { "Later sentence $it" + " pad".repeat(19) + "." }
        val text = (listOf(first) + rest).joinToString(" ")

        val fitted = AskPromptBuilder.fittedHighlight(text, contextSize = 4_096)
        assertTrue("${AskPromptBuilder.conservativeTokens(fitted)} tokens", AskPromptBuilder.conservativeTokens(fitted) <= 1_024)
        assertTrue(fitted.startsWith("Opening word"))
        assertTrue(fitted.endsWith("Later sentence 40" + " pad".repeat(19) + "."))
        // The first sentence's end is not brought back as the highlight's end.
        assertFalse(fitted.substringAfter(" … ").contains("Opening"))

        // A CJK spread: paragraphs the splitter does not end at 。 run together as one piece.
        val paragraph = "彼女は静かな部屋で古い手紙を読み、窓の外の雨を眺めていた。".repeat(12)
        val spread = List(4) { paragraph }.joinToString("\n")
        assertTrue(AskPromptBuilder.conservativeTokens(spread) > 1_024)
        val fittedSpread = AskPromptBuilder.fittedHighlight(spread, contextSize = 4_096)
        assertTrue(fittedSpread.contains(" … "))
        assertTrue("${AskPromptBuilder.conservativeTokens(fittedSpread)} tokens", AskPromptBuilder.conservativeTokens(fittedSpread) <= 1_024)

        // A provider's window counted in its own tokens, as the engine hands it over.
        val claudeWindow = (8_000 / 1.5).toInt()
        val fittedForClaude = AskPromptBuilder.fittedHighlight(text, contextSize = claudeWindow)
        assertTrue(AskPromptBuilder.conservativeTokens(fittedForClaude) <= claudeWindow / 4)
    }

    // Prompt framing and the cacheable prefix

    @Test
    fun `the highlight note sits apart from the question in every style, dialogue and all`() {
        val note = AskPromptBuilder.highlightNote("\"Where is the key?\"")
        for (style in AskPromptBuilder.PromptStyle.entries) {
            val prompt = AskPromptBuilder.frame(
                question = "Why is she asking this?",
                excerpts = "[1] (Section 1) Sample passage.",
                style = style,
                contextNote = note,
            )
            val highlightAt = prompt.indexOf("<highlight>\n\"Where is the key?\"\n</highlight>")
            val questionMarker = if (style == AskPromptBuilder.PromptStyle.TAGGED) {
                "<question>\nWhy is she asking this?\n</question>"
            } else {
                "Question: Why is she asking this?"
            }
            val questionAt = prompt.indexOf(questionMarker)
            assertTrue("$style", highlightAt >= 0 && questionAt >= 0)
            assertTrue("$style", highlightAt < questionAt)
        }
    }

    @Test
    fun `the highlight note leaves everything read's cacheable prefix unchanged`() {
        val passages = listOf(
            Passage(spineIndex = 0, ordinal = 0, start = 0, end = 40, words = 4, text = "Chapter one finished text."),
            Passage(spineIndex = 1, ordinal = 0, start = 0, end = 40, words = 4, text = "Chapter two current text."),
        )
        fun built(note: String?) = AskPromptBuilder.buildEverythingRead(
            question = "Who is this?", passages = passages, ceiling = 10_000, contextSize = 100_000,
            instructions = "Rules.", responseTokens = 1_000, finishedBefore = 1,
            style = AskPromptBuilder.PromptStyle.SANDWICH, contextNote = note, render = AskPromptBuilder.asStored,
        )
        val without = built(null)
        val withHighlight = built(AskPromptBuilder.highlightNote("Alice"))
        assertEquals(without.cacheablePrefix, withHighlight.cacheablePrefix)
        assertNotNull(without.cacheablePrefix)
        assertTrue(withHighlight.prompt.contains("<highlight>\nAlice\n</highlight>"))
        assertFalse(without.prompt.contains("<highlight>"))
    }

    // Book text, read plainly

    @Test
    fun `book text skips the question's kind, kinship, the spoiler probe and the 300-character clamp`() {
        val filler = List(30) { "quiet corridor" }.joinToString(" ")
        val dialogue = "\"Where am I?\" asked Alice's brother. $filler Dinah."
        val terms = QueryTerms.extract(dialogue, knownNames = listOf("Alice", "Dinah"), bookNames = setOf("alice", "dinah"), isBookText = true)
        assertEquals(QuestionKind.General(null), terms.kind)
        assertFalse(terms.isRecap)
        assertTrue(terms.nameCandidates.isEmpty())
        assertTrue(terms.kinshipGroups.isEmpty())
        // A name past the 300th character is still a term, and ahead of the prose.
        assertTrue(terms.terms.contains("dinah"))
        assertTrue(terms.terms.take(4).contains("dinah"))
        assertEquals("not clamped", QueryTerms.collapsed(dialogue), terms.question)
    }

    /**
     * The Android review's finding 18: "the" in "The Queen" is promoted by
     * the book's name table, and was kept out of the names put first but
     * left among the other words, where it took one of the search's slots
     * and matched every passage.
     */
    @Test
    fun `a stop word the name table promoted is not among book text's search words`() {
        val terms = QueryTerms.extract(
            "The Queen turned crimson with fury, and screamed at the croquet ground.",
            knownNames = listOf("The Queen", "Alice"),
            bookNames = setOf("the", "queen", "alice"),
            isBookText = true,
        )
        assertFalse("${terms.terms}", "the" in terms.terms)
        assertEquals("queen", terms.terms.first())
        assertTrue(terms.terms.containsAll(listOf("crimson", "fury", "croquet")))
    }

    // Two searches, one retrieval

    /**
     * Swift's `genericNounQuestionPlusHighlightedName`, made to need the
     * highlight's own search (the review's finding 9: Swift's passed without
     * it). "What does this mean?" finds nothing in Alice; "ORANGE MARMALADE"
     * is printed once, in a chapter the reader has left.
     */
    @Test
    fun `a highlight's own search reaches a passage the question alone does not`() = prepared { prepared ->
        val boundary = AskFixture.endOf(AskFixture.Spine.chapterII)
        val question = "What does this mean?"

        val alone = providerModel(ScriptedAnswerModel.Turn.answer("Should never be called.\nSources: 1"))
        val (aloneEvents, aloneFailure) = drain(providerEngine(alone, prepared, boundary).ask(question, prepared.source, boundary))
        assertNull(aloneFailure)
        assertTrue("the question alone finds nothing", answer(aloneEvents)!!.notYetRevealed)
        assertTrue(alone.received.isEmpty())

        val model = providerModel(ScriptedAnswerModel.Turn.answer("It is the label on a jar she took down from a shelf.\nSources: 1"))
        val marmalade = highlight("ORANGE MARMALADE")
        val (events, failure) = drain(providerEngine(model, prepared, boundary).ask(question, prepared.source, boundary, marmalade))
        assertNull(failure)
        assertFalse(answer(events)!!.notYetRevealed)
        val prompt = model.received.single().prompt
        val note = prompt.indexOf("<highlight>\nORANGE MARMALADE\n</highlight>")
        assertTrue(note >= 0)
        assertTrue("the excerpts carry the passage the highlight is from", prompt.substring(0, note).contains("ORANGE MARMALADE"))
        assertTrue(prompt.contains("Question: What does this mean?"))
    }

    @Test
    fun `a question naming an unread character is still withheld with a highlight`() = prepared { prepared ->
        val boundary = AskFixture.endOf(AskFixture.Spine.chapterI)
        val model = providerModel(ScriptedAnswerModel.Turn.answer("Should never be called.\nSources: 1"))
        val (events, failure) = drain(
            providerEngine(model, prepared, boundary)
                .ask("Does this connect to the Cheshire Cat?", prepared.source, boundary, highlight("White Rabbit")),
        )
        assertNull(failure)
        assertTrue(answer(events)!!.notYetRevealed)
        assertTrue(model.received.isEmpty())
    }

    // A conversation: the highlight is the first turn's

    @Test
    fun `a provider's thread carries the highlight on turn 1 only`() = prepared { prepared ->
        val boundary = AskFixture.endOf(AskFixture.Spine.chapterII)
        val model = providerModel(
            ScriptedAnswerModel.Turn.answer("The White Rabbit is the hurried rabbit Alice followed down the hole.\nSources: 1"),
            ScriptedAnswerModel.Turn.answer("Dinah is Alice's cat.\nSources: 1"),
        )
        val engine = providerEngine(model, prepared, boundary)

        val (events1, failure1) = drain(engine.ask("Who is this?", prepared.source, boundary, highlight("White Rabbit")))
        assertNull(failure1)
        assertFalse(answer(events1)!!.notYetRevealed)
        val (events2, failure2) = drain(engine.followUp("Wait, who is Dinah?"))
        assertNull(failure2)
        assertFalse(answer(events2)!!.notYetRevealed)

        val calls = model.received
        assertEquals(2, calls.size)
        assertTrue(calls[0].prompt.contains("<highlight>\nWhite Rabbit\n</highlight>"))
        assertTrue(calls[0].prompt.contains("Question: Who is this?"))
        assertFalse(calls[1].prompt.contains("<highlight>"))
        assertTrue(calls[1].prompt.contains("Question: Wait, who is Dinah?"))
    }

    /**
     * Swift's `cloudRestatedHighlightThenPivot`, on a provider: the first
     * turn's highlight stays in the conversation the second turn is asked
     * in, ahead of it, and the second turn's own message carries none.
     */
    @Test
    fun `turn 1's highlight stays in the conversation, ahead of turn 2, which carries none`() = prepared { prepared ->
        val boundary = AskFixture.endOf(AskFixture.Spine.chapterII)
        val model = providerModel(
            ScriptedAnswerModel.Turn.answer("The White Rabbit rushed past looking at a pocket-watch [1].\nSources: 1"),
            ScriptedAnswerModel.Turn.answer("Dinah is Alice's cat.\nSources: 1"),
        )
        val thread = AskThread()
        val engine = AskEngine(
            model, prepared.store, profile = AskProfile.provider(ProviderKind.OPENAI, shape = AskProfile.ContextShape.PASSAGES), thread = thread,
        )
        assertFalse(answer(drain(engine.ask("Who is this?", prepared.source, boundary, highlight("White Rabbit"))).events)!!.notYetRevealed)
        assertFalse(answer(drain(engine.followUp("Wait, who is Dinah?")).events)!!.notYetRevealed)

        val userMessages = thread.items!!.map { it.jsonObject }
            .filter { it["role"]?.jsonPrimitive?.content == "user" }
            .map { it["content"]!!.jsonPrimitive.content }
        assertEquals(2, userMessages.size)
        assertTrue(userMessages[0].contains("<highlight>\nWhite Rabbit\n</highlight>"))
        assertTrue(userMessages[0].contains("Question: Who is this?"))
        assertFalse(userMessages[1].contains("<highlight>"))
        assertTrue(userMessages[1].contains("Question: Wait, who is Dinah?"))
    }

    /**
     * Swift's `stopwordOnlyHighlightDoesNotRefuse`, with a highlight that is
     * all stop words (the review's finding 9: Swift's "Oh!" was not, and
     * passed without the fallback it is named for). "Why?" finds nothing
     * either, so only the fallback can answer.
     */
    @Test
    fun `an all-stop-word highlight still brings the passages of the reader's chapter`() = prepared { prepared ->
        val boundary = AskFixture.endOf(AskFixture.Spine.chapterI)
        val model = providerModel(ScriptedAnswerModel.Turn.answer("She is reacting in surprise.\nSources: 1"))
        val (events, failure) = drain(
            providerEngine(model, prepared, boundary).ask("Why?", prepared.source, boundary, highlight("she did not")),
        )
        assertNull(failure)
        assertFalse(answer(events)!!.notYetRevealed)
        val prompt = model.received.single().prompt
        assertTrue(prompt.contains("<highlight>\nshe did not\n</highlight>"))
        assertTrue("the excerpts are the reader's chapter", prompt.contains("section='${AskFixture.Spine.chapterI + 1}'"))
    }

    // Swift's bugs, not copied

    /**
     * Finding 3: a highlight with no match fell back, in Swift, to the
     * passages before the reader's chapter when the chapter had none — a
     * title page and a copyright notice (R-26). Here it is "not yet", and the
     * model is never asked.
     */
    @Test
    fun `a highlight with no match never sends the pages before the reader's chapter`() = runBlocking(Dispatchers.Default) {
        val synthetic = AskFixture.syntheticStore(
            listOf(
                listOf("Wonderland Voyages. By Mira Castell. Copyright 2031 Harbour Press. All rights reserved worldwide."),
                emptyList(),
            ),
        )
        try {
            val boundary = ReadingBoundary(spineIndex = 1, charOffset = 0)
            val model = providerModel(ScriptedAnswerModel.Turn.answer("Should never be called.\nSources: 1"))
            val engine = AskEngine(model, synthetic.store, profile = AskProfile.provider(ProviderKind.OPENAI, shape = AskProfile.ContextShape.PASSAGES))
            val (events, failure) = drain(
                engine.ask("What does this mean?", synthetic.source, boundary, AskHighlight("Storm at Sea", spineIndex = 1, end = 0)),
            )
            assertNull(failure)
            assertTrue(answer(events)!!.notYetRevealed)
            assertTrue("the title page went nowhere", model.received.isEmpty())
        } finally {
            AskFixture.remove(synthetic.directory)
        }
    }

    private fun ranked(spine: Int, start: Int, end: Int, priority: Int, ordinal: Int = start, book: String = "") = PassageRanker.Ranked(
        RetrievedPassage(
            Passage(spineIndex = spine, ordinal = ordinal, start = start, end = end, words = 10, text = "text $spine-$start", bookUuid = book),
            bm25 = -1.0, isTruncated = false,
        ),
        priority,
    )

    /**
     * Finding 2: Swift's merge dropped only identical passages, so a sentence
     * window the question found and the whole passage around it the
     * highlight found both went to the model.
     */
    @Test
    fun `adding leaves out a highlight's excerpt that overlaps one the question found`() {
        val window = ranked(spine = 2, start = 40, end = 90, priority = 0, ordinal = 1)
        val elsewhere = ranked(spine = 2, start = 900, end = 1_000, priority = 1, ordinal = 9)
        val wholePassage = ranked(spine = 2, start = 0, end = 200, priority = 0, ordinal = 1)
        val fresh = ranked(spine = 2, start = 300, end = 400, priority = 1, ordinal = 3)
        val otherBook = ranked(spine = 2, start = 0, end = 200, priority = 2, ordinal = 1, book = "earlier")
        val merged = AskRetriever.adding(
            supplemental = AskRetriever.Retrieval.Found(listOf(wholePassage, fresh, otherBook), QuestionKind.General(null)),
            primary = AskRetriever.Retrieval.Found(
                listOf(window, elsewhere),
                QuestionKind.Identity(Subject(display = "Rabbit", tokens = listOf("rabbit"), isKnownName = true)),
            ),
        ) as AskRetriever.Retrieval.Found
        val ranges = merged.ranked.map { Triple(it.passage.bookUuid, it.passage.start, it.passage.end) }.toSet()
        assertEquals(setOf(Triple("", 40, 90), Triple("", 900, 1_000), Triple("", 300, 400), Triple("earlier", 0, 200)), ranges)
        assertTrue("the question's kind is kept", merged.kind is QuestionKind.Identity)

        // A refusal for an unmet name stands; nothing found is filled; an answer is left alone.
        val refused = AskRetriever.Retrieval.NotYet(listOf("cheshire"))
        assertSame(refused, AskRetriever.adding(AskRetriever.Retrieval.Found(listOf(fresh), QuestionKind.General(null)), refused))
        val filled = AskRetriever.adding(AskRetriever.Retrieval.Found(listOf(fresh), QuestionKind.General(null)), AskRetriever.Retrieval.NotYet(emptyList()))
        assertEquals(AskRetriever.Retrieval.Found(listOf(fresh), QuestionKind.General(null)), filled)
        val empty = AskRetriever.Retrieval.Found(listOf(window), QuestionKind.General(null))
        assertSame(empty, AskRetriever.adding(AskRetriever.Retrieval.NotYet(emptyList()), empty))
    }

    /**
     * Finding 2, through the engine: an identity question finds the sentence
     * that introduces the White Rabbit, the highlight's search finds the
     * paragraph it is in, and the phone's model is shown that text once —
     * beside the highlight itself.
     */
    @Test
    fun `the phone's model is not shown the same text twice when both searches find it`() = prepared { prepared ->
        val boundary = AskFixture.endOf(AskFixture.Spine.chapterII)
        val model = ScriptedAnswerModel(listOf(ScriptedAnswerModel.Turn.answer("A white rabbit with pink eyes.\nSources: 1")))
        val engine = AskEngine.forQuestion(model, prepared.store, prepared.source.bookUuid, boundary)
        val words = "a White Rabbit with pink eyes ran close by her"
        val (events, failure) = drain(engine.ask("Who is the White Rabbit?", prepared.source, boundary, highlight(words)))
        assertNull(failure)
        assertNotNull(answer(events))
        val prompt = model.received.single().prompt
        val count = Regex("pink eyes").findAll(prompt).count()
        assertTrue("$count: once in the highlight, at most once in the excerpts", count in 1..2)
    }

    /**
     * Finding 5: a recap asked with a highlight stays on everything read.
     * Swift took the highlight's semantic spans as the question's and sent
     * the passages prompt `AskProfile` measured as far less accurate.
     */
    @Test
    fun `a recap with a highlight is still asked with everything read`() = prepared { prepared ->
        val boundary = AskFixture.endOf(AskFixture.Spine.chapterII)
        val embedder = ScriptedEmbeddingModel()
        prepared.store.ensureEmbeddings(prepared.source.bookUuid, embedder, upToSpine = boundary.spineIndex)
        val profile = AskProfile.provider(ProviderKind.OPENAI, shape = AskProfile.ContextShape.EVERYTHING_READ, ceiling = 128_000)
            .withSemantic(AskProfile.SemanticOptions.PROVIDER)

        val model = providerModel(ScriptedAnswerModel.Turn.answer("Alice followed the White Rabbit down a hole.\nSources: 1"))
        val queriesBefore = embedder.queries
        val (events, failure) = drain(
            providerEngine(model, prepared, boundary, profile, embedder)
                .ask("What has happened so far?", prepared.source, boundary, highlight("a White Rabbit with pink eyes")),
        )
        assertNull(failure)
        assertNotNull(answer(events))
        assertTrue("the highlight's own search was by meaning", embedder.queries > queriesBefore)
        val received = model.received.single()
        assertNotNull("everything read carries a cache mark; a passages prompt carries none", received.options.cacheablePrefix)
        assertTrue(received.prompt.contains("<highlight>\na White Rabbit with pink eyes\n</highlight>"))
    }

    /**
     * Finding 7: a highlight handed over with a boundary that has not
     * reached it — "Try again" after going back to an earlier chapter — is
     * never sent, and does not lift the boundary.
     */
    @Test
    fun `a highlight past the boundary is never sent`() = prepared { prepared ->
        val boundary = AskFixture.endOf(AskFixture.Spine.chapterII)
        val model = providerModel(ScriptedAnswerModel.Turn.answer("She followed a white rabbit.\nSources: 1"))
        // Chapter V, three chapters past the reader.
        val later = highlight("Caterpillar", spine = AskFixture.Spine.chapterVI - 1)
        val (events, failure) = drain(providerEngine(model, prepared, boundary).ask("What did Alice follow?", prepared.source, boundary, later))
        assertNull(failure)
        assertNotNull(answer(events))
        val received = model.received.single()
        assertFalse(received.prompt.contains("<highlight>"))
        assertFalse(received.prompt.contains("Caterpillar"))
    }

    /**
     * Finding 12: a pronoun follow-up to a highlighted question searches the
     * highlighted scene. "What does this mean?" gives the follow-up's search
     * nothing but "mean" to go on; the highlight's own words point it back at
     * the jar.
     */
    @Test
    fun `a pronoun follow-up to a highlighted question is anchored on the highlight`() = prepared { prepared ->
        val boundary = AskFixture.endOf(AskFixture.Spine.chapterII)
        val model = providerModel(
            ScriptedAnswerModel.Turn.answer("It is the label on a jar she took down from a shelf.\nSources: 1"),
            ScriptedAnswerModel.Turn.answer("She did not want to drop the jar on anyone below.\nSources: 1"),
        )
        val engine = providerEngine(model, prepared, boundary)
        assertFalse(answer(drain(engine.ask("What does this mean?", prepared.source, boundary, highlight("ORANGE MARMALADE"))).events)!!.notYetRevealed)
        val first = model.received.single().prompt
        val ordinal = Regex("<doc id='(\\d+)'[^>]*>\\n[^<]*ORANGE MARMALADE").find(first)?.groupValues?.get(1)
        assertNotNull("turn 1 showed the jar's passage", ordinal)

        assertNotNull(answer(drain(engine.followUp("Why did she do that?")).events))
        val second = model.received.last().prompt
        assertTrue(second, second.contains("Earlier excerpts that also match this question:"))
        val note = second.substringAfter("Earlier excerpts that also match this question:").substringBefore(".")
        assertTrue("$note names excerpt $ordinal", note.split(",").map { it.trim() }.contains(ordinal))

        // And the query itself, as the follow-up's search is given it.
        val query = AskFollowUp.contextualQuery(
            "Why did she do that?",
            AskFollowUp.Exchange("What does this mean?", "It is the label on a jar.", highlight = "ORANGE MARMALADE"),
        )
        assertTrue(query, query.contains("marmalade"))
    }

    // Small parts

    @Test
    fun `collapsed folds whitespace without the question's clamp`() {
        val long = List(80) { "word" }.joinToString("\n\n")
        assertEquals(List(80) { "word" }.joinToString(" "), QueryTerms.collapsed(long))
        assertTrue(QueryTerms.collapsed(long).length > QueryTerms.maximumQuestionLength)
        assertTrue(QueryTerms.sanitise(long).length <= QueryTerms.maximumQuestionLength)
    }

    @Test
    fun `overlap is the same book, the same spine item and a shared character`() {
        fun passage(start: Int, end: Int, spine: Int = 2, book: String = "") =
            Passage(spineIndex = spine, ordinal = 0, start = start, end = end, words = 1, text = "x", bookUuid = book)
        assertTrue(AskRetriever.overlaps(passage(0, 10), passage(9, 20)))
        assertFalse(AskRetriever.overlaps(passage(0, 10), passage(10, 20)))
        assertFalse(AskRetriever.overlaps(passage(0, 10), passage(0, 10, spine = 3)))
        assertFalse(AskRetriever.overlaps(passage(0, 10), passage(0, 10, book = "other")))
    }
}
