package com.benjaminissa.issareader.core.sync

import com.benjaminissa.issareader.core.fixtureBooks
import com.benjaminissa.issareader.core.model.Book
import com.benjaminissa.issareader.core.model.EbookFormat
import com.benjaminissa.issareader.core.model.LocalCopy
import com.benjaminissa.issareader.core.model.ReadaloudFormat
import com.benjaminissa.issareader.core.model.SeriesMembership
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File
import java.time.Instant

/**
 * Which earlier books' ebooks come with a series book, unseen (1.12.1): the
 * cases of Swift's `SeriesEbookPlanTests`, on the same fixtures. Beta.40's
 * capture has two ebooks either side of the 30 MB line, Pride and Prejudice
 * at 24.8 MB and Treasure Island at 49.5 MB; the tests put them, and books
 * made from them, into one series.
 */
class SeriesEbookPlanTest {
    private val captured = fixtureBooks("v3/books")

    /** Pride and Prejudice: 24,835,567 bytes, under the line. */
    private val under = captured.single { it.ebook?.fileSize == 24_835_567L }

    /** Treasure Island: 49,451,997 bytes, over it. */
    private val over = captured.single { it.ebook?.fileSize == 49_451_997L }

    /** A small ebook of the capture's, 5 MB or less, for the network cases. */
    private val small = captured.first { (it.ebook?.fileSize ?: 0) in 1..5_000_000L && it.uuid != under.uuid }

    private val open = SeriesEbookPlan.Gate(askOn = true, seriesOn = true, seriesPlaceOn = true, signedIn = true, mayDownload = true)

    /** [book], as the given number of one series, under its own uuid so one fixture can stand for several books. */
    private fun numbered(book: Book, position: Double?, uuid: String = "${book.uuid}#$position"): Book =
        book.copy(uuid = uuid, series = listOf(SeriesMembership(uuid = "series-saga", name = "Saga", position = position)))

    private fun plan(
        landed: Book,
        catalogue: List<Book>,
        gate: SeriesEbookPlan.Gate = open,
        onDevice: Set<String> = setOf(landed.uuid),
        removedByHand: Set<String> = emptySet(),
        planned: Set<String> = emptySet(),
        wifiOnly: Boolean = false,
        metered: Boolean = false,
        landedWasHidden: Boolean = false,
    ) = SeriesEbookPlan.plan(
        landed = landed,
        landedWasHidden = landedWasHidden,
        catalogue = catalogue,
        gate = gate,
        textOnDevice = { if (it.uuid in onDevice) File("/tmp/${it.uuid}.epub") else null },
        removedByHand = removedByHand,
        planned = planned,
        wifiOnly = wifiOnly,
        metered = metered,
    )

    @Test
    fun `at the 30 MB line the ebook under it is fetched, and the one over it is not`() {
        val first = numbered(over, 1.0)
        val second = numbered(under, 2.0)
        val third = numbered(small, 3.0)
        val result = plan(third, listOf(first, second, third))
        assertEquals(listOf(second.uuid), result.fetches.map { it.book.uuid })
        assertEquals(24_835_567L, result.fetches.single().bytes)
        assertEquals(2, result.fetches.single().number)
        assertFalse(result.held)
        // And the line itself is not under it.
        assertEquals(null, SeriesEbookPlan.fetchableBytes(under.copy(ebook = under.ebook?.copy(fileSize = 30_000_000))))
        assertEquals(29_999_999L, SeriesEbookPlan.fetchableBytes(under.copy(ebook = under.ebook?.copy(fileSize = 29_999_999))))
    }

    @Test
    fun `an ebook whose size the server does not say is not fetched`() {
        val first = numbered(under.copy(ebook = under.ebook?.copy(fileSize = null)), 1.0)
        val second = numbered(small, 2.0)
        assertTrue(plan(second, listOf(first, second)).isEmpty)
    }

    @Test
    fun `a book with only a read-along is not fetched, and one with both editions has its ebook fetched`() {
        val readAlong = ReadaloudFormat(uuid = "ra", filepath = "book.epub", status = "ALIGNED", fileSize = 4_000_000, identifiers = emptyList())
        val onlyReadAlong = numbered(under.copy(ebook = null, readaloud = readAlong), 1.0)
        val both = numbered(small.copy(readaloud = readAlong), 2.0)
        val landed = numbered(small, 3.0, uuid = "c0ffee00-0000-4000-8000-000000000003")
        val result = plan(landed, listOf(onlyReadAlong, both, landed))
        assertEquals(listOf(both.uuid), result.fetches.map { it.book.uuid })
        assertEquals(small.ebook?.fileSize, result.fetches.single().bytes)
    }

    @Test
    fun `nothing is fetched unless a question across the series could be asked`() {
        val first = numbered(under, 1.0)
        val second = numbered(small, 2.0)
        val catalogue = listOf(first, second)
        assertEquals(1, plan(second, catalogue).fetches.size)
        val closed = listOf(
            open.copy(askOn = false),
            open.copy(seriesOn = false),
            open.copy(seriesPlaceOn = false),
            open.copy(signedIn = false),
            open.copy(mayDownload = false),
        )
        for (gate in closed) assertTrue("$gate", plan(second, catalogue, gate = gate).isEmpty)
    }

