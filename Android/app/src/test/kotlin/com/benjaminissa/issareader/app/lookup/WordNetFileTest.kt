package com.benjaminissa.issareader.app.lookup

import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.File
import java.io.IOException
import java.util.concurrent.atomic.AtomicInteger

/**
 * The dictionary's file: every word of it can be found, at the edges of the
 * file and of each block above all, and a damaged one finds nothing.
 */
class WordNetFileTest {
    @get:Rule val folder = TemporaryFolder()

    private fun <T> shipped(body: (WordNetIndex, WordNetFile) -> T): T = dictionaryBytes(shippedDictionary).use { bytes ->
        val index = WordNetIndex.read(bytes)
        body(index, WordNetFile(bytes, index))
    }

    @Test
    fun `the first and last word of the file and of every block are found`() = shipped { index, file ->
        assertTrue("${index.wordBlocks.size} blocks", index.wordBlocks.size > 100)
        for (block in index.wordBlocks) {
            val words = file.words(block).toList()
            for ((word, record) in listOf(words.first(), words[words.size / 2], words.last())) {
                val found = file.record(word)
                assertNotNull(word, found)
                assertEquals(word, record, found)
            }
        }
    }

    @Test
    fun `the words are in order from one end to the other, and all of them there`() = shipped { index, file ->
        var before = ""
        var count = 0
        for ((word, record) in index.wordBlocks.asSequence().flatMap(file::words)) {
            assertTrue("“$word” after “$before”", word > before)
            assertTrue("“$word” has neither a meaning nor a base form", record.spellings.isNotEmpty() || record.bases.isNotEmpty())
            before = word
            count += 1
        }
        assertEquals(131_142, count)
    }

    @Test
    fun `each way a word is written keeps its own meanings, and no other word's`() = shipped { index, file ->
        for ((word, record) in index.wordBlocks.asSequence().flatMap(file::words)) {
            for (spelling in record.spellings) {
                assertEquals(word, spelling.written.lowercase())
                assertTrue(word, spelling.senses.isNotEmpty() && spelling.senses.values.all { it.isNotEmpty() })
            }
            assertEquals(word, record.spellings.size, record.spellings.distinctBy { it.written }.size)
        }
        fun written(word: String) = file.record(word)?.spellings?.map { it.written }
        // The first, a middle one and the last of the ways a word is written
        // are read as they were packed, and so are the base forms beside them.
        assertEquals(listOf("RAM", "Ram", "ram"), written("ram"))
        assertEquals(listOf("cat"), file.record("cat")?.spellings?.filter { PartOfSpeech.VERB in it.senses }?.map { it.written })
        assertEquals(listOf(PartOfSpeech.VERB to "sit"), file.record("sat")?.bases)
        assertEquals(listOf("Sat"), written("sat"))
        assertEquals(emptyList<String>(), written("ran"))
        assertEquals(listOf(PartOfSpeech.VERB to "run"), file.record("ran")?.bases)
    }

    @Test
    fun `a word before the first, after the last or between two is not found`() = shipped { index, file ->
        val first = file.words(index.wordBlocks.first()).first().first
        val last = file.words(index.wordBlocks.last()).last().first
        assertNull(file.record("\u0001"))
        assertNull(file.record(""))
        assertNull(file.record("$first\u0001"))
        assertNull(file.record("$last\u0001"))
        assertNull(file.record("\uFFFF"))
        // Just past a block's last word, which is before the next one's first.
        for (block in index.wordBlocks) assertNull(file.record(file.words(block).last().first + "\u0001"))
    }

    @Test
    fun `every definition a word names is there, the first and last of a block among them`() = shipped { index, file ->
        val numbers = index.wordBlocks.asSequence().flatMap(file::words).flatMap { (_, record) -> record.spellings.flatMap { it.senses.values.flatten() } }.toSet()
        assertEquals("every definition is some word's", (0..<107_535).toSet(), numbers)
        for (number in listOf(0, 1, 191, 192, 193, 383, 384, 107_534)) {
            assertTrue("$number", file.definition(number).isNotBlank())
        }
        assertEquals("that which is perceived or known or inferred to have its own distinct existence (living or nonliving)", file.definition(0))
    }

    // Damage

    private fun lookUp(file: File, word: String = "rabbit"): List<DictionaryEntry> = runBlocking { dictionary(file).lookUp(termFor(word)).entries }

    private fun damaged(change: (ByteArray) -> ByteArray): File =
        folder.newFile().apply { writeBytes(change(shippedDictionary.readBytes())) }

    @Test
    fun `a file cut short finds nothing`() {
        for (length in listOf(0, 3, 4, 31, 32, 33, 2_000, 20_000)) {
            assertEquals("$length bytes", emptyList<DictionaryEntry>(), lookUp(damaged { it.copyOf(length) }))
        }
        // All the words, and the definitions missing.
        assertEquals(emptyList<DictionaryEntry>(), lookUp(damaged { it.copyOf(it.size / 2) }))
    }

