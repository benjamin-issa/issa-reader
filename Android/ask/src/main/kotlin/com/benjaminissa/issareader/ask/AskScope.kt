package com.benjaminissa.issareader.ask

/** How a bounded read treats a book's front and back matter. */
enum class ParatextPolicy {
    /**
     * The open book: classified paratext is skipped when the reader's
     * Settings switch says so.
     */
    READER_SETTING,

    /**
     * A finished earlier volume of a series: classified paratext is always
     * skipped, whatever Settings says, and a book that has no classification
     * is not read at all.
     */
    FORCED,
}

/**
 * What a question may read: the book that is open, up to the reader's place,
 * and any earlier whole-number books of its series that are on the device,
 * oldest first.
 *
 * Captured by value on the main thread when a question is asked, so neither
 * turning pages nor a catalogue sync can widen what a running question or its
 * follow-ups are allowed to see.
 *
 * An earlier volume is always bounded at [ReadingBoundary.END_OF_BOOK] with
 * [ParatextPolicy.FORCED], so its classified introductions and its preview of
 * the next book never leak, even when the reader has turned the Settings
 * switch off.
 *
 * @param current the open book. Whatever policy it was built with, it is read
 *   under the reader's setting.
 * @param earlier the earlier volumes, in any order. The open book itself, a
 *   book named twice, one with no number, and one numbered at or after the
 *   open book are left out; the rest are kept oldest first.
 * @param missingNumbers the earlier whole-number books in the library that
 *   were not searched — not on the device, or not opened or classified — which
 *   the footer names.
 */
