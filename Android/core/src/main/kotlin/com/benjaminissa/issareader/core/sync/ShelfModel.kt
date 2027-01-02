package com.benjaminissa.issareader.core.sync

import com.benjaminissa.issareader.core.model.Book
import com.benjaminissa.issareader.core.model.Shelf
import com.benjaminissa.issareader.core.networking.ApiClient
import com.benjaminissa.issareader.core.store.LibraryStore
import com.benjaminissa.issareader.core.store.LibraryStore.AccountKey
import kotlin.coroutines.cancellation.CancellationException
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.Semaphore
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.sync.withPermit
import kotlinx.coroutines.withContext
import kotlinx.serialization.Serializable

/**
 * A reader's shelves, as the app shows them: the server's, kept for when there
 * is no connection, with what the reader has just changed already in them.
 *
 * Changes are not queued for later, as a rating is. A shelf is a list, sent
 * whole, and one written from a list a week old would undo what was done to it
 * on another device since. Without a connection a change is refused, and the
 * reader told.
 *
 * Used from one thread, the app's main one, as the Swift class is.
 */
class ShelfModel {
    /** What a smart shelf holds, as far as it has been asked. */
    @Serializable
    data class Contents(
        val count: Int,
        /** All of them once its page has been opened, and until then the first few. */
        val bookUuids: List<String>,
    )

    data class State(
        /**
         * Every shelf, in the server's order. Null where the server has none to
         * give, or has yet to say: nothing about shelves is shown.
         */
        val shelves: List<Shelf>? = null,
        private val smart: Map<String, Contents> = emptyMap(),
        /** Which smart shelves hold a book, for the books asked about. */
        private val standing: Map<String, Set<String>> = emptyMap(),
        /** Moves when what [standing] says may no longer be so. */
        val revision: Int = 0,
    ) {
        fun shelf(uuid: String): Shelf? = shelves?.firstOrNull { it.uuid == uuid }

        /** The books on a shelf, as far as they are known. */
        fun bookUuids(shelf: Shelf): List<String> = if (shelf.isSmart) smart[shelf.uuid]?.bookUuids.orEmpty() else shelf.bookUuids

        /** How many books a shelf holds. Null for a smart one not yet asked. */
        fun count(shelf: Shelf): Int? = if (shelf.isSmart) smart[shelf.uuid]?.count else shelf.bookUuids.size

        /** The shelves a book is on, in the server's order. */
        fun holding(bookUuid: String): List<Shelf> {
            val standing = standing[bookUuid].orEmpty()
            return shelves.orEmpty().filter { if (it.isSmart) it.uuid in standing else bookUuid in it.bookUuids }
        }

        /** The name is taken by another shelf. */
        fun isTaken(name: String, except: String? = null): Boolean =
            shelves.orEmpty().any { it.uuid != except && Shelf.isSameName(it.name, name) }

        internal fun contents(uuid: String) = smart[uuid]
        internal val allContents get() = smart
        internal fun isKnown(bookUuid: String) = bookUuid in standing
        internal fun withSmart(smart: Map<String, Contents>) = copy(smart = smart)
        internal fun withStanding(bookUuid: String, shelves: Set<String>) = copy(standing = standing + (bookUuid to shelves))
        internal fun forgetting(bookUuid: String) = copy(standing = standing - bookUuid, revision = revision + 1)
        internal fun forgettingAll() = copy(standing = emptyMap(), revision = revision + 1)
    }

    private val mutableState = MutableStateFlow(State())
    val state: StateFlow<State> = mutableState.asStateFlow()

    private var service: ShelfService? = null
    private var store: LibraryStore? = null

    /**
     * Whose shelves these are. Moved by a sign-out, so that an answer on its
     * way to one reader is not given to the next.
     */
    private var epoch = 0

    /** Moved by every change, so that a list asked for before one is not put over it. */
    private var changes = 0

    /**
     * One change at a time. The server is sent a shelf's whole list, so two
     * books ticked one after the other, each from the list as it was before
     * either, would leave only the second. First come, first served.
     */
    private var turn = Mutex()

    private data class Pending(val isOn: Boolean, val change: Int)

    /**
     * What the reader has put on or taken off and the server has yet to
     * confirm: shelf, then book, then whether it is on and which change said so.
     */
    private val pending = mutableMapOf<String, MutableMap<String, Pending>>()

    /**
     * What the server last said is on each shelf the reader fills: where a
     * change it will not have goes back to. What is on the screen has in it
     * every other change still on its way.
     */
    private val confirmed = mutableMapOf<String, List<String>>()

    // Whose

    /** Shows what was kept for this account, and asks [client] from now on. */
    suspend fun open(client: ApiClient, store: LibraryStore?) {
        service = ShelfService(client)
        this.store = store
        val epoch = epoch
        if (state.value.shelves != null) return
        val kept = store?.let { runCatchingUncancelled { it.accountValue(AccountKey.shelves) } } ?: return
        if (epoch != this.epoch || state.value.shelves != null) return
        mutableState.update { it.copy(shelves = kept) }
        confirm(kept)
        val contents = runCatchingUncancelled { store.accountValue(AccountKey.smartShelfBooks) } ?: return
        if (epoch != this.epoch || state.value.allContents.isNotEmpty()) return
        mutableState.update { it.withSmart(contents) }
    }

