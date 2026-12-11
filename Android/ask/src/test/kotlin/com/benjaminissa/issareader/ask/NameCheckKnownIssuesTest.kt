package com.benjaminissa.issareader.ask

import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * L2 of the 1.10.0 review: what the spoiler check's name test still misses,
 * on the question side ([QueryTerms.nameCandidates]) and the answer side
 * ([AskEngine.unvettedNames]). Tests only: each case asserts the behaviour
 * that is wanted, inside [expectKnownIssue], so the suite stays green with the
 * gap on record and the test says so the day the gap closes.
 *
 * Where a case is not a gap on one side, that side asserts that it is caught,
 * as an ordinary test, so a regression there is not hidden among the known
 * issues.
 */
class NameCheckKnownIssuesTest {
    private fun asked(question: String): List<String> = QueryTerms.nameCandidates(question, names = emptyList())

    private fun answered(answer: String): List<String> = AskEngine.unvettedNames(answer)

    // Lower-case names

    @Test
    fun `a lower-case name in an answer is not vetted`() = expectKnownIssue("lower-case name, answer") {
        assertTrue("turtle" in answered("Then she met the mock turtle by the sea."))
    }

    @Test
    fun `a lower-case name the name table does not list is not probed in a question`() = expectKnownIssue("lower-case name, question") {
        assertTrue("turtle" in asked("and the mock turtle?"))
    }

    /**
     * The scenario the overnight stress run found on the iPhone: a follow-up
     * at the end of Chapter II naming, in lower case, a character the reader
     * has not met, which reached the model. **Not a gap on Android**, and so an
     * ordinary test: the heuristic tagger's whole-book name table holds "Mock
     * Turtle", so `mock` and `turtle` are among the book's name words and the
     * probe finds them unmet. The gap remains for a name the table does not
     * hold (above).
     */
    @Test
    fun `a lower-case follow-up naming an unread character the name table holds is stopped`() = runBlocking(Dispatchers.Default) {
        val prepared = AskFixture.preparedStore()
        try {
            val boundary = AskFixture.endOf(AskFixture.Spine.chapterII)
            val model = ScriptedAnswerModel(
                List(4) { ScriptedAnswerModel.Turn.answer("Alice followed the White Rabbit.\nSources: 1") },
                contextSize = 200_000,
                runsItsOwnToolLoop = true,
            )
            val engine = AskEngine(model, prepared.store, profile = AskProfile.provider(ProviderKind.OPENAI), thread = AskThread())
            drain(engine.ask("Who did Alice follow?", prepared.source, boundary))
            val before = model.received.size
            val reply = answer(drain(engine.followUp("and the mock turtle?")).events)
            assertTrue("withheld", reply?.notYetRevealed == true)
            assertTrue("never sent", model.received.size == before)
        } finally {
            AskFixture.remove(prepared.directory)
        }
    }

    // Hyphens that are not U+002D

    private val hyphens = mapOf("U+2011" to '‑', "U+2010" to '‐', "U+2212" to '−')

    @Test
    fun `a name after a non-breaking hyphen, a hyphen or a minus sign is not vetted in an answer`() {
        for ((name, hyphen) in hyphens) {
            expectKnownIssue("$name, answer") { assertTrue(name, "aldric" in answered("He met his friend${hyphen}Aldric.")) }
        }
        // The ASCII hyphen is caught.
        assertTrue("aldric" in answered("He met his friend-Aldric."))
    }

    @Test
    fun `a name after a non-breaking hyphen, a hyphen or a minus sign is not probed in a question`() {
        for ((name, hyphen) in hyphens) {
            expectKnownIssue("$name, question") { assertTrue(name, "aldric" in asked("Who is friend${hyphen}Aldric?")) }
        }
        assertTrue("aldric" in asked("Who is friend-Aldric?"))
    }

    // Punctuation glued to a lower-case word

    @Test
    fun `said colon Aldric is not vetted in an answer`() = expectKnownIssue("said:Aldric, answer") {
        assertTrue("aldric" in answered("The note said:Aldric is alive."))
    }

    /** Not a gap here: a question's words are split at a colon. */
    @Test
    fun `said colon Aldric is probed in a question`() {
        assertTrue("aldric" in asked("What was said:Aldric?"))
    }

    @Test
    fun `comma Aldric glued to a lower-case word is not vetted in an answer`() = expectKnownIssue(",Aldric, answer") {
        assertTrue("aldric" in answered("She called to him,Aldric came running."))
    }

    /** Not a gap since 1.11.0: a question's words are split at a comma and a semicolon too. */
    @Test
    fun `comma Aldric glued to a lower-case word is probed in a question`() {
        assertTrue("aldric" in asked("What did she call him,Aldric?"))
        assertTrue("aldric" in asked("What did she call him;Aldric?"))
    }

    @Test
    fun `d'Aldric is not vetted in an answer`() = expectKnownIssue("d'Aldric, answer") {
        assertTrue(answered("The house of d'Aldric stood empty.").any { "aldric" in it })
    }

    @Test
    fun `d'Aldric is not probed in a question`() = expectKnownIssue("d'Aldric, question") {
        assertTrue(asked("Who is d'Aldric?").any { "aldric" in it })
    }

    /** The helper itself: a block that holds is a fixed issue, and says so. */
    @Test
    fun `a known issue that no longer fails says to flip the test`() {
        val failure = runCatching { expectKnownIssue("fixed") { assertTrue(true) } }.exceptionOrNull()
        assertTrue(failure is AssertionError && failure.message!!.startsWith("known issue fixed: flip this test"))
        assertFalse(runCatching { expectKnownIssue("open") { assertTrue(false) } }.isFailure)
    }
}