    @Test
    fun `a file that is something else finds nothing`() {
        assertEquals(emptyList<DictionaryEntry>(), lookUp(folder.newFile().apply { writeText("not a dictionary at all, but long enough to have a header") }))
        assertEquals(emptyList<DictionaryEntry>(), lookUp(damaged { ByteArray(it.size) }))
        assertEquals(emptyList<DictionaryEntry>(), lookUp(damaged { it.reversedArray() }))
    }

    /**
     * One wrong byte anywhere: in the header or the index nothing is found,
     * and in a block nothing or the right answer, never a wrong one and never
     * an exception.
     */
    @Test
    fun `one wrong byte never gives a wrong definition`() {
        val right = lookUp(shippedDictionary)
        assertEquals(1, right.size)
        val whole = shippedDictionary.readBytes()
        val copy = folder.newFile()
        copy.writeBytes(whole)
        var nothing = 0
        val places = (0 until 32) + (32 until whole.size step 9_973)
        for (place in places) {
            java.io.RandomAccessFile(copy, "rw").use { it.seek(place.toLong()); it.write(whole[place].toInt() xor 0x55) }
            val found = lookUp(copy)
            if (found.isEmpty()) nothing += 1 else assertEquals("byte $place", right, found)
            if (place < 32) assertEquals("byte $place of the header", emptyList<DictionaryEntry>(), found)
            java.io.RandomAccessFile(copy, "rw").use { it.seek(place.toLong()); it.write(whole[place].toInt()) }
        }
        assertTrue("$nothing of ${places.size}", nothing >= 32)
        assertEquals("the copy was put right each time", right, lookUp(copy))
    }

    @Test
    fun `each word block damaged in turn takes only its own words with it`() {
        val block = shipped { index, _ -> checkNotNull(index.wordBlock("rabbit")) }
        val file = damaged { bytes -> bytes.also { it[(block.at + block.packed / 2).toInt()] = (it[(block.at + block.packed / 2).toInt()].toInt() xor 0x55).toByte() } }
        assertEquals(emptyList<DictionaryEntry>(), lookUp(file, "rabbit"))
        assertEquals(listOf("house"), lookUp(file, "house").map { it.word })
    }

    @Test
    fun `a file that will not open finds nothing, and is asked for again next time`() {
        val opened = AtomicInteger()
        val dictionary = EnglishDictionary(Dispatchers.Unconfined) {
            if (opened.incrementAndGet() == 1) throw IOException("no such asset")
            dictionaryBytes(shippedDictionary)
        }
        runBlocking {
            assertEquals(emptyList<DictionaryEntry>(), dictionary.lookUp(termFor("rabbit")).entries)
            assertEquals(listOf("rabbit"), dictionary.lookUp(termFor("rabbit")).entries.map { it.word })
        }
    }

    // Reading

    @Test
    fun `the file is shut after every look-up`() {
        var shut = 0
        val dictionary = EnglishDictionary(Dispatchers.Unconfined) {
            val file = java.io.RandomAccessFile(shippedDictionary, "r")
            DictionaryBytes(file.channel, 0, file.length()) {
                file.close()
                shut += 1
            }
        }
        runBlocking { for (word in listOf("rabbit", "uglification", "he")) dictionary.lookUp(termFor(word)) }
        assertEquals(3, shut)
    }

    @Test
    fun `look-ups at once do not take each other's bytes`() {
        val words = listOf("rabbit", "house", "ran", "better", "ice cream", "zebra", "'hood", "run", "set", "aardvark")
        val dictionary = EnglishDictionary { dictionaryBytes(shippedDictionary) }
        runBlocking {
            val alone = words.map { dictionary.lookUp(termFor(it)) }
            repeat(20) {
                assertEquals(alone, words.map { async(Dispatchers.Default) { dictionary.lookUp(termFor(it)) } }.awaitAll())
            }
        }
    }

    /**
     * How long a look-up takes here, printed for the record. The bound is for
     * a look-up that has begun to read the whole file, not for a slow machine.
     */
    @Test
    fun `a look-up reads little of the file`() {
        val words = listOf("rabbit", "run", "set", "better", "uglification", "ice creams", "guinea-pigs", "break")
        val first = System.nanoTime()
        val dictionary = dictionary()
        runBlocking { dictionary.lookUp(termFor("rabbit")) }
        println("look-up: the first, with the index, ${(System.nanoTime() - first) / 1_000} µs")
        runBlocking { repeat(50) { for (word in words) dictionary.lookUp(termFor(word)) } }
        for (word in words) {
            val start = System.nanoTime()
            runBlocking { repeat(20) { dictionary.lookUp(termFor(word)) } }
            val each = (System.nanoTime() - start) / 20 / 1_000
            println("look-up: “$word” $each µs")
            assertTrue("“$word” took $each µs", each < 100_000)
        }
    }
}