    /**
     * Forgets everything, for an account that has gone. Its own store has been
     * cleared with the rest of what it kept.
     */
    fun close() {
        epoch += 1
        service = null
        store = null
        pending.clear()
        confirmed.clear()
        turn = Mutex()
        mutableState.update { State(revision = it.revision + 1) }
    }

    // Asking

    /** Asks the server for every shelf, and how many books each smart one holds. */
    suspend fun refresh() {
        val service = service ?: return
        val (epoch, changes) = epoch to changes
        val answer = attempt { service.all() } ?: return
        if (epoch != this.epoch || changes != this.changes) return
        val shelves = answer.value
        val gathering = shelves.orEmpty().filter { it.isSmart }
        confirmed.clear()
        confirm(shelves.orEmpty())
        mutableState.update { state ->
            state.copy(shelves = shelves).forgettingAll()
                .withSmart(state.allContents.filterKeys { uuid -> gathering.any { it.uuid == uuid } })
        }
        // With what is on its way to the server still on it.
        for (uuid in pending.keys) show(uuid)
        keep()
        if (gathering.isEmpty()) return

        val counts = attempt { service.counts() }?.value
        val asked = each(gathering, atOnce = 3) { shelf ->
            val matches = counts?.get(shelf.uuid)
            if (matches != null) {
                // How many match. The shelf keeps to fewer where it has a limit.
                val count = minOf(matches, shelf.limitCount ?: matches)
                attempt { service.books(shelf.uuid, PEEK) }?.let { Contents(count, it.value) }
            } else {
                attempt { service.books(shelf.uuid) }?.let { Contents(it.value.size, it.value) }
            }
        }
        if (epoch != this.epoch || changes != this.changes) return
        mutableState.update { state ->
            val smart = state.allContents.toMutableMap()
            for ((shelf, contents) in asked) {
                if (contents == null) continue
                val known = smart[shelf.uuid]
                // All of them, if they have been asked for and still begin the same.
                if (known != null && known.count == contents.count && known.bookUuids.size == known.count &&
                    known.bookUuids.take(PEEK) == contents.bookUuids
                ) {
                    continue
                }
                smart[shelf.uuid] = contents
            }
            state.withSmart(smart)
        }
        keep()
    }

    /** Asks for all of a shelf's books, for its page. */
    suspend fun load(shelf: Shelf) {
        val service = service ?: return
        val (epoch, changes) = epoch to changes
        if (shelf.isSmart) {
            val books = service.books(shelf.uuid)
            if (epoch != this.epoch || state.value.shelf(shelf.uuid)?.isSmart != true) return
            mutableState.update { it.withSmart(it.allContents + (shelf.uuid to Contents(books.size, books))) }
        } else {
            val fresh = service.shelf(shelf.uuid)
            if (epoch != this.epoch || changes != this.changes) return
            adopt(fresh)
        }
        keep()
    }

    /** Finds which smart shelves hold a book, for its page. */
    suspend fun findSmartShelves(book: Book) {
        val service = service ?: return
        if (state.value.isKnown(book.uuid)) return
        val gathering = state.value.shelves.orEmpty().filter { it.isSmart }
        if (gathering.isEmpty()) return
        val (epoch, revision) = epoch to state.value.revision
        val asked = each(gathering, atOnce = 4) { attempt { service.holds(book, it) }?.value }
        if (epoch != this.epoch || revision != state.value.revision) return
        mutableState.update { it.withStanding(book.uuid, asked.filter { (_, holds) -> holds == true }.map { it.first.uuid }.toSet()) }
    }

    /**
     * Something a rule can be about has changed on this device: a status, a
     * rating, a place.
     */
    fun forgetSmartShelves(bookUuid: String) {
        if (state.value.isKnown(bookUuid)) mutableState.update { it.forgetting(bookUuid) }
    }

    /** What a smart shelf would hold with these rules. */
    suspend fun preview(shelf: Shelf): ShelfService.Preview =
        (service ?: throw CancellationException("no account")).preview(shelf)

    // Changing

    /**
     * Puts books on a shelf the reader fills, or takes them off. Shown at once,
     * and put back if the server will not have it.
     */
    suspend fun put(bookUuids: List<String>, isOn: Boolean, uuid: String) {
        changes += 1
        val change = changes
        pending.getOrPut(uuid) { mutableMapOf() }.putAll(bookUuids.associateWith { Pending(isOn, change) })
        show(uuid)
        val epoch = epoch
        try {
            inTurn({ it.put(bookUuids, isOn, uuid) }) {
                settle(bookUuids, uuid, change)
                adopt(it)
            }
        } catch (error: Throwable) {
            if (epoch != this.epoch) throw error
            settle(bookUuids, uuid, change)
            confirmed[uuid]?.let { books ->
                mutableState.update { state -> state.copy(shelves = state.shelves?.map { if (it.uuid == uuid) it.withBooks(books) else it }) }
                show(uuid)
            }
            withContext(NonCancellable) { keep() }
            throw error
        }
    }

