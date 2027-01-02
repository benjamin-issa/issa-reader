package com.benjaminissa.issareader.app.model

import com.benjaminissa.issareader.core.Session
import com.benjaminissa.issareader.core.diagnostics.IssaLog
import com.benjaminissa.issareader.core.model.Book
import com.benjaminissa.issareader.core.model.LibraryNames
import com.benjaminissa.issareader.core.model.PersonalRating
import com.benjaminissa.issareader.core.model.RatingDimension
import com.benjaminissa.issareader.core.model.ReadAlongRequest
import com.benjaminissa.issareader.core.model.ServerGeneration
import com.benjaminissa.issareader.core.model.User
import com.benjaminissa.issareader.core.store.LibraryStore
import com.benjaminissa.issareader.core.store.LibraryStore.AccountKey
import com.benjaminissa.issareader.core.sync.LibraryMutationService
import com.benjaminissa.issareader.core.sync.LibraryService
import com.benjaminissa.issareader.core.sync.ShelfModel
import kotlin.coroutines.cancellation.CancellationException
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.launch

// What this account keeps about its books beyond its place in them: shelves,
// rating categories, and the making of read-alongs. `AppModel+Personal.swift`.

/**
 * The account the server answered for. Null until it has, and with no
 * connection at launch. A screen that shows by it collects `session.state`.
 */
val AppModel.account: User? get() = (session?.state?.value as? Session.State.SignedIn)?.user

/** What the account may do, and so which controls a screen has. */
data class Allowed(
    /** The server keeps shelves for this reader. */
    val shelves: Boolean,
    /**
     * Whether the account's own things may be changed: its stars, its shelves.
     * Refused only where the server said so, so a launch without a connection
     * still offers what the queue can keep.
     */
    val changes: Boolean,
    /** Whether it may make read-alongs. Only once the server has said so. */
    val readAlongs: Boolean,
) {
    companion object {
        fun of(account: User?, shelves: ShelfModel.State) = Allowed(
            shelves = shelves.shelves != null && account?.canKeepShelves != false,
            changes = account?.canChangeThings != false,
            readAlongs = account?.canMakeReadAlongs == true,
        )
    }
}

val AppModel.allowed: Allowed get() = Allowed.of(account, shelves.state.value)

/**
 * What was kept from last time, for a launch with no connection.
 */
internal suspend fun AppModel.openPersonal(session: Session, store: LibraryStore) {
    val generation = catalogueGeneration
    shelves.open(session.client, store)
    val kept = runCatching { store.accountValue(AccountKey.ratingDimensions) }.getOrNull()
    if (catalogueGeneration == generation && ratingDimensions == null) ratingDimensions = kept
}

/**
 * Asks for the shelves and the rating categories, with the library.
 *
 * A server known to be Storyteller 2 is not asked, unless something is kept
 * from when it was Storyteller 3: one put back to version 2 has no shelves, and
 * its answer takes them off the screen. One not yet known is asked too: what it
 * is, is found out beside the first refresh and not before it.
 */
internal suspend fun AppModel.refreshPersonal(session: Session, generation: Int) {
    fun isStill() = catalogueGeneration == generation && this.session === session
    if (!isStill()) return
    val isVersion2 = session.capabilities.value.generation == ServerGeneration.V2
    if (isVersion2 && shelves.state.value.shelves == null && ratingDimensions == null) return
    val store = store
    shelves.open(session.client, store)
    if (!isStill()) return
    if (isVersion2) {
        ratingDimensions = null
        runCatching { store?.setAccountValue(AccountKey.ratingDimensions, null) }
        shelves.refresh()
        return
    }
    coroutineScope {
        launch { shelves.refresh() }
        val answer = try {
            LibraryService(session.client).ratingDimensions()
        } catch (error: CancellationException) {
            throw error
        } catch (_: Exception) {
            null
        }
        if (answer == null || !isStill()) return@coroutineScope
        ratingDimensions = answer
        runCatching { store?.setAccountValue(AccountKey.ratingDimensions, answer) }
    }
}

/**
 * The categories to score a book in, or to show its scores by. None on a server
 * that has no such thing, unless the book has scores all the same.
 */
fun AppModel.scoreCategories(rating: PersonalRating?): List<RatingDimension> =
    if (ratingDimensions == null && rating?.scores.isNullOrEmpty()) emptyList() else RatingDimension.shown(ratingDimensions, rating)

/** The names a smart shelf's rules are shown with. */
val AppModel.libraryNames: LibraryNames get() = LibraryNames(books, statuses, ratingDimensions)

/**
 * Changes a shelf, and says why where the server would not.
 *
 * @return null once it is done.
 */
suspend fun AppModel.changeShelf(change: suspend (ShelfModel) -> Unit): String? = saying("shelf change") { change(shelves) }

// Making a read-along

/**
 * Asks the server to make a book's read-along, and then how it stands.
 *
 * @return why not, where the server would not.
 */
suspend fun AppModel.makeReadAlong(request: ReadAlongRequest, book: Book): String? =
    tellingServer(book) { it.makeReadAlong(request, book.uuid) }

/** Takes it out of the queue, or stops it part-way. */
suspend fun AppModel.stopReadAlong(book: Book): String? = tellingServer(book) { it.stopReadAlong(book.uuid) }

private suspend fun AppModel.tellingServer(book: Book, tell: suspend (LibraryMutationService) -> Unit): String? {
    val session = session ?: return null
    saying("read-along") { tell(LibraryMutationService(session.client)) }?.let { return it }
    refresh(book)
    return null
}

private suspend fun saying(what: String, change: suspend () -> Unit): String? = try {
    change()
    null
} catch (error: CancellationException) {
    throw error
} catch (error: Exception) {
    IssaLog.failure(what, error)
    describe(error)
}
