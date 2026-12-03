package com.benjaminissa.issareader.ask

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * Swift's `FollowUpTests` (1.10.0, PR #20): follow-up questions, the wires'
 * replay of a conversation, and the spoiler check's fixes that came with
 * them.
 */
class FollowUpTest {
    // Openers, lead-ins and contractions

    @Test
    fun `follow-up openers and first-person contractions skip false probes without weakening spoiler checks`() {
        // Vetted standalone openers, and lead-ins with words after them, pass.
        assertTrue(QueryTerms.nameCandidates("Switching topics, what did the dog do?", emptyList()).isEmpty())
        assertTrue(QueryTerms.nameCandidates("Unrelated: Describe the garden.", emptyList()).isEmpty())
        assertTrue(QueryTerms.nameCandidates("Completely different question: What happened?", emptyList()).isEmpty())
        assertTrue(QueryTerms.nameCandidates("Earlier, why did the bell ring?", emptyList()).isEmpty())
        assertTrue(QueryTerms.nameCandidates("Separately, where is the house?", emptyList()).isEmpty())

        // Mid-sentence "I" contractions, straight and curly, are never names.
        assertTrue(QueryTerms.nameCandidates("Okay, back to what I've read: what happened?", emptyList()).isEmpty())
        assertTrue(QueryTerms.nameCandidates("So from what I’ve seen and where I’m at, why?", emptyList()).isEmpty())
        assertTrue(QueryTerms.nameCandidates("Back to what I'd noticed before I'll move on.", emptyList()).isEmpty())

        // The spoiler check stays strict:
        // 1. A bare one-word lead-in is still probed.
        assertTrue("switching" in QueryTerms.nameCandidates("Switching?", emptyList()))
        assertTrue("unrelated" in QueryTerms.nameCandidates("Unrelated?", emptyList()))
        // 2. A name after a lead-in or a colon is still probed.
        assertTrue("voldemort" in QueryTerms.nameCandidates("Unrelated: Voldemort?", emptyList()))
        assertTrue("cheshire" in QueryTerms.nameCandidates("Switching topics, who is Cheshire?", emptyList()))
        // 3. Tempting words left off the lists, and apostrophe names, are still probed.
        assertTrue("fair" in QueryTerms.nameCandidates("Fair enough, what happened?", emptyList()))
        assertTrue("wanna" in QueryTerms.nameCandidates("Wanna know what happened?", emptyList()))
        assertTrue("i'gen" in QueryTerms.nameCandidates("Who is I'gen in the story?", emptyList()))
        // 4. A lead-in mid-sentence is still probed.
        assertTrue("switching" in QueryTerms.nameCandidates("What is Switching?", emptyList()))
        // 5. Answer vetting keeps the question-only lead-ins strict, and
        //    exempts the closed-class temporal and logical openers.
        assertTrue("switching" in AskEngine.unvettedNames("Switching arrived at dawn."))
        assertTrue("honestly" in AskEngine.unvettedNames("Honestly spoke to her."))
        assertFalse("afterward" in AskEngine.unvettedNames("Afterward, the boat left."))
        assertFalse("earlier" in AskEngine.unvettedNames("Earlier, the bell rang."))
        assertFalse("similarly" in AskEngine.unvettedNames("Similarly, the door locked."))
        assertFalse("it's" in AskEngine.unvettedNames("It’s quiet in the hall."))
        assertTrue("earlier" in AskEngine.unvettedNames("She met Earlier at the door."))
        // Risky words left off the lists are still vetted at the start of a sentence.
        assertTrue("near" in AskEngine.unvettedNames("Near solved the case."))
        assertTrue("next" in AskEngine.unvettedNames("Next saved the day."))
        assertTrue("following" in AskEngine.unvettedNames("Following left early."))
    }

