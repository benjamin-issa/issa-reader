package com.benjaminissa.issareader.app.ask

import com.benjaminissa.issareader.app.local.LocalLibrary
import com.benjaminissa.issareader.app.model.AppModel
import com.benjaminissa.issareader.ask.AskScope
import com.benjaminissa.issareader.ask.AskSource
import com.benjaminissa.issareader.ask.BookSource
import com.benjaminissa.issareader.ask.ReadingBoundary
import com.benjaminissa.issareader.core.download.BookContentService
import com.benjaminissa.issareader.core.download.DownloadManager
import com.benjaminissa.issareader.core.model.Book
import com.benjaminissa.issareader.core.model.BookFormat
import com.benjaminissa.issareader.core.model.ByteCountText
import com.benjaminissa.issareader.core.model.LocalBookFiles
import com.benjaminissa.issareader.core.model.isLocal
import com.benjaminissa.issareader.core.sync.SeriesGroup
import com.benjaminissa.issareader.epub.EpubPackage
import java.io.File

/**
 * The earlier whole-number books of the open book's series, resolved from the
 * reader's library for Series Ask.
 *
 * Plain data, resolved on the main thread from Storyteller's `Book.series`
 * (and a local EPUB's own series metadata): whole numbers below the open
 * book's only — a prequel below 1 and a novella at 1.5 are left out. It names
 * the text editions already on the phone and the earlier server books that
 * could be downloaded, and never starts a download itself.
 */
