package com.benjaminissa.issareader.render

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

/**
 * The paragraph around the sentence being read, which a foldable propped open
 * like a laptop shows above the fold (1.12.1). Swift computes it inline in
 * `ReaderModel.narratedPassage` with no test of its own; these hold the
 * Android port to what `NSString.paragraphRange(for:)` and the trimming after
 * it give.
 */
class NarratedPassageTest {
    private val chapter = "Down the Rabbit-Hole\n" +
        "Alice was beginning to get very tired. She had peeped into the book.\n" +
        "So she was considering in her own mind.\n"

    private fun range(of: String): TextRange = TextRange(chapter.indexOf(of), of.length)

    @Test
    fun `the paragraph around the sentence, and the sentence within it`() {
        val sentence = "She had peeped into the book."
        val passage = NarratedPassage.of(chapter, range(sentence))!!
        assertEquals("Alice was beginning to get very tired. She had peeped into the book.", passage.text)
        assertEquals(sentence, passage.text.substring(passage.sentence.location, passage.sentence.end))
    }

    @Test
    fun `the first paragraph and the last, without the line break that ends them`() {
        assertEquals("Down the Rabbit-Hole", NarratedPassage.of(chapter, range("Rabbit"))!!.text)
        val last = NarratedPassage.of(chapter, range("So she was"))!!
        assertEquals("So she was considering in her own mind.", last.text)
        assertEquals(TextRange(0, 10), last.sentence)
    }

    /** A sentence span that takes its paragraph's break with it is lit up to the break, and no further. */
    @Test
    fun `a sentence running on to the break is held to the paragraph`() {
        val start = chapter.indexOf("So she was")
        val passage = NarratedPassage.of(chapter, TextRange(start, chapter.length - start))!!
        assertEquals("So she was considering in her own mind.", passage.text)
        assertEquals(TextRange(0, passage.text.length), passage.sentence)
    }

    @Test
    fun `other paragraph breaks end a paragraph too`() {
        val text = "One.\r\nTwo, and more.\u2029Three."
        assertEquals("Two, and more.", NarratedPassage.of(text, TextRange(text.indexOf("Two"), 3))!!.text)
        assertEquals("Three.", NarratedPassage.of(text, TextRange(text.indexOf("Three"), 5))!!.text)
        assertEquals("One.", NarratedPassage.of(text, TextRange(0, 4))!!.text)
    }

    @Test
    fun `a range outside the chapter is no passage`() {
        assertNull(NarratedPassage.of(chapter, TextRange(chapter.length + 1, 2)))
        assertNull(NarratedPassage.of(chapter, TextRange(-1, 2)))
    }
}
