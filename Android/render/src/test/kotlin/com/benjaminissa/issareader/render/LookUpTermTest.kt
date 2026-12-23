package com.benjaminissa.issareader.render

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * What Look Up asks a dictionary for. Ported from `LookUpTermTests.swift`, case
 * for case.
 *
 * The word is always found from the text itself, so each test says which words
 * were selected and which was pressed, and checks the range as well: the page
 * narrows its selection to that range, and a range one character out marks the
 * wrong letters.
 */
class LookUpTermTest {
    /** The range of some words in a chapter. */
    private fun range(words: String, chapter: String): TextRange {
        val at = chapter.indexOf(words)
        check(at >= 0) { "“$words” is not in the chapter" }
        return TextRange(at, words.length)
    }

    /**
     * Looks up with the whole of [selected] selected and the first character
     * of [pressed] under the finger, both found in the chapter.
     */
    private fun term(selected: String, pressed: String? = null, chapter: String = PAGE): LookUpTerm? =
        LookUpTerm.of(chapter, range(selected, chapter), pressed?.let { range(it, chapter).location })

    private fun texts(term: LookUpTerm?): List<String>? = term?.candidates?.map { it.text }

    /** What a candidate's range covers in the chapter. */
    private fun covered(candidate: LookUpTerm.Candidate?, chapter: String = PAGE): String? =
        candidate?.let { chapter.substring(it.range.location, it.range.end) }

    // The pressed word

    @Test
    fun `a word in the middle of a sentence`() {
        val term = term(SENTENCE, "cried")
        assertEquals(listOf("cried"), texts(term))
        assertEquals("cried", covered(term?.candidates?.first()))
    }

    @Test
    fun `the last word of a sentence, without its full stop`() {
        val term = term(SENTENCE, "sister")
        assertEquals(listOf("sister"), texts(term))
        assertEquals("sister", covered(term?.candidates?.first()))
    }

    @Test
    fun `the first word, without its opening quotation mark`() {
        val term = term(SENTENCE, "“Curiouser")
        assertEquals(listOf("Curiouser"), texts(term))
        assertEquals("Curiouser", covered(term?.candidates?.first()))
    }

    @Test
    fun `a press on the last letter of a word is a press on the word`() {
        val term = LookUpTerm.of(PAGE, range(SENTENCE, PAGE), range("cried", PAGE).end - 1)
        assertEquals(listOf("cried"), texts(term))
    }

    @Test
    fun `a press on the space after a word is a press on the word`() {
        assertEquals(listOf("cried"), texts(term(SENTENCE, " Alice")))
    }

    @Test
    fun `a press on the full stop is a press on the last word`() {
        val sentence = range(SENTENCE, PAGE)
        assertEquals(listOf("sister"), texts(LookUpTerm.of(PAGE, sentence, sentence.end - 1)))
    }

    @Test
    fun `a hyphenated word is one word`() {
        val term = term("Down the Rabbit-Hole.", "Hole")
        assertEquals("Rabbit-Hole", texts(term)?.last())
        assertEquals("Rabbit-Hole", covered(term?.unanswered))
    }

    @Test
    fun `Unicode's own hyphens are looked up as a hyphen`() {
        val chapter = "the well\u2010known and the well\u2011worn paths of home"
        assertEquals(listOf("well-known"), texts(term(chapter, "known", chapter)))
        assertEquals(listOf("well-worn"), texts(term(chapter, "worn", chapter)))
    }

    @Test
    fun `a dash joins nothing, printed or typed`() {
        for (dash in listOf("—", " – ", "--", "---")) {
            val chapter = "they went home${dash}and then came all the way back"
            assertEquals(dash, listOf("home"), texts(term(chapter, "home", chapter)))
            assertEquals(dash, listOf("and"), texts(term(chapter, "and", chapter)))
        }
    }

    @Test
    fun `a hyphen at the edge of a word goes, and one inside it stays`() {
        val chapter = "both the pre- and the post-war years of the -ing form"
        assertEquals(listOf("pre"), texts(term(chapter, "pre", chapter)))
        assertEquals(listOf("post-war"), texts(term(chapter, "war", chapter)))
        assertEquals(listOf("ing"), texts(term(chapter, "ing", chapter)))
    }

    // Possessives

    @Test
    fun `a possessive is tried whole, and then without it`() {
        for (written in listOf("Alice’s", "Alice's", "ALICE’S")) {
            val chapter = "It was $written sister who read the book on the bank."
            val term = term(chapter, written, chapter)
            val base = written.dropLast(2)
            assertEquals(listOf(written, base), texts(term))
            assertEquals(listOf(written, base), term?.candidates?.map { covered(it, chapter) })
            assertEquals(base, term?.unanswered?.text)
        }
    }

