package com.benjaminissa.issareader.app.model

import com.benjaminissa.issareader.core.download.BookContentService
import com.benjaminissa.issareader.core.download.BookMenu
import com.benjaminissa.issareader.core.download.DownloadManager
import com.benjaminissa.issareader.core.model.Book
import com.benjaminissa.issareader.core.model.Status
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.launch

/**
 * What a book's menu does, with everything it needs read from the screen it
 * was opened on: Swift's `BookActions`. A screen gets its own through
 * `rememberBookActions()`; the decisions that need no screen —
 * [startDownload], [refusal] — are the companion's, as Swift's are static.
 *
 * The app model's main scope runs the work a menu item starts, as Swift's
 * unstructured `Task` does, so it outlives the menu that asked.
 *
 * @param router where this screen pushes; null for a screen that pushes
 *   nothing, whose menu goes through the deep-link inbox instead.
 */
class BookActions(
    val app: AppModel,
    private val router: BookRouter?,
    private val nowPlaying: NowPlayingController,
    private val settings: PlaybackSettings,
    private val place: BookMenu.Place,
    private val scope: CoroutineScope,
) {
    val capabilities: BookMenu.Capabilities get() = BookMenu.Capabilities.ALL

    /** "View details": a phone has a book screen for every book. */
    val detailsTitle: String get() = "View details"

    /**
     * Everything the menu depends on besides the book. The disk is asked only
     * for a book the downloads set already names.
     */
    fun inputs(book: Book, focusEdition: BookContentService.Format?): BookMenu.Inputs {
        val downloaded = if (book.uuid in app.downloadedUuids) {
            BookContentService.Format.entries.filter { app.isDownloaded(book, it) }.toSet()
        } else {
            emptySet()
        }
        // As the reader may see them: a hidden copy's fetch is none of the menu's (1.12.1).
        val states = mutableMapOf<BookContentService.Format, DownloadManager.State>()
        for (format in BookContentService.Format.entries) {
            app.visibleDownloadState(DownloadManager.Job(book.uuid, format))?.let { states[format] = it }
        }
        val grouped = book.primarySeries?.let { membership ->
            if (app.rails.series.any { it.name == membership.name }) setOf(membership.name) else emptySet()
        } ?: emptySet()
        // Distinct books, not entries: a catalogue can name an author twice
        // on one book, and that is still one book.
        val byAuthor = book.authors.firstOrNull()?.let { author ->
            (app.booksByAuthor[author.name] ?: emptyList()).map { it.uuid }.toSet().size
        } ?: 0
        val allowed = app.allowed
        return BookMenu.Inputs(
            isSignedIn = app.session != null,
            statuses = app.statuses,
            rating = app.ratings[book.uuid]?.rating,
            ratingFollowsScores = app.ratings[book.uuid]?.followsScores == true,
            canChangeThings = allowed.changes,
            hasShelves = allowed.shelves,
            isPlaying = app.playbackBook?.uuid == book.uuid,
            downloadedFormats = downloaded,
            downloadStates = states,
            groupedSeries = grouped,
            firstAuthorBookCount = byAuthor,
            place = place,
            focusEdition = focusEdition,
            capabilities = capabilities,
        )
    }

    // Opening

    fun viewDetails(book: Book) {
        if (router != null) {
            router.route = BookRouter.Route.Details(book)
        } else {
            app.requestBook(book.uuid, AppModel.PendingBook.Destination.DETAILS)
        }
    }

    /**
     * The book's page, pushed on top of this screen, opening the reader as it
     * appears: Back from the reader lands on the book and then here. The
     * deep-link inbox would have done the same by emptying the tab.
     */
    fun read(book: Book) {
        if (router != null && app.requestReader(book)) {
            router.route = BookRouter.Route.Details(book)
        } else {
            app.requestBook(book.uuid, AppModel.PendingBook.Destination.READ)
        }
    }

    /** Starts the audio. On the phone the mini player appearing is the transport. */
    fun listen(book: Book) {
        scope.launch {
            app.startListening(book, nowPlaying, settings)
            val error = app.listeningError
            if (error != null) router?.alert = BookAlert(title = "Couldn't play ${book.title}", message = error)
        }
    }

    fun showPlayer() {
        router?.showsPlayer = true
    }

    // Status and rating

    fun setStatus(status: Status, book: Book) {
        scope.launch { app.setStatus(status, book) }
    }

    fun setRating(stars: Int?, book: Book) {
        scope.launch { app.setRating(stars?.toDouble(), book) }
    }

    // Shelves

    fun editShelves(book: Book) {
        router?.shelving = book
    }

    fun removeFromShelf(book: Book, uuid: String) {
        scope.launch {
            app.changeShelf { it.put(listOf(book.uuid), isOn = false, uuid) }?.let { router?.alert = BookAlert("That didn’t work", it) }
        }
    }

    // Going somewhere

    fun push(route: BookRouter.Route) {
        router?.route = route
    }

    // Editions

    fun perform(action: BookMenu.EditionAction, book: Book) {
        val job = DownloadManager.Job(book.uuid, action.format)
        when (action.kind) {
            BookMenu.EditionAction.Kind.SAVE, BookMenu.EditionAction.Kind.RETRY, BookMenu.EditionAction.Kind.RESUME -> scope.launch {
                // The menu has closed, so a refusal is said here.
                startDownload(action.kind, book, action.format, app)?.let { router?.alert = it }
            }
            BookMenu.EditionAction.Kind.PAUSE -> app.downloads?.pause(job)
            BookMenu.EditionAction.Kind.REMOVE -> remove(book, action.format)
        }
    }

    /** The removal every Downloads row makes: hidden now, deleted when the undo window closes. */
    fun remove(book: Book, format: BookContentService.Format) {
        app.removeDownload(book.uuid, format, book.title)
    }

    companion object {
        /**
         * Why this edition is not downloading, when the Wi-Fi rule held it back:
         * what the book screen shows against the edition that was asked for, and
         * only that edition.
         */
        fun refusal(book: Book, format: BookContentService.Format, refusals: Map<DownloadManager.Job, String>): String? =
            refusals[DownloadManager.Job(book.uuid, format)]

        /**
         * Saves, retries or resumes an edition, and says what the reader has to be
         * told: the Wi-Fi rule's reason when it held the download back. Resume
         * included — it used to throw the outcome away, so a "Resume download"
         * refused on cellular looked ignored.
         *
         * @return the alert to show, or null when the download started.
         */
        suspend fun startDownload(
            kind: BookMenu.EditionAction.Kind,
            book: Book,
            format: BookContentService.Format,
            app: AppModel,
        ): BookAlert? {
            val job = DownloadManager.Job(book.uuid, format)
            val started = when (kind) {
                BookMenu.EditionAction.Kind.RESUME -> {
                    app.resumeDownload(job)
                    app.downloadRefusals[job] == null
                }
                BookMenu.EditionAction.Kind.SAVE, BookMenu.EditionAction.Kind.RETRY -> app.download(book, format)
                BookMenu.EditionAction.Kind.PAUSE, BookMenu.EditionAction.Kind.REMOVE -> return null
            }
            if (started) return null
            return BookAlert(title = "Not downloaded yet", message = app.downloadRefusals[job] ?: "The download could not start.")
        }
    }
}