    /** Makes a shelf the reader fills. */
    suspend fun create(name: String, books: List<String>): Shelf = inTurn({ it.create(name, books) }) { adopt(it) }

    /** Makes a smart shelf. */
    suspend fun createSmart(shelf: Shelf): Shelf {
        val made = inTurn({ it.createSmart(shelf) }) { adopt(it) }
        gatherAgain(made)
        return made
    }

    suspend fun rename(uuid: String, name: String) {
        inTurn({ it.rename(uuid, name) }) { adopt(it) }
    }

    /** Saves what was changed of a smart shelf's rules, order and limit. */
    suspend fun saveRules(shelf: Shelf, original: Shelf) {
        gatherAgain(inTurn({ it.saveRules(shelf, original) }) { adopt(it) })
    }

    suspend fun delete(uuid: String) {
        inTurn({ it.delete(uuid) }) {
            pending.remove(uuid)
            confirmed.remove(uuid)
            mutableState.update { state ->
                state.copy(shelves = state.shelves?.filter { it.uuid != uuid }).withSmart(state.allContents - uuid)
            }
        }
    }

    private suspend fun <T> inTurn(change: suspend (ShelfService) -> T, apply: (T) -> Unit): T {
        val service = service ?: throw CancellationException("no account")
        val epoch = epoch
        changes += 1
        return turn.withLock {
            if (epoch != this.epoch) throw CancellationException("another account")
            val answer = change(service)
            if (epoch != this.epoch) throw CancellationException("another account")
            changes += 1
            apply(answer)
            keep()
            answer
        }
    }

    /** Takes a shelf as the server has it, with what is still on its way there. */
    private fun adopt(shelf: Shelf) {
        mutableState.update { state ->
            val all = state.shelves.orEmpty()
            val index = all.indexOfFirst { it.uuid == shelf.uuid }
            state.copy(shelves = if (index < 0) all + shelf else all.mapIndexed { at, old -> if (at == index) shelf else old })
        }
        confirm(listOf(shelf))
        show(shelf.uuid)
    }

    private fun confirm(shelves: List<Shelf>) = shelves.forEach { confirmed[it.uuid] = it.bookUuids }

    private fun show(uuid: String) {
        val waiting = pending[uuid] ?: return
        apply(waiting.entries.sortedWith(compareBy({ it.value.change }, { it.key })).map { it.key to it.value.isOn }, uuid)
    }

    private fun apply(changes: List<Pair<String, Boolean>>, uuid: String) {
        mutableState.update { state ->
            state.copy(shelves = state.shelves?.map { if (it.uuid == uuid) it.withBooks(applying(changes, it.bookUuids)) else it })
        }
    }

    private fun settle(bookUuids: List<String>, uuid: String, change: Int) {
        val waiting = pending[uuid] ?: return
        for (book in bookUuids) if (waiting[book]?.change == change) waiting.remove(book)
        if (waiting.isEmpty()) pending.remove(uuid)
    }

    /**
     * What it holds now that its rules are others. The rules are saved whether
     * or not this answers: its page asks again.
     */
    private suspend fun gatherAgain(shelf: Shelf) {
        mutableState.update { it.withSmart(it.allContents - shelf.uuid).forgettingAll() }
        attempt { load(shelf) }
    }

    private suspend fun keep() {
        val (store, state) = (store ?: return) to state.value
        attempt { store.setAccountValue(AccountKey.shelves, state.shelves) }
        attempt { store.setAccountValue(AccountKey.smartShelfBooks, state.allContents) }
    }

    /** An answer, and null for none: an answer can itself be null. */
    private class Answer<T>(val value: T)

    private companion object {
        /**
         * The most covers a shelf's tile draws, with some to spare for books
         * this device has not heard of.
         */
        const val PEEK = 4

        suspend fun <T> attempt(ask: suspend () -> T): Answer<T>? = try {
            Answer(ask())
        } catch (error: CancellationException) {
            throw error
        } catch (_: Exception) {
            null
        }

        suspend fun <T> runCatchingUncancelled(ask: suspend () -> T?): T? = attempt(ask)?.value

        suspend fun <T> each(shelves: List<Shelf>, atOnce: Int, ask: suspend (Shelf) -> T): List<Pair<Shelf, T>> = coroutineScope {
            val permits = Semaphore(atOnce)
            shelves.map { async { it to permits.withPermit { ask(it) } } }.awaitAll()
        }

        fun applying(changes: List<Pair<String, Boolean>>, to: List<String>): List<String> {
            val books = to.toMutableList()
            for ((book, isOn) in changes) {
                if (!isOn) books.removeAll { it == book } else if (book !in books) books.add(book)
            }
            return books
        }
    }
}
