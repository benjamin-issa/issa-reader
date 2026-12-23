package com.benjaminissa.issareader.app.lookup

import android.content.Context
import java.io.Closeable
import java.io.FileInputStream
import java.io.IOException
import java.nio.ByteBuffer
import java.nio.channels.FileChannel
import java.util.zip.CRC32
import java.util.zip.Inflater

/**
 * The parts of speech WordNet has, in the order the dictionary file has them,
 * with the bit each has there.
 */
enum class PartOfSpeech(internal val bit: Int, val title: String) {
    NOUN(1, "noun"),
    VERB(2, "verb"),
    ADJECTIVE(4, "adjective"),
    ADVERB(8, "adverb"),
}

/**
 * The dictionary file's bytes, wherever they are: inside the APK, where they
 * lie uncompressed at an offset, or a file of their own in a test.
 *
 * Read by position and never from where a last read stopped, so two look-ups
 * at once cannot take each other's bytes.
 */
internal class DictionaryBytes(
    private val channel: FileChannel,
    private val start: Long,
    private val length: Long,
    private val owner: Closeable,
) : Closeable {
    fun read(at: Long, count: Int): ByteBuffer {
        if (at < 0 || count < 0 || at + count > length) throw IOException("outside the file")
        val buffer = ByteBuffer.allocate(count)
        while (buffer.hasRemaining()) {
            if (channel.read(buffer, start + at + buffer.position()) < 0) throw IOException("the file ends early")
        }
        buffer.flip()
        return buffer
    }

    override fun close() = owner.close()

    companion object {
        const val ASSET = "Dictionary/english-wordnet-2026.dict"

        /**
         * The dictionary in the app's assets. `openFd` answers only for an
         * asset the APK holds uncompressed, which `noCompress` in
         * `build.gradle.kts` sees to for `.dict`.
         *
         * The channel is made on the APK's own descriptor rather than taken
         * from `createInputStream()`: that one's channel is counted from the
         * asset's start on some versions of Android and from the APK's on
         * others, and this counts from the APK's.
         */
        fun bundled(context: Context): DictionaryBytes {
            val asset = context.assets.openFd(ASSET)
            return DictionaryBytes(FileInputStream(asset.fileDescriptor).channel, asset.startOffset, asset.length, asset)
        }
    }
}

/**
 * Where everything is in the dictionary file: the few kilobytes at its start,
 * read once. The format is written down in
 * `Tools/scripts/make-english-dictionary.py`, which writes the file.
 */
internal class WordNetIndex private constructor(
    private val glossesPerBlock: Int,
    private val firstWords: List<String>,
    val wordBlocks: List<Block>,
    private val glossBlocks: List<Block>,
) {
    class Block(val at: Long, val packed: Int, val unpacked: Int)

    /** The one block that could hold [word], or null where it sorts before them all. */
    fun wordBlock(word: String): Block? {
        val found = firstWords.binarySearch(word)
        return wordBlocks.getOrNull(if (found >= 0) found else -found - 2)
    }

    /** The block definition [number] is in, and which one it is there. */
    fun glossBlock(number: Int): Pair<Block, Int> = glossBlocks[number / glossesPerBlock] to number % glossesPerBlock

    companion object {
        private const val MAGIC = 0x49574E44
        private const val VERSION = 2
        private const val HEADER_LENGTH = 28
        private const val LONGEST_INDEX = 1 shl 20

        /** @throws IOException for a file that is not the dictionary, or not all of it. */
        fun read(bytes: DictionaryBytes): WordNetIndex {
            val header = bytes.read(0, HEADER_LENGTH + 4)
            if (header.getInt() != MAGIC || header.getShort().toInt() != VERSION) throw IOException("not the dictionary")
            header.position(header.position() + 2 + 4 + 4)
            val glossesPerBlock = header.unsignedShort()
            val wordBlocks = header.unsignedShort()
            val glossBlocks = header.unsignedShort()
            header.unsignedShort()
            val length = header.getInt()
            val checksum = header.getInt().toLong() and 0xFFFFFFFFL
            if (length !in 0..LONGEST_INDEX) throw IOException("the index is damaged")
            val index = bytes.read(HEADER_LENGTH + 4L, length)
            val crc = CRC32().apply {
                update(header.array(), 0, HEADER_LENGTH)
                update(index.array(), 0, length)
            }
            // From here the counts and offsets are the ones that were written.
            if (crc.value != checksum) throw IOException("the index is damaged")
            val firstWords = ArrayList<String>(wordBlocks)
            val words = List(wordBlocks) {
                index.block().also { firstWords += index.ascii(index.unsignedByte()) }
            }
            return WordNetIndex(glossesPerBlock, firstWords, words, List(glossBlocks) { index.block() })
        }

        private fun ByteBuffer.block() = Block(getInt().toLong() and 0xFFFFFFFFL, getInt(), getInt())
    }
}

/**
 * The dictionary, opened for one look-up. Blocks it has unpacked are kept
 * until then: a word's base form is usually in the block the word is in, and
 * its senses near each other.
 */