data class AskSeriesResolution(
    val currentNumber: Int,
    val usable: List<SeriesGroup.EarlierBooks.Entry>,
    val missingNumbers: List<Int>,
    val failedNumbers: List<Int> = emptyList(),
    val downloadableMissing: List<DownloadItem> = emptyList(),
) {
    data class DownloadItem(
        val book: Book,
        val number: Int,
        val format: BookContentService.Format,
        val fileSize: Long?,
    ) {
        val job: DownloadManager.Job get() = DownloadManager.Job(book.uuid, format)
    }

    val isEmpty: Boolean get() = usable.isEmpty()

    /**
     * The size of every downloadable earlier book together, or null when any
     * of them does not say its own — so the figure shown is never too small.
     */
    val downloadableTotalBytes: Long?
        get() {
            if (downloadableMissing.isEmpty()) return null
            var sum = 0L
            for (item in downloadableMissing) {
                val size = item.fileSize?.takeIf { it > 0 } ?: return null
                sum += size
            }
            return sum
        }

    val downloadableSizeText: String? get() = downloadableTotalBytes?.let(ByteCountText::text)

    /**
     * Every earlier whole-number book that will not be searched — not
     * downloaded, or downloaded and unreadable — for `AskScope.missingNumbers`.
     */
    val allMissingNumbers: List<Int> get() = (missingNumbers + failedNumbers).toSet().sorted()

    /**
     * The series send button's label.
     *
     * "Ask Books 1–N" only when every earlier whole-number book from 1 is
     * ready on the phone, and "Ask series" whenever there is a gap, so the
     * button never implies a missing book is searched.
     */
    val buttonTitle: String
        get() {
            val numbers = usable.map { it.number }
            val isContiguousFromOne = allMissingNumbers.isEmpty() &&
                numbers.size == currentNumber - 1 &&
                numbers == (1 until currentNumber).toList()
            return if (isContiguousFromOne) "Ask Books 1–$currentNumber" else "Ask series"
        }

    /**
     * The line by the send buttons that names the earlier books that will be
     * searched and sent, and any in the library that are not on the phone.
     *
     * @param omittingMissing true while the download card beside it is
     *   already offering every missing book, so the two do not say it twice.
     */
    fun scopeCaption(omittingMissing: Boolean): String {
        val searched = AskScope.formatBookList(usable.map { it.number })
        val pronoun = if (usable.size == 1) "it" else "them"
        var line = "Series searches $searched and sends excerpts from $pronoun alongside this book up to here."
        if (!omittingMissing && missingNumbers.isNotEmpty()) {
            val missing = AskScope.formatBookList(missingNumbers)
            val verb = if (missingNumbers.size == 1) "isn’t downloaded." else "aren’t downloaded."
            line += " $missing $verb"
        }
        if (failedNumbers.isNotEmpty()) {
            val failed = AskScope.formatBookList(failedNumbers)
            line += " $failed couldn’t be opened."
        }
        return line
    }

    /** The earlier volumes opened from this resolution, and the numbers of those that would not open. */
    class Opened(val volumes: List<AskScope.Volume>, val failedNumbers: List<Int>)

    /**
     * Opens each earlier EPUB's directory — off the main thread — into the
     * volumes a series question reads, each with its front and back matter
     * always left out.
     */
    fun openVolumes(): Opened {
        val volumes = ArrayList<AskScope.Volume>()
        val failed = ArrayList<Int>()
        for (entry in usable) {
            val source = try {
                BookSource(entry.book.uuid, entry.fileUrl)
            } catch (_: Exception) {
                failed.add(entry.number)
                continue
            }
            volumes.add(AskScope.Volume.earlier(source, entry.number))
        }
        return Opened(volumes, failed)
    }

    /**
     * This resolution without the volumes that would not open, so neither the
     * button nor the caption claims an unreadable book will be searched.
     */
    fun dropping(newlyFailed: List<Int>): AskSeriesResolution {
        if (newlyFailed.isEmpty()) return this
        val failedSet = newlyFailed.toSet()
        return AskSeriesResolution(
            currentNumber = currentNumber,
            usable = usable.filter { it.number !in failedSet },
            missingNumbers = missingNumbers,
            failedNumbers = (failedNumbers + newlyFailed).toSet().sorted(),
            downloadableMissing = downloadableMissing,
        )
    }

    /**
     * The scope of a series question about [current] up to [boundary]: the
     * earlier volumes opened from this resolution, and the earlier books that
     * will not be searched. Null when no earlier volume is open.
     */
    fun scope(current: BookSource, boundary: ReadingBoundary, earlier: List<AskScope.Volume>): AskScope? {
        if (earlier.isEmpty()) return null
        return AskScope(
            current = AskScope.Volume(current, boundary, bookNumber = currentNumber),
            earlier = earlier,
            missingNumbers = allMissingNumbers,
        )
    }

    // Downloading the missing books

    /**
     * Where the missing earlier books' downloads stand, read off the download
     * manager: what the Ask sheet's card offers, shows in flight or reports
     * failed.
     */
    data class DownloadStatus(
        /**
         * The downloadable earlier books that have not finished downloading.
         * One that has is left out while its EPUB is being opened, so the
         * offer does not flash back for a book already on the phone.
         */
        val pending: List<DownloadItem> = emptyList(),
        /** The pending ones in flight: queued, downloading or paused. */
        val active: List<DownloadItem> = emptyList(),
        val failed: List<Failure> = emptyList(),
        /** Why a download was turned away before it started — the Wi-Fi rule, say — for the first book that was. */
        val refusal: String? = null,
        /** Whether the pending downloads are every earlier book the phone is missing, so the card speaks for all of them. */
        val coversAllMissing: Boolean = false,
        /** How far the downloads in flight have got, when every one of them has a size to measure it by. */
        val fraction: Double? = null,
    ) {
        data class Failure(val item: DownloadItem, val message: String)

        /** Whether the reader has started something the card still has to show, whatever they dismissed before. */
        val isUnderWay: Boolean get() = active.isNotEmpty() || refusal != null || failed.isNotEmpty()
    }

    fun downloadStatus(
        state: (DownloadManager.Job) -> DownloadManager.State?,
        refusal: (DownloadManager.Job) -> String?,
    ): DownloadStatus {
        val pending = ArrayList<DownloadItem>()
        val active = ArrayList<DownloadItem>()
        val failed = ArrayList<DownloadStatus.Failure>()
        var refused: String? = null
        for (item in downloadableMissing) {
            val itemState = state(item.job)
            if (itemState == DownloadManager.State.Finished) continue
            pending.add(item)
            val message = refusal(item.job)
            if (message != null) {
                refused = refused ?: message
                continue
            }
            when (itemState) {
                DownloadManager.State.Queued, is DownloadManager.State.Downloading, is DownloadManager.State.Paused -> active.add(item)
                is DownloadManager.State.Failed -> failed.add(DownloadStatus.Failure(item, itemState.reason))
                DownloadManager.State.Finished, null -> Unit
            }
        }
        return DownloadStatus(
            pending = pending,
            active = active,
            failed = failed,
            refusal = refused,
            coversAllMissing = missingNumbers.isNotEmpty() && pending.map { it.number }.containsAll(missingNumbers),
            fraction = downloadFraction(active, state),
        )
    }

    /**
     * Where the missing earlier books' downloads stand, or null when the card
     * that offers them has no place in the sheet: Ask is off, the phone's own
     * model answers alone, the reader may not download, nothing is left to
     * fetch, or the offer was closed (or cannot be taken up offline) with
     * nothing under way.
     *
     * @param deviceChosen whether the question is going to the phone's own
     *   model, which answers about one book.
     * @param mayDownload whether the reader is signed in to a server that
     *   lets them download.
     * @param dismissed whether the reader closed the offer for this book.
     */
    fun offeredDownloads(
        askEnabled: Boolean,
        deviceChosen: Boolean,
        mayDownload: Boolean,
        isOnline: Boolean,
        dismissed: Boolean,
        state: (DownloadManager.Job) -> DownloadManager.State?,
        refusal: (DownloadManager.Job) -> String?,
    ): DownloadStatus? {
        if (!askEnabled || deviceChosen || !mayDownload) return null
        val status = downloadStatus(state, refusal)
        if (status.pending.isEmpty()) return null
        if (!status.isUnderWay && !(isOnline && !dismissed)) return null
        return status
    }

    /**
     * What the download card says for [status]: the downloads in flight, else
     * the ones that failed, else the offer.
     *
     * @param allMissing true when no earlier book is on the phone yet, so the
     *   offer is to ask across the series at all, not to add a book.
     */
    fun downloadCardPhase(status: DownloadStatus, allMissing: Boolean): AskSeriesDownloadPhase {
        if (status.active.isNotEmpty()) {
            return AskSeriesDownloadPhase.Downloading(
                title = AskAICopy.seriesDownloading(AskScope.formatBookList(status.active.map { it.number })),
                detail = AskAICopy.SERIES_DOWNLOADING_DETAIL,
                fraction = status.fraction,
            )
        }
        if (status.failed.isNotEmpty()) {
            return AskSeriesDownloadPhase.Failed(
                title = AskAICopy.seriesDownloadFailed(AskScope.formatBookList(status.failed.map { it.item.number })),
                reason = status.failed.firstOrNull()?.message,
            )
        }
        val books = AskScope.formatBookList(status.pending.map { it.number })
        // The size only when it is the size of everything on offer.
        val size = if (status.pending.size == downloadableMissing.size) downloadableSizeText else null
        val title = if (allMissing) AskAICopy.SERIES_DOWNLOAD_ALL_TITLE else AskAICopy.seriesDownloadPartialTitle(books)
        val lead = if (allMissing) books else AskAICopy.SERIES_DOWNLOAD_NOT_DOWNLOADED
        val spoken = if (allMissing) AskAICopy.seriesDownloadAll(books) else AskAICopy.seriesDownloadPartial(books, status.pending.size)
        return AskSeriesDownloadPhase.Offer(
            title = title,
            detail = size?.let { "$lead · $it" } ?: lead,
            a11yLabel = size?.let { "$spoken, $it" } ?: spoken,
        )
    }

    companion object {
        val empty = AskSeriesResolution(currentNumber = 0, usable = emptyList(), missingNumbers = emptyList())

        /**
         * The edition to fetch for Ask: the ebook, the small one, whenever the
         * server can serve it, and the read-along only when the server has no
         * ebook for that book. Null for a book of the reader's own, which has
         * nothing to download.
         */
        fun downloadItem(entry: SeriesGroup.EarlierBooks.MissingEntry): DownloadItem? {
            val book = entry.book
            if (book.isLocal) return null
            val formats = book.servableFormats
            if (BookFormat.EBOOK in formats) {
                return DownloadItem(book, entry.number, BookContentService.Format.EBOOK, book.ebook?.fileSize)
            }
            if (BookFormat.READALOUD in formats) {
                return DownloadItem(book, entry.number, BookContentService.Format.READALOUD, book.readaloud?.fileSize)
            }
            return null
        }

        /**
         * Bytes written over bytes expected across [items], or null when it
         * cannot be said honestly: nothing is transferring yet, or a book
         * waiting its turn has no size to count.
         */
        private fun downloadFraction(items: List<DownloadItem>, state: (DownloadManager.Job) -> DownloadManager.State?): Double? {
            var written = 0L
            var total = 0L
            var isTransferring = false
            for (item in items) {
                val itemState = state(item.job)
                when {
                    itemState is DownloadManager.State.Downloading && itemState.totalBytes > 0 -> {
                        written += itemState.bytesWritten
                        total += itemState.totalBytes
                        isTransferring = true
                    }
                    itemState == DownloadManager.State.Queued || itemState is DownloadManager.State.Paused -> {
                        val size = item.fileSize?.takeIf { it > 0 } ?: return null
                        total += size
                    }
                    else -> return null
                }
            }
            if (!isTransferring || total <= 0) return null
            return (written.toDouble() / total.toDouble()).coerceIn(0.0, 1.0)
        }

        fun resolve(book: Book, app: AppModel?, local: LocalLibrary?): AskSeriesResolution {
            val catalogue = (app?.books ?: emptyList()) + (local?.books ?: emptyList())
            if (catalogue.isEmpty()) return empty

            val result = SeriesGroup.earlierBooks(book, catalogue) { candidate -> onDeviceTextUrl(candidate, app, local) }
            // Not a book whose hidden copy is on its way or waiting its turn
            // (1.12.1): the card would offer what is already coming.
            val comingUnseen = app?.let { it.seriesHiddenUuids + (it.ask?.seriesEbooks?.pending ?: emptyList()) }.orEmpty()
            val downloadable = result.missingBooks.filter { it.book.uuid !in comingUnseen }.mapNotNull(::downloadItem)
            if (result.usable.isEmpty() && downloadable.isEmpty()) return empty

            return AskSeriesResolution(
                currentNumber = result.currentNumber,
                usable = result.usable,
                missingNumbers = result.missing,
                downloadableMissing = downloadable,
            )
        }

        /**
         * The heading over an excerpt: the chapter's name as the open book
         * gives it, with "Book N · " before it for an excerpt from an earlier
         * volume and "This book · " for one from the open book, whenever a
         * series was asked.
         */
        fun sourceHeading(source: AskSource, scope: AskScope?, currentBookTitle: (AskSource) -> String?): String? {
            if (scope == null || !scope.isSeries) return currentBookTitle(source)
            if (!scope.isEarlierBook(source.passage)) {
                val title = currentBookTitle(source)?.trim()
                return if (!title.isNullOrEmpty()) "This book · $title" else "This book"
            }
            val volume = scope.volume(source.passage.bookUuid)
                ?: return "Earlier book · Section ${source.passage.spineIndex + 1}"
            val bookPrefix = volume.numberLabel?.let { "Book $it" } ?: "Earlier book"
            val chapter = chapterTitle(volume.source.epubPackage, source.passage.spineIndex)
            if (!chapter.isNullOrBlank()) return "$bookPrefix · $chapter"
            return "$bookPrefix · Section ${source.passage.spineIndex + 1}"
        }

        fun chapterTitle(epubPackage: EpubPackage, spineIndex: Int): String? {
            val href = epubPackage.spine.getOrNull(spineIndex)?.href ?: return null
            return epubPackage.navigation.firstOrNull { it.href == href }?.title
        }

        /**
         * The best text edition of a server book on the phone, asking for the
         * read-along and the ebook each by name: `AppModel.readingFormat`
         * prefers the read-along whenever the server has aligned one, even
         * when only the ebook is downloaded.
         */
        fun downloadedTextUrl(
            isDownloaded: (BookContentService.Format) -> Boolean,
            localUrl: (BookContentService.Format) -> File,
            fileExists: (File) -> Boolean = File::exists,
        ): File? {
            for (format in listOf(BookContentService.Format.READALOUD, BookContentService.Format.EBOOK)) {
                if (!isDownloaded(format)) continue
                val url = localUrl(format)
                if (fileExists(url)) return url
            }
            return null
        }

        private fun onDeviceTextUrl(book: Book, app: AppModel?, local: LocalLibrary?): File? {
            if (book.isLocal) {
                if (local == null || book.uuid in local.missingFiles) return null
                val url = LocalBookFiles(book.uuid, local.root).epub
                return if (url.exists()) url else null
            }
            if (app == null) return null
            val directory = BookContentService.defaultDirectory()
            // A hidden copy counts: it is on the phone for this (1.12.1).
            return downloadedTextUrl(
                isDownloaded = { app.isOnDeviceForAsk(book.uuid, it) },
                localUrl = { BookContentService.localUrl(directory, book.uuid, it) },
            )
        }
    }
}

/**
 * What the earlier-books download card says: Swift's
 * `AskSeriesDownloadCard.Phase`, beside the resolution that words it, since
 * the card here is a function and has nowhere to nest it.
 */
sealed interface AskSeriesDownloadPhase {
    data class Offer(val title: String, val detail: String, val a11yLabel: String) : AskSeriesDownloadPhase

    data class Downloading(val title: String, val detail: String, val fraction: Double?) : AskSeriesDownloadPhase

    data class Failed(val title: String, val reason: String?) : AskSeriesDownloadPhase
}
