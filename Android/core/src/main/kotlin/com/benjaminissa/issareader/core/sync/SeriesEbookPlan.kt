package com.benjaminissa.issareader.core.sync

import com.benjaminissa.issareader.core.download.BookContentService
import com.benjaminissa.issareader.core.model.Book
import com.benjaminissa.issareader.core.model.BookFormat
import com.benjaminissa.issareader.core.model.isLocal
import java.io.File

/**
 * Which earlier books of a series have their ebooks fetched, unseen, when a
 * book of the series lands on the device (1.12.1): Swift's `SeriesEbookPlan`.
 *
 * A question asked across a series reads the earlier books, and until now
 * the reader had to download each one from the Ask sheet's card first. A
 * book's ebook is small, so when one of the series arrives the earlier ones
 * under [SIZE_LIMIT_BYTES] come with it, kept out of every list a reader
 * reads from ("hidden copies") and shown only under Downloads & storage.
 *
 * Pure: the app hands it the catalogue, what is already on the device and
 * the reader's settings, and does what it says (`AppModel`). Nothing here
 * reads a file or starts a transfer.
 */
object SeriesEbookPlan {
    /**
     * The largest ebook fetched without asking: strictly under 30 MB. Most
     * ebooks are a few megabytes; one with large pictures in it is left to
     * the Ask sheet's card, which names its size.
     */
    const val SIZE_LIMIT_BYTES: Long = 30_000_000

    /**
     * Whether a question across a series could be asked at all, which is the
     * only reason to fetch anything: Ask on, the series switch on, a place
     * that reads more than one book on (on Android, one of the reader's own
     * accounts: Gemini Nano answers about one book), signed in, and allowed
     * by the server to download.
     */
    data class Gate(
        val askOn: Boolean,
        val seriesOn: Boolean,
        val seriesPlaceOn: Boolean,
        val signedIn: Boolean,
        val mayDownload: Boolean,
    ) {
        val isOpen: Boolean get() = askOn && seriesOn && seriesPlaceOn && signedIn && mayDownload
    }

    /** One earlier book whose ebook is to be fetched, and its size. */
    data class Fetch(val book: Book, val number: Int, val bytes: Long)

    /**
     * What to fetch, nearest earlier book first, and whether the network
     * holds it back for now.
     *
     * @property held true when "Download over Wi-Fi only" is on and the
     *   connection is metered: every fetch waits for Wi-Fi, whatever its size.
     */
    data class Plan(val fetches: List<Fetch>, val held: Boolean) {
        val isEmpty: Boolean get() = fetches.isEmpty()

        companion object {
            val none = Plan(emptyList(), held = false)
        }
    }

    /**
     * What to fetch now that [landed] has arrived.
     *
     * @param landedWasHidden whether what arrived was itself a hidden copy:
     *   one never leads to another, or a series would pull itself in book by
     *   book.
     * @param textOnDevice where a book's text is on the device, a hidden copy
     *   included, or null: a book with any text here is not fetched again.
     * @param removedByHand the books whose hidden copy the reader removed
     *   from Downloads & storage, which stay removed.
     * @param planned the books already waiting or being fetched.
     * @param wifiOnly the reader's "Download over Wi-Fi only".
     * @param metered whether the connection now is metered (or Data Saver).
     */
    fun plan(
        landed: Book,
        landedWasHidden: Boolean,
        catalogue: List<Book>,
        gate: Gate,
        textOnDevice: (Book) -> File?,
        removedByHand: Set<String>,
        planned: Set<String> = emptySet(),
        wifiOnly: Boolean,
        metered: Boolean,
    ): Plan {
        if (landedWasHidden || !gate.isOpen || landed.isLocal) return Plan.none
        val earlier = SeriesGroup.earlierBooks(landed, catalogue, textOnDevice)
        val fetches = earlier.missingBooks
            .asSequence()
            .filter { !it.book.isLocal && it.book.uuid !in removedByHand && it.book.uuid !in planned }
            .mapNotNull { entry -> fetchableBytes(entry.book)?.let { Fetch(entry.book, entry.number, it) } }
            .sortedByDescending { it.number }
            .toList()
        if (fetches.isEmpty()) return Plan.none
        return Plan(fetches, held = holds(wifiOnly, metered))
    }

    /**
     * The size of [book]'s ebook when it is one to fetch unseen: the server
     * can serve it, says how big it is, and it is under the limit. Null
     * otherwise, and then nothing is fetched without asking: a book with
     * only a read-along is hundreds of megabytes of audio.
     */
    fun fetchableBytes(book: Book): Long? {
        if (BookFormat.EBOOK !in book.servableFormats) return null
        val bytes = book.ebook?.fileSize ?: return null
        return bytes.takeIf { it in 1 until SIZE_LIMIT_BYTES }
    }

    /**
     * Whether a hidden fetch waits for Wi-Fi: with "Download over Wi-Fi
     * only" on and the connection metered, whatever the size. The rule a
     * download the reader asks for goes by holds only files over 20 MB; this
     * one is not asked for, so it holds every one.
     */
    fun holds(wifiOnly: Boolean, metered: Boolean): Boolean = wifiOnly && metered

    /**
     * The editions on the device a reader can see: [editions] less every
     * hidden copy, and less a book whose only file is one. What the shelf,
     * the Reading tab and the car are made from; reconciliation and Ask go
     * by [editions] itself.
     */
    fun visible(
        editions: Map<String, Set<BookContentService.Format>>,
        hidden: Set<String>,
    ): Map<String, Set<BookContentService.Format>> {
        if (hidden.isEmpty()) return editions
        val ebook = BookContentService.Format.EBOOK
        return editions.mapValues { (bookUuid, formats) -> if (bookUuid in hidden) formats - ebook else formats }.filterValues { it.isNotEmpty() }
    }

    /**
     * The hidden copies no book still needs: none of the downloaded books
     * the reader can see has one of them among its earlier books. What a
     * removal leaves behind once its undo window has closed.
     *
     * @param hidden the books with a hidden copy on the device.
     * @param visible the books downloaded where the reader can see them.
     */
    fun unneeded(hidden: Set<String>, catalogue: List<Book>, visible: Set<String>): Set<String> {
        if (hidden.isEmpty()) return emptySet()
        val needed = HashSet<String>()
        // The hidden copy stands for its number, so the resolution picks it
        // over another copy of the same book number.
        val stand = File("hidden")
        for (book in catalogue) {
            if (book.uuid !in visible) continue
            val earlier = SeriesGroup.earlierBooks(book, catalogue) { if (it.uuid in hidden) stand else null }
            for (entry in earlier.usable) if (entry.book.uuid in hidden) needed += entry.book.uuid
        }
        return hidden - needed
    }
}