internal class WordNetFile(private val bytes: DictionaryBytes, private val index: WordNetIndex) {
    /**
     * What the file says of one word.
     *
     * @property spellings the ways it is written, in WordNet's order: "march"
     *   is a walk and "March" a month. Empty for a word that is only a form of
     *   another, like "ran".
     * @property bases the irregular forms it may be: "saw" is a form of the
     *   verb "see".
     */
    data class Record(val spellings: List<Spelling>, val bases: List<Pair<PartOfSpeech, String>>) {
        /** The parts of speech it is, however it is written. */
        val parts: Set<PartOfSpeech> get() = spellings.flatMapTo(LinkedHashSet()) { it.senses.keys }
    }

    /**
     * One way a word is written, and what it means written so.
     *
     * @property written the word with its capitals: "Londoner".
     * @property senses the numbers of its definitions, commonest first.
     */
    data class Spelling(val written: String, val senses: Map<PartOfSpeech, List<Int>>)

    private val blocks = HashMap<Long, ByteArray>()

    /** The record for a word spelled as the file spells them: lower case, no accents. */
    fun record(word: String): Record? {
        for ((current, record) in words(index.wordBlock(word) ?: return null)) {
            if (current == word) return record
            if (current > word) return null
        }
        return null
    }

    /** The words of a block in order, each read as it is reached. */
    fun words(block: WordNetIndex.Block): Sequence<Pair<String, Record>> = sequence {
        val entries = ByteBuffer.wrap(unpack(block))
        var current = ""
        while (entries.hasRemaining()) {
            val shared = entries.unsignedByte()
            current = current.substring(0, shared) + entries.ascii(entries.unsignedByte())
            yield(current to record(current, entries))
        }
    }

    private fun record(word: String, block: ByteBuffer): Record {
        val spellings = mutableListOf<Spelling>()
        val bases = mutableListOf<Pair<PartOfSpeech, String>>()
        do {
            val flags = block.unsignedByte()
            val spelling = spelling(word, flags, block)
            if (spelling.senses.isNotEmpty()) spellings += spelling
            if (flags and IRREGULAR != 0) {
                repeat(block.unsignedByte()) {
                    val bit = block.unsignedByte()
                    bases += PartOfSpeech.entries.first { it.bit == bit } to block.ascii(block.unsignedByte())
                }
            }
        } while (flags and ANOTHER_SPELLING != 0)
        return Record(spellings, bases)
    }

    private fun spelling(word: String, flags: Int, block: ByteBuffer): Spelling {
        val capitals = if (flags and CAPITALS != 0) block.varint() else 0L
        val senses = LinkedHashMap<PartOfSpeech, List<Int>>()
        for (part in PartOfSpeech.entries) {
            if (flags and part.bit != 0) senses[part] = List(block.unsignedByte()) { block.varint().toInt() }
        }
        val written = if (capitals == 0L) {
            word
        } else {
            String(CharArray(word.length) { if (it < 63 && capitals shr it and 1L != 0L) word[it].uppercaseChar() else word[it] })
        }
        return Spelling(written, senses)
    }

    fun definition(number: Int): String {
        val (at, place) = index.glossBlock(number)
        val block = ByteBuffer.wrap(unpack(at))
        repeat(place) { block.skip(block.varint().toInt()) }
        val length = block.varint().toInt()
        val start = block.position()
        block.skip(length)
        return String(block.array(), start, length, Charsets.UTF_8)
    }

    /** Each block is a zlib stream, whose own checksum says whether it is the one that was written. */
    private fun unpack(block: WordNetIndex.Block): ByteArray = blocks.getOrPut(block.at) {
        val inflater = Inflater()
        try {
            inflater.setInput(bytes.read(block.at, block.packed).array())
            // A byte to spare, so that the stream is never left waiting for
            // room at its end with its checksum still to be read.
            val out = ByteArray(block.unpacked + 1)
            var filled = 0
            while (!inflater.finished()) {
                val count = inflater.inflate(out, filled, out.size - filled)
                if (count == 0 && !inflater.finished()) throw IOException("a block is damaged")
                filled += count
            }
            if (filled != block.unpacked) throw IOException("a block is damaged")
            out.copyOf(filled)
        } finally {
            inflater.end()
        }
    }

    private companion object {
        const val IRREGULAR = 16
        const val CAPITALS = 32
        const val ANOTHER_SPELLING = 64
    }
}

private fun ByteBuffer.unsignedByte(): Int = get().toInt() and 0xFF

private fun ByteBuffer.unsignedShort(): Int = getShort().toInt() and 0xFFFF

private fun ByteBuffer.ascii(length: Int): String {
    val raw = ByteArray(length)
    get(raw)
    return String(raw, Charsets.US_ASCII)
}

private fun ByteBuffer.skip(count: Int) {
    position(position() + count)
}

/** Seven bits to a byte, the lowest first, the top bit saying there are more. */
private fun ByteBuffer.varint(): Long {
    var value = 0L
    var shift = 0
    while (true) {
        val next = unsignedByte()
        value = value or ((next and 0x7F).toLong() shl shift)
        if (next and 0x80 == 0) return value
        shift += 7
        if (shift > 63) throw IOException("a number is damaged")
    }
}
