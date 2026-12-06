package com.benjaminissa.issareader.core.sync

import com.benjaminissa.issareader.core.IssaJson
import com.benjaminissa.issareader.core.bookJson
import com.benjaminissa.issareader.core.decodeBook
import com.benjaminissa.issareader.core.jsonOf
import com.benjaminissa.issareader.core.model.Book
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

/**
 * Series Ask resolution and Storyteller 3.x position decoding. Ported from
 * `SeriesAskResolutionTests.swift`.
 */
class SeriesAskResolutionTest {
    private val dummyUrl = File("/tmp/book.epub")

    /** One membership as a test writes it: the series' uuid (its name's, when absent), name, position and whether it is featured. */
    private data class Membership(val uuid: String?, val name: String, val position: Any?, val featured: Boolean?)

    private fun makeBook(
        uuid: String,
        title: String = "A Novel",
        authors: List<String> = listOf("Elena Vance"),
        language: String? = "en",
        series: List<Membership> = emptyList(),
        hasEbook: Boolean = true,
        hasAudiobook: Boolean = false,
        timestampSeconds: Long? = null,
    ): Book {
        val json = bookJson(uuid = uuid, title = title)
        json["authors"] = authors.mapIndexed { index, name -> mapOf("uuid" to "author-$index-$name", "name" to name) }
        json["series"] = series.map { entry ->
            val row = mutableMapOf<String, Any?>(
                "uuid" to (entry.uuid ?: "series-${entry.name.lowercase()}"),
                "name" to entry.name,
            )
            if (entry.position != null) row["position"] = entry.position
            if (entry.featured != null) row["featured"] = entry.featured
            row
        }
        if (hasEbook) json["ebook"] = mapOf("uuid" to "ebook-$uuid", "filepath" to "$uuid.epub", "identifiers" to emptyList<Any>())
        if (hasAudiobook) json["audiobook"] = mapOf("uuid" to "audio-$uuid", "filepath" to "$uuid.m4b", "identifiers" to emptyList<Any>())
        if (language != null) json["language"] = language
        if (timestampSeconds != null) {
            json["position"] = mapOf(
                "timestamp" to timestampSeconds * 1000,
                "locator" to mapOf("href" to "ch1.xhtml", "type" to "application/xhtml+xml"),
            )
        }
        return decodeBook(json)
    }

    private fun saga(position: Any?): List<Membership> = listOf(Membership(null, "Saga", position, null))

    /** Storyteller 3.x string series positions decode cleanly without dropping the book. */
    @Test
    fun decodesStringPositions() {
        val b1 = makeBook(uuid = "b1", series = saga("1"))
        val b15 = makeBook(uuid = "b15", series = saga(" 1.5 "))
        val bad = makeBook(uuid = "bad", series = saga("prologue"))
        assertEquals(1.0, b1.primarySeries?.position)
        assertEquals(1.5, b15.primarySeries?.position)
        assertNull(bad.series.first().position)
    }

    /**
     * Android's own, beside [decodesStringPositions]: the catalogue is decoded
     * a row at a time from parsed JSON and a single book from text, and both
     * have to keep a book whose position is no number. Before the tolerant
     * decode, each of these lost the whole row.
     */
    @Test
    fun aPositionThatIsNoNumberNeverCostsTheBook() {
        for (position in listOf<Any>("prologue", "", "NaN", "Infinity", "1f", true, mapOf("n" to 1), listOf(1))) {
            val json = bookJson(uuid = "u", title = "A Novel")
            json["series"] = listOf(mapOf("uuid" to "s", "name" to "Saga", "position" to position))
            val element = jsonOf(json)
            val fromTree = IssaJson.decodeFromJsonElement(Book.serializer(), element)
            val fromText = IssaJson.decodeFromString(Book.serializer(), element.toString())
            assertEquals("Saga", fromTree.series.single().name)
            assertNull("$position", fromTree.series.single().position)
            assertNull("$position", fromText.series.single().position)
        }
        // A number is still a number either way it is written, and is written
        // back as one; no position is written as no key at all.
        val numbered = makeBook(uuid = "n", series = saga("2"))
        val encoded = IssaJson.encodeToString(Book.serializer(), numbered)
        assertTrue(encoded, "\"position\":2.0" in encoded)
        val unnumbered = IssaJson.encodeToString(Book.serializer(), makeBook(uuid = "x", series = saga(null)))
        assertTrue(unnumbered, "\"position\"" !in unnumbered)
    }

    /** Includes whole numbers 1..<N and skips prequels (< 1) and decimal novellas. */
    @Test
    fun wholeNumbersOnlySkipsPrequelsAndNovellas() {
        val prequel0 = makeBook(uuid = "p0", series = saga(0.0))
        val prequel01 = makeBook(uuid = "p01", series = saga(0.1))
        val prequel02 = makeBook(uuid = "p02", series = saga(0.2))
        val book1 = makeBook(uuid = "b1", series = saga(1.0))
        val novella15 = makeBook(uuid = "b15", series = saga(1.5))
        val book2 = makeBook(uuid = "b2", series = saga(2.0))
        val novella25 = makeBook(uuid = "b25", series = saga(2.5))
        val book3 = makeBook(uuid = "b3", series = saga(3.0))
        val book4 = makeBook(uuid = "b4", series = saga(4.0))
        val unnumbered = makeBook(uuid = "bx", series = saga(null))

        val catalogue = listOf(prequel0, prequel01, prequel02, book1, novella15, book2, novella25, book3, book4, unnumbered)
        val resolved = SeriesGroup.earlierBooks(book3, catalogue) { dummyUrl }

        assertEquals(3, resolved.currentNumber)
        assertEquals(listOf("b1", "b2"), resolved.usable.map { it.book.uuid })
        assertEquals(listOf(1, 2), resolved.usable.map { it.number })
        assertTrue(resolved.missing.isEmpty())

        // Reading a fractional novella, book 1, or a prequel returns nothing.
        assertTrue(SeriesGroup.earlierBooks(novella25, catalogue) { dummyUrl }.usable.isEmpty())
        assertTrue(SeriesGroup.earlierBooks(book1, catalogue) { dummyUrl }.usable.isEmpty())
        assertTrue(SeriesGroup.earlierBooks(prequel02, catalogue) { dummyUrl }.usable.isEmpty())
    }