class AskScope(
    current: Volume,
    earlier: List<Volume> = emptyList(),
    missingNumbers: List<Int> = emptyList(),
) {
    /** One book of the scope, and how far into it a read may go. */
    class Volume private constructor(
        val source: BookSource,
        val boundary: ReadingBoundary,
        /** The book's whole-number place in the series (4, say); null outside a series. */
        val bookNumber: Int?,
        /**
         * How reads of this volume treat paratext: the reader's switch for
         * the open book, forced filtering for an earlier volume.
         */
        internal val paratext: ParatextPolicy,
    ) {
        /** The open book, read up to [boundary]. */
        constructor(source: BookSource, boundary: ReadingBoundary, bookNumber: Int? = null) :
            this(source, boundary, bookNumber, ParatextPolicy.READER_SETTING)

        val bookUuid: String get() = source.bookUuid

        /** True for a finished earlier volume, false for the open book. */
        val isEarlier: Boolean get() = paratext == ParatextPolicy.FORCED

        /** The label a prompt carries ("2"), never a book's title. */
        val numberLabel: String? get() = bookNumber?.toString()

        companion object {
            /**
             * A finished earlier volume: bounded at the end of the book, with
             * forced paratext filtering.
             */
            fun earlier(source: BookSource, bookNumber: Int): Volume =
                Volume(source, ReadingBoundary.END_OF_BOOK, bookNumber, ParatextPolicy.FORCED)
        }
    }

    val current: Volume = Volume(current.source, current.boundary, current.bookNumber)

    /** The earlier volumes, oldest first. */
    val earlier: List<Volume>

    /** The earlier whole-number books in the library that were not searched, in order. */
    val missingNumbers: List<Int> = missingNumbers.toSet().sorted()

    init {
        // Every earlier entry is made again through `earlier`, which is what
        // refuses the open book itself, a book named twice, and any volume
        // numbered at or after the open one.
        val seenUuids = hashSetOf(current.bookUuid)
        val normalized = ArrayList<Volume>()
        for (volume in earlier) {
            val number = volume.bookNumber ?: continue
            if (number < 1) continue
            val currentNumber = current.bookNumber
            if (currentNumber != null && number >= currentNumber) continue
            if (!seenUuids.add(volume.bookUuid)) continue
            normalized.add(Volume.earlier(volume.source, number))
        }
        this.earlier = normalized.sortedBy { it.bookNumber ?: 0 }
    }

    /**
     * The same earlier books, asked from a new place in the open book — what
     * asking a question again takes from the answer it replaces.
     */
    fun withCurrent(source: BookSource, boundary: ReadingBoundary): AskScope =
        AskScope(Volume(source, boundary, current.bookNumber), earlier, missingNumbers)

    /**
     * A narrower scope without the volumes in [failedUuids], their numbers
     * added to [missingNumbers] so the footer says they were not searched.
     */
    internal fun dropping(failedUuids: Set<String>): AskScope {
        if (failedUuids.isEmpty()) return this
        val kept = ArrayList<Volume>()
        val missing = missingNumbers.toMutableList()
        for (volume in earlier) {
            if (volume.bookUuid in failedUuids) {
                volume.bookNumber?.let(missing::add)
            } else {
                kept.add(volume)
            }
        }
        return AskScope(current, kept, missing)
    }

    /** Every volume in the order the series is read: the earlier books, then the open one. */
    val volumes: List<Volume> get() = earlier + current

    val isSeries: Boolean get() = earlier.isNotEmpty()

    fun volume(bookUuid: String): Volume? {
        if (bookUuid.isEmpty()) return null
        if (current.bookUuid == bookUuid) return current
        return earlier.firstOrNull { it.bookUuid == bookUuid }
    }

    /**
     * Where a book stands in reading order: an earlier volume's index, and the
     * count of them for the open book — and for a passage that names no book.
     */
    fun volumeOrder(bookUuid: String): Int {
        if (current.bookUuid == bookUuid || bookUuid.isEmpty()) return earlier.size
        val index = earlier.indexOfFirst { it.bookUuid == bookUuid }
        return if (index >= 0) index else earlier.size
    }

    /** The number of the book an excerpt is from ("2"), or null outside a series. */
    fun bookLabel(passage: Passage): String? {
        if (!isSeries) return null
        return volume(passage.bookUuid)?.numberLabel
    }

    /** Whether [passage] comes from an earlier book rather than the open one. */
    fun isEarlierBook(passage: Passage): Boolean = passage.bookUuid.isNotEmpty() && passage.bookUuid != current.bookUuid

    /**
     * The footer under an answer: which earlier books were searched, and any
     * that were not. [ReadingBoundary.footer] word for word when there are
     * neither.
     */
    val footer: String
        get() {
            if (!isSeries && missingNumbers.isEmpty()) return current.boundary.footer
            val searched = if (isSeries) {
                "Searched ${formatBookList(earlier.mapNotNull { it.bookNumber })} and this book up to this point."
            } else {
                "Searched this book up to this point."
            }
            return searched + notSearched(missingNumbers) + " The AI model can hallucinate or generate incorrect answers."
        }

    companion object {
        /**
         * " Book 2 wasn't searched.", with its leading space, or nothing when
         * no book was left out. One wording for the footer and the prompt.
         */
        internal fun notSearched(numbers: List<Int>): String {
            if (numbers.isEmpty()) return ""
            return " ${formatBookList(numbers)} ${if (numbers.size == 1) "wasn't" else "weren't"} searched."
        }

        /** A short list of book numbers: "Book 1", "Books 1–3", "Books 1, 3". */
        fun formatBookList(numbers: List<Int>): String {
            val sorted = numbers.toSet().sorted()
            val first = sorted.firstOrNull() ?: return "earlier books"
            val last = sorted.last()
            if (sorted.size == 1) return "Book $first"
            if (sorted.size == last - first + 1) return "Books $first–$last"
            return "Books " + sorted.joinToString(", ")
        }
    }
}

/**
 * The scope a conversation is asked in, where the engine and its `searchBook`
 * tool both read it.
 *
 * The engine narrows the scope — an earlier volume that fails to index or to
 * classify is dropped, and the rest are guarded — and the tool has to search
 * exactly the books the engine does. One box they both hold says so; two
 * copies kept in step by hand could only try to.
 */
class AskScopeBox(scope: AskScope?) {
    @Volatile
    var scope: AskScope? = scope
        internal set
}