    @Test
    fun `risk-audit safeguards - glued verbs, unspaced dashes, mid-sentence lead-ins and hyphen bounds`() {
        // 1. A lower-case verb glued into a name span is dropped; mixed-case
        //    particles ("al-Gaib", "d'Enghien") stay whole.
        val glued = QueryTerms.nameCandidates("Why does Vera find Macarthur on the shore?", listOf("Vera find Macarthur"))
        assertTrue("vera" in glued)
        assertTrue("macarthur" in glued)
        assertFalse("find" in glued)

        val particle = QueryTerms.nameCandidates(
            "Who is Lisan al-Gaib and Duc d’Enghien?",
            listOf("Lisan al-Gaib", "Duc d’Enghien"),
        )
        assertTrue("lisan" in particle)
        assertTrue("al'gaib" in particle)
        assertTrue("duc" in particle)
        assertTrue("d'enghien" in particle)

        // 2. A name mid-sentence that matches a skipped lead-in is never suppressed.
        assertTrue("switching" in QueryTerms.nameCandidates("Switching topics, what is Switching?", emptyList()))

        // 3. A one-word lead-in sentence passes when another sentence follows;
        //    a bare one-word question is still probed.
        assertTrue(QueryTerms.nameCandidates("Oops. Before that, what happened?", emptyList()).isEmpty())
        assertTrue("oops" in QueryTerms.nameCandidates("Oops?", emptyList()))

        // 4. Unspaced dashes, slashes, commas and colons cannot hide a name.
        for (question in listOf(
            "Anyway—Cheshire?", "I'm—Cheshire?", "Who—Cheshire?", "Anyway,Cheshire?", "I've,Cheshire?",
            "Who,Cheshire?", "friend/Cheshire?", "friend–Cheshire?", "note:Cheshire?",
        )) {
            assertTrue(question, "cheshire" in QueryTerms.nameCandidates(question, emptyList()))
        }
        assertTrue("switching" in QueryTerms.nameCandidates("Switching topics. Switching?", emptyList()))

        // In an answer, unspaced joiners and punctuation vet the name without opening a sentence.
        for (answer in listOf(
            "He met his friend—Aldric.", "The judge/Aldric arrived.", "He met a friend–Aldric.", "There:Aldric dies.",
            "Earlier,Aldric left.",
        )) {
            assertTrue(answer, "aldric" in AskEngine.unvettedNames(answer))
        }

        // A 429 whose message speaks of tokens stays a rate limit.
        val tpm = ProviderHttp.ApiError.parse(
            429,
            """{"error":{"type":"rate_limit_error","message":"Rate limit reached: too many tokens per minute"}}""",
        )
        assertEquals(AskFailure.RateLimited, ProviderHttp.failure(ProviderKind.OPENAI, tpm))
        assertEquals(AskFailure.RateLimited, ProviderHttp.failure(ProviderKind.ANTHROPIC, tpm))

        // 5. Lower-Cap hyphens are caught on both sides; Cap-lower and Cap-Cap stay whole.
        assertTrue("sauron" in QueryTerms.nameCandidates("Is there an anti-Sauron alliance?", emptyList()))
        assertTrue("voldemort" in QueryTerms.nameCandidates("What is the half-Voldemort plan?", emptyList()))
        assertTrue("aldric" in AskEngine.unvettedNames("He wore a half-Aldric disguise."))
        assertTrue("el'ahrairah" in QueryTerms.nameCandidates("Who is El-ahrairah?", emptyList()))
        assertTrue("kee'rash" in QueryTerms.nameCandidates("What is Kee-rash?", emptyList()))
        assertTrue("jean'luc" in QueryTerms.nameCandidates("Who is Jean-Luc?", emptyList()))

        // 6. Analytical imperatives pass, even glued onto the name after them;
        //    risky openers are still probed.
        assertTrue(QueryTerms.nameCandidates("Connect the letter to the murder.", emptyList()).isEmpty())
        assertTrue(QueryTerms.nameCandidates("Distinguish the two accounts.", emptyList()).isEmpty())
        val distinguishGlued = QueryTerms.nameCandidates("Distinguish Ned's and Varys's reactions.", listOf("Distinguish Ned"))
        assertFalse("distinguish" in distinguishGlued)
        assertTrue("ned" in distinguishGlued)
        assertTrue("varys" in distinguishGlued)
        assertTrue(QueryTerms.nameCandidates("Reconsider what the letter says.", emptyList()).isEmpty())
        assertTrue("spoilers" in QueryTerms.nameCandidates("Spoilers are fine: who dies?", emptyList()))
        assertTrue("based" in QueryTerms.nameCandidates("Based on that, who dies?", emptyList()))
    }

    @Test
    fun `a contraction is read through two suffixes, and only a one-token word opens a question`() {
        assertEquals("who", QueryTerms.withoutContraction("who'd've"))
        assertEquals("what", QueryTerms.withoutContraction("what'd"))
        assertEquals("ryn", QueryTerms.withoutContraction("ryn's"))
        assertTrue(QueryTerms.opensAQuestion("Who'd've"))
        assertFalse(QueryTerms.opensAQuestion("Who-Cheshire"))
    }

    /**
     * Android's own: the heuristic tagger builds every book's name table, and
     * kept the gate's lists as they were before 1.10.0, so no book needs to be
     * indexed again.
     */
    @Test
    fun `the index's name tagger keeps the word lists it had before 1_10_0`() {
        val newOpeners = setOf(
            "afterward", "afterwards", "earlier", "previously", "initially", "originally", "subsequently", "ultimately",
            "beforehand", "thereafter", "likewise", "similarly", "additionally", "consequently", "accordingly", "conversely",
            "alternatively", "overall", "elsewhere", "according", "regarding", "concerning",
        )
        assertEquals(QueryTerms.sentenceOpeners - newOpeners, HeuristicNameTagger.INDEX_SENTENCE_OPENERS)
        assertTrue(HeuristicNameTagger.INDEX_SENTENCE_OPENERS.none { it in newOpeners })
        assertEquals(
            QueryTerms.questionImperatives - setOf("connect", "distinguish", "reconsider"),
            HeuristicNameTagger.INDEX_QUESTION_IMPERATIVES,
        )
    }
}
