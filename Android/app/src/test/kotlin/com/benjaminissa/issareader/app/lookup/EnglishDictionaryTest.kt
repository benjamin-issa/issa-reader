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

    /** The first thing the reader is told. */
    private fun first(text: String): String = lookUp(text).entries.first().meanings.first().definitions.first()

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

    @Test
    fun `definitions come without the notes that classify a pronoun`() {
        // "there" was "a location other than here; that place; location,
        // medial pronoun; demonstrative pronoun, location; quantifier: ...".
        for (word in listOf("there", "here", "any", "each", "such", "other", "another", "neither", "many", "everywhere")) {
            for (definition in lookUp(word).entries.flatMap { it.meanings }.flatMap { it.definitions }) {
                assertFalse(definition, Regex("[;:,] (singular|plural|existential|proximal|medial|distal|negative|universal|other)\\b.*pronoun|quantifier[:,]").containsMatchIn(definition))
                assertFalse(definition, definition.last() in ";:,")
            }
        }
        assertEquals("a location other than here; that place", lookUp("there").entries.single().meanings.single { it.part == PartOfSpeech.NOUN }.definitions.single())
        assertEquals("female of domestic cattle", first("cow"))
    }

    // Capitals

    @Test
    fun `a word in lower case is not first an abbreviation or a name`() {
        val firsts = mapOf(
            "cat" to "feline mammal", "same" to "same in identity", "white" to "being of the achromatic color of maximum lightness",
            "ram" to "a tool for driving", "add" to "make an addition", "march" to "the act of marching",
            "sob" to "convulsive gasp", "wed" to "take in marriage", "sun" to "the rays of the sun",
        )
        for ((word, meaning) in firsts) {
            assertEquals(word, words(word).first())
            assertTrue("$word: ${first(word)}", first(word).startsWith(meaning))
        }
    }

    @Test
    fun `a form of a word is that word before it is a name or an abbreviation`() {
        val bases = mapOf(
            "sat" to "sit", "led" to "lead", "windows" to "window", "fed" to "feed", "lent" to "lend", "sung" to "sing", "aids" to "aid", "bade" to "bid",
        )
        for ((form, base) in bases) assertEquals(form, base, words(form).first())
    }

    @Test
    fun `an abbreviation is not what a word in lower case means, and a name may be`() {
        assertEquals(listOf("cat"), words("cat"))
        assertEquals(listOf("lead"), words("led"))
        assertEquals("the day comes after the verb", listOf("sit", "Sat"), words("sat"))
        assertEquals(listOf("same", "Same"), words("same"))
        assertEquals("with nothing else to mean, it is the name", listOf("Christmas"), words("christmas"))
    }

    @Test
    fun `the capitals the page has say which word it is`() {
        assertEquals(listOf("March", "march"), words("March").take(2))
        assertEquals("the month following February and preceding April", first("March"))
        assertEquals(listOf("AIDS", "aid"), words("AIDS"))
        assertEquals(listOf("LED", "lead"), words("LED"))
        // A chapter that opens "THE CAT SAT" is not about X-rays.
        assertEquals("cat", words("CAT").first())
        assertTrue(first("CAT").startsWith("feline mammal"))
        // A word that means itself first keeps doing so at the start of a sentence.
        assertEquals(listOf("father", "Father"), words("Father"))
        assertTrue(first("Father").startsWith("a male parent"))
        assertEquals(listOf("same", "Same"), words("Same"))
        assertEquals(listOf("white", "White"), words("White"))
        assertEquals(listOf("Catholic", "catholic"), words("Catholic"))
    }

    // Parts of speech

    @Test
    fun `the part of speech a word is likeliest to be comes first`() {
        val likeliest = mapOf(
            "go" to PartOfSpeech.VERB, "come" to PartOfSpeech.VERB, "see" to PartOfSpeech.VERB, "take" to PartOfSpeech.VERB,
            "long" to PartOfSpeech.ADJECTIVE, "good" to PartOfSpeech.ADJECTIVE, "old" to PartOfSpeech.ADJECTIVE,
            "well" to PartOfSpeech.ADVERB, "now" to PartOfSpeech.ADVERB, "only" to PartOfSpeech.ADVERB,
            "house" to PartOfSpeech.NOUN, "tree" to PartOfSpeech.NOUN, "fire" to PartOfSpeech.NOUN, "name" to PartOfSpeech.NOUN,
        )
        for ((word, part) in likeliest) assertEquals(word, part, lookUp(word).entries.first().meanings.first().part)
        assertEquals("the rest follow it", listOf(PartOfSpeech.VERB, PartOfSpeech.NOUN), parts("go", "go").take(2))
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
        assertEquals(listOf("going", "go"), words("going"))
        assertEquals(listOf("being", "be"), words("being"))
        assertEquals(listOf("agreed", "agree"), words("agreed"))
        assertEquals(listOf("decreed", "decree"), words("decreed"))
        assertEquals(listOf(PartOfSpeech.VERB), parts("agreed", "agree"))
    }

    @Test
    fun `a form that is also a noun few would meet shows the word it is a form of first`() {
        // A coin of Estonia, a herb, a scarf, the money of Korea, a workforce.
        for ((form, base) in mapOf("sent" to "send", "sang" to "sing", "stole" to "steal", "won" to "win", "men" to "man", "teeth" to "tooth")) {
            assertEquals(listOf(base, form), words(form))
        }
        // An opinion, guardianship, staying power, a record, abuse, a golf course and a game.
        val plurals = mapOf(
            "eyes" to "eye", "hands" to "hand", "legs" to "leg", "minutes" to "minute", "names" to "name", "links" to "link", "cards" to "card",
        )
        for ((form, base) in plurals) assertEquals(listOf(base, form), words(form))
        // A noun with as much to it as that comes first, and so does a gerund.
        for (word in listOf("rose", "ground", "left", "cola", "lei", "data", "shopping", "clothes", "woods", "manners", "spectacles", "words", "news")) assertEquals(word, words(word).first())
    }

    @Test
    fun `two words it may be a form of are both shown, each once`() {
        assertEquals(listOf("leaf", "leave"), words("leaves"))
        assertEquals(listOf("ax", "axis", "axe").toSet(), words("axes").toSet())
    }

    @Test
    fun `a regular ending is taken off`() {
        val forms = mapOf(
            "doors" to "door", "cries" to "cry", "boxes" to "box", "roses" to "rose", "potatoes" to "potato",
            "matches" to "match", "jurymen" to "juryman", "hoped" to "hope", "hopped" to "hop", "hoping" to "hope",
            "hopping" to "hop", "visiting" to "visit", "danced" to "dance", "called" to "call", "replied" to "reply",
            "used" to "use", "curiouser" to "curious", "prettiest" to "pretty", "taller" to "tall", "wider" to "wide",
            "saddest" to "sad", "agreeing" to "agree",
        )
        for ((form, base) in forms) assertEquals(form, base, words(form).last())
    }

    @Test
    fun `a word that only looks like a form of another is not one`() {
        val words = listOf(
            "alas", "seed", "forest", "liver", "number", "matter", "gas", "bus", "glass", "bed", "king", "hundred",
            "need", "speed", "indeed", "evening", "shilling", "species", "genus", "cola", "offer", "dive", "thing", "string",
        )
        for (word in words) {
            assertEquals(listOf(word), words(word))
        }
        assertEquals(emptyList<String>(), words("Peter").filter { it == "pet" })
        assertEquals(emptyList<String>(), words("James").filter { it == "jam" })
        assertEquals("not two of a name", emptyList<String>(), words("Amen"))
    }

    @Test
    fun `a base form has its own capitals`() {
        assertEquals(listOf("Londoner"), words("Londoners"))
        assertEquals(listOf("Christmas tree"), words("christmas-trees"))
        assertEquals(listOf("Christian"), words("Christians"))
        assertEquals(listOf("pole", "Pole"), words("Poles"))
        assertEquals("a name keeps its capitals", listOf("pole"), words("poles"))
    }

    @Test
    fun `and none that only another word written like it has`() {
        val bases = mapOf(
            "sobbed" to "sob", "sobbing" to "sob", "sobs" to "sob", "added" to "add", "adding" to "add", "adds" to "add", "cats" to "cat",
            "marched" to "march", "marching" to "march", "wedded" to "wed", "crowned" to "crown", "mused" to "muse", "moored" to "moor",
            "rammed" to "ram", "damped" to "damp",
        )
        for ((form, base) in bases) {
            val shown = words(form)
            assertTrue("$form: $shown", base in shown && shown.none { it != base && it.lowercase() == base })
        }
    }

    @Test
    fun `a past tense as an old book writes it`() {
        val forms = mapOf("propos’d" to "propose", "call'd" to "call", "apply’d" to "apply", "Walk’d" to "walk", "us’d" to "use")
        for ((form, base) in forms) assertEquals(form, base, words(form).last())
        // "heed" and "weed" are other words.
        for (word in listOf("he’d", "we’d", "I’d", "They’d")) assertEquals(word, emptyList<String>(), words(word))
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
        // Glacial soil, contempt, erbium and an astronomer's angle.
        for (word in listOf("till", "despite", "er", "Ha")) assertEquals(word, emptyList<DictionaryEntry>(), lookUp(word).entries)
        assertEquals("and a form of one of them is still found", listOf("tilled", "till"), words("tilled"))
    }

    // An apostrophe before a word

    @Test
    fun `a word written short is not looked up as what is left of it`() {
        // A printer's measure, a noun, a boxing match, a weave, a seed, the UN.
        for (word in listOf("’em", "'em", "’Em", "’cause", "’bout", "’twill", "’twould", "’til", "’un", "’Tis", "’twas", "’neath", "’im", "’e")) {
            for (chapter in listOf("Let $word go on with it at once.", "She said it was $word.")) {
                val term = checkNotNull(LookUpTerm.of(chapter, TextRange(0, chapter.length), chapter.indexOf(word) + 1))
                val answer = runBlocking { dictionary.lookUp(term) }
                assertEquals(word, emptyList<DictionaryEntry>(), answer.entries)
                assertEquals("it is said of the word as it is written", word, answer.candidate.text)
                assertEquals(TextRange(chapter.indexOf(word), word.length), answer.candidate.range)
            }
        }
        // Printed apart from the word it ends.
        assertEquals(emptyList<DictionaryEntry>(), lookUp("’ll").entries)
        assertEquals(emptyList<DictionaryEntry>(), lookUp("’s").entries)
    }

    @Test
    fun `an apostrophe that leaves the same word, or opens a quotation, does not hide it`() {
        assertEquals(listOf("prentice"), words("’prentice"))
        assertEquals("one it has with its apostrophe", listOf("'hood"), words("'hood"))
        assertEquals(listOf("cat"), words("'cat"))
        assertEquals("a cause in quotation marks is a cause", "cause", words("'cause'").first())
        assertEquals(listOf("rock ’n’ roll"), words("rock ’n’ roll"))
    }

    // Notes

    @Test
    fun `a word with a note's number after it is found, and the number left out`() {
        for ((written, word) in mapOf("lamps1" to "lamp", "dodo¹" to "dodo", "hearth’s12" to "hearth")) {
            for (chapter in listOf("He kept forty $written burning by night.", "He kept $written.")) {
                val term = checkNotNull(LookUpTerm.of(chapter, TextRange(0, chapter.length), chapter.indexOf(written)))
                val answer = runBlocking { dictionary.lookUp(term) }
                assertEquals(word, answer.entries.single().word)
                assertEquals(TextRange(chapter.indexOf(written), written.indexOfAny(charArrayOf('1', '¹', '’'))), answer.candidate.range)
            }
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
