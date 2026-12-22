package com.benjaminissa.issareader.app.lookup

import com.benjaminissa.issareader.render.LookUpTerm
import com.benjaminissa.issareader.render.TextRange
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** What the app's own dictionary says of a word, from the file the app ships. */
class EnglishDictionaryTest {
    private val dictionary = dictionary()

    private fun lookUp(text: String): DictionaryAnswer = runBlocking { dictionary.lookUp(termFor(text)) }

    /** The headwords found, in order. */
    private fun words(text: String): List<String> = lookUp(text).entries.map { it.word }

    /** The parts of speech one of the entries is shown as. */
    private fun parts(text: String, word: String): List<PartOfSpeech> =
        lookUp(text).entries.single { it.word == word }.meanings.map { it.part }

    // Hits and misses

    @Test
    fun `a word has its senses, in order, under each part of speech`() {
        val entry = lookUp("rabbit").entries.single()
        assertEquals("rabbit", entry.word)
        assertEquals(listOf(PartOfSpeech.NOUN, PartOfSpeech.VERB), entry.meanings.map { it.part })
        assertTrue(entry.meanings.first().definitions.first(), entry.meanings.first().definitions.first().contains("burrowing"))
        assertTrue(entry.meanings.all { it.definitions.isNotEmpty() })
    }

    @Test
    fun `definitions come without their examples`() {
        for (word in listOf("run", "set", "good", "well", "able", "reported speech")) {
            for (definition in lookUp(word).entries.flatMap { it.meanings }.flatMap { it.definitions }) {
                assertFalse(definition, definition.contains("; \""))
                assertEquals(definition.trim(), definition)
                assertTrue(definition.isNotEmpty())
            }
        }
    }

    @Test
    fun `a word it has not got has no entries, and is said to be the word`() {
        val answer = lookUp("uglification")
        assertEquals(emptyList<DictionaryEntry>(), answer.entries)
        assertEquals("uglification", answer.candidate.text)
    }

    @Test
    fun `a word is found however its letters are written`() {
        assertEquals(listOf("Rabbit"), words("Rabbit"))
        assertEquals(listOf("RABBIT"), words("RABBIT"))
        assertEquals(listOf("naïve"), words("naïve"))
        assertEquals("the accent is composed first", listOf("caf\u00E9"), words("cafe\u0301"))
        assertEquals(listOf("mediæval"), words("mediæval"))
        assertEquals(listOf("señor"), words("señor"))
    }

    // Forms

    @Test
    fun `an irregular form shows the word it is a form of`() {
        assertEquals(listOf("run"), words("ran"))
        assertEquals(listOf(PartOfSpeech.VERB), parts("ran", "run"))
        assertEquals(listOf("mouse"), words("mice"))
        assertEquals(listOf(PartOfSpeech.NOUN), parts("mice", "mouse"))
        assertEquals(listOf("child"), words("children"))
        assertEquals(listOf("go"), words("went"))
    }

    @Test
    fun `a word that is also a form of another shows its own meaning first`() {
        assertEquals(listOf("saw", "see"), words("saw"))
        assertEquals(listOf(PartOfSpeech.NOUN, PartOfSpeech.VERB), parts("saw", "saw"))
        assertEquals(listOf(PartOfSpeech.VERB), parts("saw", "see"))
        assertEquals(listOf("lay", "lie"), words("lay"))
        assertEquals(listOf("better", "good", "well"), words("better"))
        assertEquals(listOf("found", "find"), words("found"))
        assertEquals(listOf("building", "build"), words("building"))
    }

    @Test
    fun `two words it may be a form of are both shown, each once`() {
        assertEquals(listOf("leaf", "leave"), words("leaves"))
        assertEquals(listOf("ax", "axis", "axe").toSet(), words("axes").toSet())
    }