    @Test
    fun `a trailing apostrophe is tried, and then without it`() {
        for (written in listOf("Dickens’", "Dickens'", "goin’")) {
            val chapter = "It was $written habit to walk by night through London."
            val term = term(chapter, written, chapter)
            assertEquals(listOf(written, written.dropLast(1)), texts(term))
            assertEquals(written.dropLast(1), covered(term?.unanswered, chapter))
        }
    }

    @Test
    fun `n’t is no possessive`() {
        for (written in listOf("don’t", "can't", "WON’T")) {
            val chapter = "You $written say so, the Hatter remarked at once."
            val term = term(chapter, written, chapter)
            assertEquals(listOf(written), texts(term))
            assertEquals(written, term?.unanswered?.text)
        }
    }

    @Test
    fun `a word that only ends in s keeps it`() {
        val chapter = "All the cards rose up into the air at once."
        assertEquals(listOf("cards"), texts(term(chapter, "cards", chapter)))
    }

    // An apostrophe before a word

    @Test
    fun `a word that begins with an apostrophe is tried with it first`() {
        for (written in listOf("’em", "'em", "’Tis", "’cause", "’twill", "’prentice")) {
            // Pressed in the middle of the sentence and as its last word.
            for (chapter in listOf("Tell $written all to sit down at once.", "The Hatter said $written.")) {
                val term = term(chapter, written, chapter)
                val plain = written.drop(1)
                assertEquals(listOf(written, plain), texts(term))
                assertEquals(listOf(written, plain), term?.candidates?.map { covered(it, chapter) })
                assertEquals(plain, term?.unanswered?.text)
                assertEquals(written, term?.chosen { it == written }?.text)
                assertEquals(plain, term?.chosen { it == plain }?.text)
            }
        }
    }

    @Test
    fun `an apostrophe at each end, and a possessive, are both tried`() {
        val chapter = "It was the ’prentice’s own work, and rock ’n’ roll besides."
        assertEquals(listOf("’prentice’s", "’prentice", "prentice’s", "prentice"), texts(term(chapter, "prentice", chapter)))
        assertEquals(listOf("’n’", "’n", "n’", "n"), texts(term(chapter, "n’", chapter)))
        assertEquals(listOf("rock ’n’ roll", "roll"), texts(term("rock ’n’ roll", "roll", chapter)))
    }

    @Test
    fun `a phrase that begins with an apostrophe is tried with it first`() {
        val chapter = "’Twas brillig, and the slithy toves were out."
        val term = term("’Twas brillig", "Twas", chapter)
        assertEquals(listOf("’Twas brillig", "Twas brillig", "’Twas", "Twas"), texts(term))
        assertEquals(listOf("’Twas brillig", "Twas brillig", "’Twas", "Twas"), term?.candidates?.map { covered(it, chapter) })
    }

    // The number of a note

    @Test
    fun `the number of a note is not part of the word`() {
        for (number in listOf("1", "12", "¹", "¹²", "⁴")) {
            for ((chapter, word) in listOf("He kept forty lamps$number burning by night." to "lamps", "He was as dead as a dodo$number." to "dodo")) {
                // The press lands on the word, or on the number itself.
                for (pressed in listOf(word, "${word.last()}$number", number)) {
                    val term = term(chapter, pressed, chapter)
                    assertEquals(listOf(word + number, word), texts(term))
                    assertEquals(listOf(word + number, word), term?.candidates?.map { covered(it, chapter) })
                    assertEquals(term?.candidates?.last(), term?.unanswered)
                }
            }
        }
    }

    @Test
    fun `a note after a possessive, a quotation or a phrase is taken off too`() {
        val chapter = "The keeper’s2 ‘hearth’3 stood by forty lamps1 and the inn’s well-lit4 door."
        assertEquals(listOf("keeper’s2", "keeper’s", "keeper"), texts(term(chapter, "keeper", chapter)))
        assertEquals(listOf("hearth’3", "hearth’", "hearth"), texts(term(chapter, "hearth", chapter)))
        assertEquals(listOf("well-lit4", "well-lit"), texts(term(chapter, "lit", chapter)))
        val phrase = term("forty lamps1", "lamps", chapter)
        assertEquals(listOf("forty lamps1", "forty lamps", "lamps1", "lamps"), texts(phrase))
        assertEquals("forty lamps", phrase?.selected?.text)
    }

    @Test
    fun `digits that are part of the word stay`() {
        for (written in listOf("1st", "F16", "1865", "covid-19", "H2O", "24")) {
            val chapter = "They wrote of $written in the letter that evening."
            assertEquals(listOf(written), texts(term(chapter, written, chapter)))
        }
    }

