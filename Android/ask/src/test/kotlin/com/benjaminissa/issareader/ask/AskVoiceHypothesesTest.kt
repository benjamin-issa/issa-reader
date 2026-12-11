package com.benjaminissa.issareader.ask

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * Android's recogniser reports a dictation as whole readings, best first;
 * [AskVoiceHypotheses] makes of them the segments a "Did you mean" chip is
 * offered from. Android's own: Apple's recogniser reports segments already.
 */
class AskVoiceHypothesesTest {
    private val names = listOf("Kestrel", "Maren", "Corbin")

    @Test
    fun `a runner-up that differs in two places is two alternatives, each changing one place`() {
        val best = "Who is coastal and where is marin?"
        val segments = AskVoiceHypotheses.segments(listOf(best, "Who is Kestrel and where is Maren?"))

        assertEquals(1, segments.size)
        assertEquals(best, segments[0].text)
        assertEquals(
            listOf("Who is Kestrel and where is marin?", "Who is coastal and where is Maren?"),
            segments[0].alternatives,
        )

        // Taken whole, the runner-up is a five-word difference and no chip is offered for it…
        val whole = AskVoiceAlternative.suggestions(
            best, listOf(AskVoiceAlternative.Segment(best, listOf("Who is Kestrel and where is Maren?"))), names,
        )
        assertTrue(whole.isEmpty())

        // …lined up, each name is offered for the word it was heard as, and for no other.
        val chips = AskVoiceAlternative.suggestions(best, segments, names, limit = 2)
        assertEquals(listOf("coastal" to "Kestrel", "marin" to "Maren"), chips.map { it.original to it.replacement })
        assertEquals("Who is Kestrel and where is marin?", chips[0].applied(best))
        assertEquals("Who is coastal and where is Maren?", chips[1].applied(best))
    }

    @Test
    fun `the second of two alike words is the one changed, not the first`() {
        val best = "Is marin with the marin guard?"
        val segments = AskVoiceHypotheses.segments(listOf(best, "Is marin with the Maren guard?"))
        val chips = AskVoiceAlternative.suggestions(best, segments, names)

        assertEquals(1, chips.size)
        assertEquals(best.lastIndexOf("marin") until best.lastIndexOf("marin") + 5, chips[0].matchUtf16Range)
        assertEquals("Is marin with the Maren guard?", chips[0].applied(best))
    }

    @Test
    fun `a chip lands on its word when the field held words before the dictation`() {
        val best = "who is coastal"
        val segments = AskVoiceHypotheses.segments(listOf(best, "who is Kestrel"))
        val transcript = "On the coast, $best"
        val chips = AskVoiceAlternative.suggestions(transcript, segments, names)

        assertEquals(1, chips.size)
        assertEquals("On the coast, who is Kestrel", chips[0].applied(transcript))
    }

    @Test
    fun `two words heard for one name, and one for two, are each one place`() {
        val twoForOne = AskVoiceHypotheses.segments(listOf("Where did mare in go?", "Where did Maren go?"))
        assertEquals(listOf("Where did Maren go?"), twoForOne.single().alternatives)
        val chip = AskVoiceAlternative.suggestions("Where did mare in go?", twoForOne, names).single()
        assertEquals("mare in", chip.original)
        assertEquals("Where did Maren go?", chip.applied("Where did mare in go?"))

        val oneForTwo = AskVoiceHypotheses.segments(listOf("Did corbinkestrel leave?", "Did Corbin Kestrel leave?"))
        assertEquals(listOf("Did Corbin Kestrel leave?"), oneForTwo.single().alternatives)
        val both = AskVoiceAlternative.suggestions("Did corbinkestrel leave?", oneForTwo, names).single()
        assertEquals("Corbin Kestrel", both.replacement)
        assertEquals("Did Corbin Kestrel leave?", both.applied("Did corbinkestrel leave?"))
    }

    @Test
    fun `readings that say the same words offer nothing`() {
        // Only one reading, the same reading twice, and one that differs in capitals and punctuation alone.
        assertTrue(AskVoiceHypotheses.segments(listOf("Who is Maren?")).isEmpty())
        assertTrue(AskVoiceHypotheses.segments(listOf("Who is Maren?", "Who is Maren?")).isEmpty())
        assertTrue(AskVoiceHypotheses.segments(listOf("Who is Maren?", "who is maren")).isEmpty())
        // Nothing heard at all.
        assertTrue(AskVoiceHypotheses.segments(emptyList()).isEmpty())
        assertTrue(AskVoiceHypotheses.segments(listOf("  ", "Who is Maren?")).isEmpty())
    }

    @Test
    fun `a word only one reading heard is not offered as a correction`() {
        // "the" dropped, and "really" added: neither is a word heard differently.
        assertTrue(AskVoiceHypotheses.segments(listOf("Who is the captain?", "Who is captain?")).isEmpty())
        assertTrue(AskVoiceHypotheses.segments(listOf("Who is Maren?", "Who really is Maren?")).isEmpty())
        // Beside a word that was heard differently, only that one is offered.
        assertEquals(
            listOf("Who is the Kestrel?"),
            AskVoiceHypotheses.segments(listOf("Who is the coastal?", "Who really is the Kestrel?")).single().alternatives,
        )
    }

    @Test
    fun `the same change from two readings is offered once, in the recogniser's order`() {
        val segments = AskVoiceHypotheses.segments(
            listOf("Who is coastal?", "Who is Kestrel?", "who is kestrel", "Who is Corbin?"),
        )
        assertEquals(listOf("Who is Kestrel?", "Who is Corbin?"), segments.single().alternatives)
        // The sheet offers one chip: the recogniser's own first choice of the two.
        val chips = AskVoiceAlternative.suggestions("Who is coastal?", segments, names, limit = 1)
        assertEquals(listOf("Kestrel"), chips.map { it.replacement })
    }

    @Test
    fun `a long stretch that differs is still not a chip`() {
        val best = "Who is the coastal guard captain?"
        val segments = AskVoiceHypotheses.segments(listOf(best, "Who is Kestrel Maren Corbin captain?"))
        // Lined up it is one place of three words against three, which the chip's own rule turns away.
        assertEquals(1, segments.single().alternatives.size)
        assertTrue(AskVoiceAlternative.suggestions(best, segments, names).isEmpty())
    }
}