    @Test
    fun `a regular ending is taken off`() {
        val forms = mapOf(
            "cards" to "card", "cries" to "cry", "boxes" to "box", "roses" to "rose", "potatoes" to "potato",
            "matches" to "match", "jurymen" to "juryman", "hoped" to "hope", "hopped" to "hop", "hoping" to "hope",
            "hopping" to "hop", "visiting" to "visit", "danced" to "dance", "called" to "call", "replied" to "reply",
            "used" to "use", "curiouser" to "curious", "prettiest" to "pretty", "taller" to "tall", "wider" to "wide",
            "saddest" to "sad", "agreeing" to "agree",
        )
        for ((form, base) in forms) assertEquals(form, base, words(form).last())
    }

    @Test
    fun `a word that only looks like a form of another is not one`() {
        for (word in listOf("alas", "seed", "forest", "liver", "number", "matter", "gas", "bus", "glass", "bed", "king", "hundred")) {
            assertEquals(listOf(word), words(word))
        }
        assertEquals(emptyList<String>(), words("Peter").filter { it == "pet" })
        assertEquals(emptyList<String>(), words("James").filter { it == "jam" })
    }

    @Test
    fun `a base form has its own capitals`() {
        assertEquals(listOf("Londoner"), words("Londoners"))
        assertEquals(listOf("Christmas tree"), words("christmas-trees"))
    }

    // Phrases and hyphens

    @Test
    fun `a phrase is found, and in the plural and the past`() {
        assertEquals(listOf("ice cream"), words("ice cream"))
        assertEquals(listOf("ice cream"), words("ice creams"))
        assertEquals(listOf("give up"), words("gave up"))
        assertEquals(listOf(PartOfSpeech.VERB), parts("gave up", "give up"))
    }

    @Test
    fun `a phrase it has not got gives way to the word that was pressed`() {
        val chapter = "the Rabbit ran away"
        val term = checkNotNull(LookUpTerm.of(chapter, range("Rabbit ran", chapter), range("Rabbit", chapter).location))
        val answer = runBlocking { dictionary.lookUp(term) }
        assertEquals(listOf("Rabbit"), answer.entries.map { it.word })
        assertEquals(range("Rabbit", chapter), answer.candidate.range)
    }

    @Test
    fun `a possessive is looked up without it, and says which letters those were`() {
        val chapter = "the rabbit’s house"
        val term = checkNotNull(LookUpTerm.of(chapter, TextRange(0, chapter.length), range("rabbit", chapter).location))
        val answer = runBlocking { dictionary.lookUp(term) }
        assertEquals(listOf("rabbit"), answer.entries.map { it.word })
        assertEquals(range("rabbit", chapter), answer.candidate.range)
    }

    @Test
    fun `a hyphen the dictionary does without`() {
        assertEquals(listOf("today"), words("to-day"))
        assertEquals(listOf("tea party"), words("tea-party"))
        assertEquals(listOf("guinea pig"), words("guinea-pigs"))
        assertEquals("a hyphen it has is kept", listOf("mother-in-law"), words("mother-in-law"))
    }

    // Function words

    @Test
    fun `the words that hold a sentence together have no entry`() {
        // Helium, information technology, a United Nations agency, an operating
        // room, a tin, arsenic, and the greeting "hi" that "his" would shorten to.
        for (word in listOf("he", "it", "who", "or", "can", "as", "his", "does", "was", "the", "thou", "us", "He", "IT", "tis", "’Tis", "it’s")) {
            assertEquals(word, emptyList<DictionaryEntry>(), lookUp(word).entries)
        }
    }

    @Test
    fun `a word with a meaning of its own keeps it`() {
        for (word in listOf("mine", "like", "past", "round", "being", "need", "whence", "betwixt", "nigh", "one", "not")) {
            assertEquals(word, word, words(word).firstOrNull())
        }
    }

    // Languages

    @Test
    fun `English books, and books that do not say, are the ones it covers`() {
        for (language in listOf("en", "en-GB", "EN_us", "eng", " en ", "", null, "und", "English", "english", "English (UK)", "English-GB")) {
            assertTrue("$language", EnglishDictionary.covers(language))
        }
        for (language in listOf("fr", "de-DE", "enm", "x-klingon", "es", "ang", "French", "français", "Old English", "englisch")) {
            assertFalse(language, EnglishDictionary.covers(language))
        }
    }

    private fun range(words: String, chapter: String) = TextRange(chapter.indexOf(words), words.length)
}