    @Test
    fun `with Wi-Fi only on, a metered connection holds even a 5 MB ebook`() {
        val first = numbered(small, 1.0)
        val second = numbered(under, 2.0, uuid = "c0ffee00-0000-4000-8000-000000000002")
        assertTrue((small.ebook?.fileSize ?: 0) <= 5_000_000)
        val held = plan(second, listOf(first, second), wifiOnly = true, metered = true)
        assertEquals(listOf(first.uuid), held.fetches.map { it.book.uuid })
        assertTrue("held, whatever the size", held.held)
        // Wi-Fi only on Wi-Fi, and any network with the switch off, start at once.
        assertFalse(plan(second, listOf(first, second), wifiOnly = true, metered = false).held)
        assertFalse(plan(second, listOf(first, second), wifiOnly = false, metered = true).held)
        assertTrue(SeriesEbookPlan.holds(wifiOnly = true, metered = true))
        assertFalse(SeriesEbookPlan.holds(wifiOnly = false, metered = true))
    }

    @Test
    fun `a book the reader removed by hand stays removed, and one already waiting is not planned twice`() {
        val first = numbered(small, 1.0)
        val second = numbered(under, 2.0)
        val third = numbered(small, 3.0, uuid = "c0ffee00-0000-4000-8000-000000000003")
        val catalogue = listOf(first, second, third)
        assertEquals(listOf(second.uuid, first.uuid), plan(third, catalogue).fetches.map { it.book.uuid })
        assertEquals(listOf(first.uuid), plan(third, catalogue, removedByHand = setOf(second.uuid)).fetches.map { it.book.uuid })
        assertEquals(listOf(second.uuid), plan(third, catalogue, planned = setOf(first.uuid)).fetches.map { it.book.uuid })
    }

    @Test
    fun `whole numbers only, nearest earlier book first`() {
        val prequel = numbered(small, 0.5)
        val first = numbered(small, 1.0, uuid = "c0ffee00-0000-4000-8000-000000000001")
        val novella = numbered(small, 1.5)
        val second = numbered(under, 2.0)
        val third = numbered(small, 3.0, uuid = "c0ffee00-0000-4000-8000-000000000003")
        val fourth = numbered(small, 4.0, uuid = "c0ffee00-0000-4000-8000-000000000004")
        val result = plan(fourth, listOf(prequel, first, novella, second, third, fourth))
        assertEquals(listOf(3, 2, 1), result.fetches.map { it.number })
        assertEquals(listOf(third.uuid, second.uuid, first.uuid), result.fetches.map { it.book.uuid })
    }

    @Test
    fun `a book already on the device, one from the reader's files, and a hidden copy landing fetch nothing`() {
        val first = numbered(small, 1.0)
        val second = numbered(under, 2.0)
        val catalogue = listOf(first, second)
        assertTrue("already here", plan(second, catalogue, onDevice = setOf(first.uuid, second.uuid)).isEmpty)
        assertTrue("a hidden copy never leads to another", plan(second, catalogue, landedWasHidden = true).isEmpty)
        val local = first.copy(localCopy = LocalCopy(fileName = "saga-1.epub", fingerprint = "f", byteCount = 1, importedAt = Instant.EPOCH))
        assertTrue("the reader's own file", plan(second, listOf(local, second)).isEmpty)
    }

    @Test
    fun `a hidden copy goes once no downloaded book the reader can see needs it`() {
        val first = numbered(small, 1.0)
        val second = numbered(under, 2.0)
        val third = numbered(small, 3.0, uuid = "c0ffee00-0000-4000-8000-000000000003")
        val other = small.copy(uuid = "c0ffee00-0000-4000-8000-0000000000aa", series = emptyList())
        val catalogue = listOf(first, second, third, other)
        val hidden = setOf(first.uuid, second.uuid)
        assertEquals("book 3 needs both", emptySet<String>(), SeriesEbookPlan.unneeded(hidden, catalogue, visible = setOf(third.uuid)))
        assertEquals("book 2 needs book 1 only", setOf(second.uuid), SeriesEbookPlan.unneeded(setOf(first.uuid, second.uuid), catalogue, visible = setOf(second.uuid)))
        assertEquals("nothing of the series is left", hidden, SeriesEbookPlan.unneeded(hidden, catalogue, visible = setOf(other.uuid)))
        assertEquals(emptySet<String>(), SeriesEbookPlan.unneeded(emptySet(), catalogue, visible = setOf(third.uuid)))
    }

    @Test
    fun `a missing ebook the server lost is not fetched`() {
        val lost = numbered(under.copy(ebook = under.ebook?.copy(missing = true)), 1.0)
        val second = numbered(small, 2.0)
        assertTrue(plan(second, listOf(lost, second)).isEmpty)
        assertEquals(null, SeriesEbookPlan.fetchableBytes(lost))
        assertEquals(null, SeriesEbookPlan.fetchableBytes(under.copy(ebook = EbookFormat(uuid = "e", fileSize = 0, identifiers = emptyList()))))
    }
}