    @Test
    fun `a word that ends in a digit is asked for whole first`() {
        val chapter = "They sent an mp3 of the song that evening."
        assertEquals(listOf("mp3", "mp"), texts(term(chapter, "mp3", chapter)))
        assertEquals(listOf("an mp3", "an mp", "mp3", "mp"), texts(term("an mp3", "mp3", chapter)))
    }

    // Quotation marks

    @Test
    fun `quotation marks go, curly and straight`() {
        val pairs = listOf("“" to "”", "\"" to "\"", "‘" to "’", "'" to "'", "«" to "»", "`" to "'", "„" to "“")
        for ((open, close) in pairs) {
            val chapter = "She called it ${open}jam$close and would hear of no other word."
            val term = term(chapter, "jam", chapter)
            assertEquals("jam", term?.unanswered?.text)
            assertEquals("jam", covered(term?.unanswered, chapter))
            // A single closing mark could be the word's own apostrophe, so it
            // is tried, and so could a straight opening one; a double one
            // could not.
            val tried = listOfNotNull("'jam'".takeIf { open == "'" }, "jam$close".takeIf { close == "’" || close == "'" }, "jam")
            assertEquals(tried, texts(term))
        }
    }

    @Test
    fun `a word in straight quotation marks is not taken for one that begins with an apostrophe`() {
        val chapter = "She called it the 'cause' of all their trouble, and 'only a cat'."
        assertEquals(listOf("'cause'", "cause'", "cause"), texts(term(chapter, "cause", chapter)))
        assertEquals(listOf("'only", "only"), texts(term(chapter, "only", chapter)))
    }

    @Test
    fun `two single marks are a double one`() {
        val chapter = "She called it ‘‘jam’’ and would hear of no other word."
        assertEquals(listOf("jam"), texts(term(chapter, "jam", chapter)))
    }

    // What is written but not read

    @Test
    fun `a soft hyphen is not part of the word, and is part of its range`() {
        val chapter = "a most un\u00ADcom\u00ADmon sort of tea-party in the garden"
        val term = term(chapter, "un", chapter)
        assertEquals(listOf("uncommon"), texts(term))
        assertEquals("un\u00ADcom\u00ADmon", covered(term?.unanswered, chapter))
    }

    @Test
    fun `a soft hyphen in a possessive does not hide it`() {
        val chapter = "it was the gar\u00ADdener’\u00ADs own rose that they had painted"
        val term = term(chapter, "dener", chapter)
        assertEquals(listOf("gardener’s", "gardener"), texts(term))
        assertEquals("gar\u00ADdener", covered(term?.unanswered, chapter))
    }

    @Test
    fun `an accent written as its own character is composed`() {
        val chapter = "they met at the cafe\u0301 by the river that evening"
        val term = term(chapter, "caf", chapter)
        assertEquals("caf\u00E9", term?.unanswered?.text)
        assertEquals(5, term?.unanswered?.range?.length)
    }

    @Test
    fun `a picture in the text is not part of the word beside it`() {
        val chapter = "\uFFFCOnce upon a time there were three little sisters"
        assertEquals(listOf("Once"), texts(term(chapter, "Once", chapter)))
    }

    @Test
    fun `offsets hold after a character outside the first plane`() {
        val chapter = "The 😀 cat’s 𝒢rin remained some time after the rest"
        val term = term(chapter, "cat", chapter)
        assertEquals(listOf("cat’s", "cat"), texts(term))
        assertEquals(listOf("cat’s", "cat"), term?.candidates?.map { covered(it, chapter) })
        assertEquals("𝒢rin", covered(term(chapter, "rin", chapter)?.unanswered, chapter))
    }

    // Phrases

    @Test
    fun `three words or fewer are tried as a phrase before the pressed word`() {
        val chapter = "She had never tasted ice cream in all her life."
        val term = term("ice cream", "cream", chapter)
        assertEquals(listOf("ice cream", "cream"), texts(term))
        assertEquals(listOf("ice cream", "cream"), term?.candidates?.map { covered(it, chapter) })
        assertEquals("ice cream", term?.chosen { it == "ice cream" }?.text)
        assertEquals("cream", term?.chosen { it == "cream" }?.text)
        assertEquals("cream", term?.chosen { false }?.text)
    }

    @Test
    fun `a phrase the reader drew is what is shown when nothing has an entry`() {
        val chapter = "Elle voulait une pomme de terre, et rien d’autre."
        val drawn = term("pomme de terre", "pomme", chapter)
        assertEquals("pomme de terre", drawn?.selected?.text)
        assertEquals("pomme de terre", covered(drawn?.selected, chapter))
        assertEquals("pomme de terre", drawn?.chosen(drawn = true) { false }?.text)
        assertEquals("pomme", drawn?.chosen(drawn = false) { false }?.text)
        assertEquals("pomme", drawn?.chosen(drawn = true) { it == "pomme" }?.text)
        // Pressed on its last word, and on one in the middle.
        assertEquals("pomme de terre", term("pomme de terre", "terre", chapter)?.selected?.text)
        assertEquals("pomme de terre", term("pomme de terre", "de", chapter)?.selected?.text)
        // More than a phrase is never handed on whole, drawn or not.
        assertEquals("pomme", term("voulait une pomme de terre", "pomme", chapter)?.chosen(drawn = true) { false }?.text)
    }