    /** Separates downloaded usable volumes from missing undownloaded volumes and skips audiobook-only siblings. */
    @Test
    fun separatesDownloadedAndMissing() {
        val b1 = makeBook(uuid = "b1", series = saga(1))
        val b2 = makeBook(uuid = "b2", series = saga(2))
        val b3AudioOnly = makeBook(uuid = "b3", series = saga(3), hasEbook = false, hasAudiobook = true)
        val b4 = makeBook(uuid = "b4", series = saga(4))

        val downloaded = setOf("b1", "b4")
        val resolved = SeriesGroup.earlierBooks(b4, listOf(b1, b2, b3AudioOnly, b4)) {
            if (it.uuid in downloaded) dummyUrl else null
        }

        assertEquals(listOf(1), resolved.usable.map { it.number })
        // b3 is audiobook-only, so it is never claimed as "not downloaded".
        assertEquals(listOf(2), resolved.missing)
        assertEquals(listOf("b2"), resolved.missingBooks.map { it.book.uuid })
    }

    /** Deduplicates duplicate positions preferring downloaded then most recently read. */
    @Test
    fun deduplicatesDuplicatePositions() {
        val b1Old = makeBook(uuid = "b1-old", series = saga(1), timestampSeconds = 100)
        val b1Downloaded = makeBook(uuid = "b1-dl", series = saga(1), timestampSeconds = 50)
        val b2 = makeBook(uuid = "b2", series = saga(2))

        val resolved = SeriesGroup.earlierBooks(b2, listOf(b1Old, b1Downloaded, b2)) {
            if (it.uuid == "b1-dl" || it.uuid == "b2") dummyUrl else null
        }
        assertEquals(listOf("b1-dl"), resolved.usable.map { it.book.uuid })
        assertTrue(resolved.missing.isEmpty())
    }

    /**
     * Android's own, beside [deduplicatesDuplicatePositions], which the
     * download alone decides: with neither copy downloaded, and with both, the
     * copy read most recently is the one kept, wherever it sits in the
     * catalogue.
     */
    @Test
    fun aTieOnDownloadGoesToTheCopyReadMostRecently() {
        val older = makeBook(uuid = "b1-older", series = saga(1), timestampSeconds = 50)
        val newer = makeBook(uuid = "b1-newer", series = saga(1), timestampSeconds = 100)
        val unread = makeBook(uuid = "b1-unread", series = saga(1))
        val b2 = makeBook(uuid = "b2", series = saga(2))

        for (catalogue in listOf(listOf(older, newer, unread, b2), listOf(unread, newer, older, b2), listOf(newer, unread, older, b2))) {
            val neither = SeriesGroup.earlierBooks(b2, catalogue) { null }
            assertEquals(listOf("b1-newer"), neither.missingBooks.map { it.book.uuid })
            val both = SeriesGroup.earlierBooks(b2, catalogue) { dummyUrl }
            assertEquals(listOf("b1-newer"), both.usable.map { it.book.uuid })
        }
    }

    /** Prefers featured series, matches by server UUID or name+author, and skips unrelated same-name series. */
    @Test
    fun seriesIdentityAndFeaturedPreference() {
        val cycle1 = makeBook(
            uuid = "m1", authors = listOf("Author A"), language = "en-US",
            series = listOf(Membership("uuid-universe", "Grand Cycle", 2, false), Membership("uuid-iron", "Iron Crown", 1, true)),
        )
        val cycle1Fr = makeBook(
            uuid = "m1-fr", authors = listOf("Author A"), language = "fr",
            series = listOf(Membership("uuid-iron", "Iron Crown", 1, true)),
        )
        val sister1 = makeBook(
            uuid = "s1", authors = listOf("Author A"), language = "en",
            series = listOf(Membership("uuid-universe", "Grand Cycle", 1, false), Membership("uuid-amber", "Amber Sea", 1, true)),
        )
        val unrelatedSameName = makeBook(
            uuid = "other-1", authors = listOf("Different Author"), language = "en",
            series = listOf(Membership("uuid-other", "Iron Crown", 1, true)),
        )
        val duplicateRowBook = makeBook(
            uuid = "m2-dup", authors = listOf("Author A"), language = "en",
            series = listOf(Membership("uuid-iron", "Iron Crown", null, false), Membership("uuid-iron", "Iron Crown", 2, true)),
        )
        val cycle3 = makeBook(
            uuid = "m3", authors = listOf("Author A"), language = "en",
            series = listOf(Membership("uuid-universe", "Grand Cycle", 5, false), Membership("uuid-iron", "Iron Crown", 3, true)),
        )

        val resolved = SeriesGroup.earlierBooks(
            cycle3, listOf(cycle1Fr, sister1, unrelatedSameName, cycle1, duplicateRowBook, cycle3),
        ) { dummyUrl }

        assertEquals(3, resolved.currentNumber)
        assertEquals(listOf("m1", "m2-dup"), resolved.usable.map { it.book.uuid })
    }
}