    @Test
    fun `a phrase's possessive is tried without it, before the word`() {
        val chapter = "It was the March Hare’s house, by the look of it."
        assertEquals(listOf("March Hare’s", "March Hare", "March"), texts(term("March Hare’s", "March", chapter)))
    }

    @Test
    fun `four words are not a phrase`() {
        val chapter = "She had never tasted ice cream in all her life."
        assertEquals(listOf("cream"), texts(term("tasted ice cream in", "cream", chapter)))
        assertEquals(listOf("tasted ice cream", "cream"), texts(term("tasted ice cream", "cream", chapter)))
    }

    @Test
    fun `however the space between them is written, a phrase has one`() {
        val chapter = "She had never tasted ice\u00A0 cream in all her life."
        val term = term("ice\u00A0 cream", "ice", chapter)
        assertEquals(listOf("ice cream", "ice"), texts(term))
        assertEquals(10, term?.candidates?.first()?.range?.length)
    }

    @Test
    fun `words with a comma, a full stop or a paragraph between them are not a phrase`() {
        for (between in listOf(", ", ". ", "\n", "—", "” “")) {
            val chapter = "She asked for ice${between}cream was not to be had."
            assertEquals(listOf("cream"), texts(term("ice${between}cream", "cream", chapter)))
            assertNull(term("ice${between}cream", chapter = chapter))
        }
    }

    @Test
    fun `one selected word is asked for once`() {
        assertEquals(listOf("cried"), texts(term("cried", "cried")))
    }

    // Nothing pressed

    @Test
    fun `a Find hit of three words or fewer is looked up as it is`() {
        val term = term("Alice’s sister")
        assertEquals(listOf("Alice’s sister"), texts(term))
        assertEquals("Alice’s sister", term?.unanswered?.text)
    }

    @Test
    fun `more than three words with none pressed is nothing to look up`() {
        assertNull(term("Curiouser and curiouser!” cried"))
        assertEquals("Down the Rabbit-Hole", term("Down the Rabbit-Hole")?.unanswered?.text)
    }

    @Test
    fun `a character outside the selection is not one that was pressed`() {
        assertNull(term(SENTENCE, "Down"))
        assertNull(term(SENTENCE, " The end"))
    }

    // Nothing to look up

    @Test
    fun `a selection with no words in it`() {
        for (selected in listOf("—", "…", " ", "* * *", "’", "\uFFFC", "\u00AD")) {
            val chapter = "one $selected two"
            val selection = TextRange(4, selected.length)
            assertNull(selected, LookUpTerm.of(chapter, selection, 4))
            assertNull(selected, LookUpTerm.of(chapter, selection, null))
        }
    }

    @Test
    fun `a selection that is not in the chapter`() {
        val outside = listOf(
            TextRange(0, 0), TextRange(2, 9), TextRange(9, 1), TextRange(-1, 2), TextRange(Int.MAX_VALUE, 1), TextRange(1, Int.MAX_VALUE),
        )
        for (selection in outside) assertNull(selection.toString(), LookUpTerm.of("Alice", selection, 2))
        assertNull(LookUpTerm.of("", TextRange(0, 0), 0))
    }

    // Never a sentence

    @Test
    fun `whatever is pressed in a sentence, one word is all that leaves`() {
        val chapter = "“I can’t explain myself, I’m afraid, sir,” said Alice, “because I’m not myself, you see.”"
        for (pressed in chapter.indices) {
            val term = LookUpTerm.of(chapter, TextRange(0, chapter.length), pressed)
            assertNotNull("$pressed", term)
            for (candidate in term?.candidates.orEmpty()) {
                assertTrue("$pressed", ' ' !in candidate.text && candidate.text.length < 10)
            }
        }
    }

    @Test
    fun `a sentence with no spaces in it is not one word`() {
        val chapter = "吾輩は猫である。名前はまだ無い。"
        val sentence = range("吾輩は猫である。", chapter)
        val cat = range("猫", chapter).location
        val chosen = LookUpTerm.of(chapter, sentence, cat)?.unanswered?.range
        assertTrue("$chosen", chosen != null && cat in chosen && chosen.length < sentence.length - 1)
    }

    private companion object {
        const val PAGE = "Down the Rabbit-Hole. “Curiouser and curiouser!” cried Alice’s sister. The end."
        const val SENTENCE = "“Curiouser and curiouser!” cried Alice’s sister."
    }
}
