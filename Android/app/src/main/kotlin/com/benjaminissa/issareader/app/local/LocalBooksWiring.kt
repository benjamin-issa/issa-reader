package com.benjaminissa.issareader.app.local

import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import com.benjaminissa.issareader.app.model.AppModel
import com.benjaminissa.issareader.app.model.BookIndexes
import com.benjaminissa.issareader.app.model.PlaybackSettings
import com.benjaminissa.issareader.core.KeyValueStore
import com.benjaminissa.issareader.core.model.Book
import androidx.compose.runtime.snapshotFlow
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.flow.filter
import kotlinx.coroutines.launch

/**
 * Hands the local library to the objects that keep state per book.
 *
 * An account's exit keeps these books' state (`AppModel.localBookUuids`), a
 * book leaving the list lets its reader go at once, and one that is gone for
 * good takes its question index, reader style and level with it.
 */
object LocalBooksWiring {
    /**
     * @param ask the question machinery, when it has been handed over (the
     *   Ask port's); null until then.
     * @param afterLoad run once the library has loaded.
     */
    fun connect(
        app: AppModel,
        local: LocalLibrary,
        settings: PlaybackSettings,
        ask: BookIndexes?,
        scope: CoroutineScope = app.scope,
        afterLoad: (LocalLibrary) -> Unit = {},
    ) {
        app.localBookUuids = { local.uuids }
        app.history.keeping = { settings.historyKeeping }
        app.history.localStore = { local.store }
        local.onRemove = { uuid -> app.releaseLocalBook(uuid) }
        local.onForget = { uuid ->
            (ask ?: app.ask)?.remove(uuid)
            settings.forgetBook(uuid)
        }
        // Before anything can be downloaded: what an earlier run's catalog
        // downloads left half-done is only taking room.
        local.catalogs.removeLeftovers()
        val loading = scope.launch { local.load() }
        // And the exit waits for it before it reads them: a book whose folder
        // a backup did not bring back is known only to the store.
        app.localBooksLoaded = { loading.join() }
        scope.launch {
            loading.join()
            afterLoad(local)
        }
    }
}

/**
 * Where one window is in the local books' flow: which book's reader is
 * presented over it, and whether the list stands in for the sign-in form
 * while no server is connected — remembered, so a reader with no server
 * lands on their books on every launch.
 */
class LocalBooksRoute(private val defaults: KeyValueStore) {
    /** The book whose reader is presented over this window, if any, by uuid. */
    var openBook: String? by mutableStateOf(null)

    private var showsListState by mutableStateOf(defaults.getBoolean(SHOWS_LIST_KEY))

    /** Whether this launch has had [libraryLoaded]; the route outlives a window, and a launch happens once. */
    private var launchSettled = false

    /**
     * Whether the list is this window's root while no server is connected.
     *
     * Remembered, so a reader with no server lands on their books on every
     * launch rather than on a form they have no use for. Cleared by signing
     * in, and at a launch that finds nothing here to show.
     */
    var showsListSignedOut: Boolean
        get() = showsListState
        set(value) {
            showsListState = value
            defaults.putBoolean(SHOWS_LIST_KEY, value)
        }

    /**
     * Whether this window is on "Add your books": the screen a reader with
     * nothing here yet meets the first time they choose to do without
     * Storyteller. For this run only. It is a step on the way to the list,
     * never a place to open on.
     */
    var showsAddBooks: Boolean by mutableStateOf(false)
        private set

    /**
     * Whether the reader has asked for the sign-in form for now: "Connect to
     * a Storyteller server", or Back from "Add your books". For this run
     * only, so a reader who looks at the form and leaves still opens on
     * their books next time.
     */
    var isChoosingServer: Boolean by mutableStateOf(false)
        private set

    private var hasAddedState by mutableStateOf(defaults.getBoolean(HAS_ADDED_KEY))

    /**
     * Whether there has ever been a book or a catalog here. Once there has,
     * "Add your books" does not come back: the list, even empty, is where
     * the button leads.
     */
    var hasAddedBefore: Boolean
        get() = hasAddedState
        private set(value) {
            hasAddedState = value
            defaults.putBoolean(HAS_ADDED_KEY, value)
        }

    /**
     * Whether the list, rather than the sign-in form, is what a signed-out
     * window shows now.
     */
    val showsList: Boolean get() = showsListSignedOut && !isChoosingServer

    // What the reader asked for

    /**
     * "Use Issa Reader without Storyteller", on the sign-in form and on the
     * session-ended notice.
     *
     * With nothing here and nothing ever added, that is "Add your books".
     * Otherwise it is the list.
     *
     * @param hasAnything whether the list has a book, a catalog, or a file on
     *   its way in.
     */
    fun useWithoutStoryteller(hasAnything: Boolean) {
        isChoosingServer = false
        if (hasAnything || hasAddedBefore) {
            showsAddBooks = false
            showsListSignedOut = true
        } else {
            showsAddBooks = true
        }
    }

    /**
     * "Connect to a Storyteller server", Back on "Add your books", and a
     * sign-in the reader started: the form, for now.
     */
    fun showSignIn() {
        showsAddBooks = false
        if (showsListSignedOut) isChoosingServer = true
    }

    /**
     * What is here has changed: a file was chosen, a catalog was added, a
     * book arrived or left.
     *
     * The first thing to appear takes the reader from "Add your books" to
     * the list, where it shows. And the first book or catalog to exist
     * settles that "Add your books" has done its job.
     *
     * @param hasAnything a book, a catalog, or a file on its way in.
     * @param hasBookOrCatalog a book or a catalog that is really here: a file
     *   still being checked may yet be refused.
     */
    fun contentsChanged(hasAnything: Boolean, hasBookOrCatalog: Boolean) {
        if (hasBookOrCatalog && !hasAddedBefore) hasAddedBefore = true
        if (showsAddBooks && hasAnything) {
            showsAddBooks = false
            showsListSignedOut = true
        }
    }

    fun open(uuid: String) {
        openBook = uuid
    }

    /**
     * Takes the app's pending book — a deep link, a launcher shortcut, the
     * widget — for this window's library to push, by the root's rules. A link
     * to the book whose reader is already up is dropped rather than consumed:
     * consuming arms the one-shot reader request, and one armed for a book
     * already on screen re-presented the reader the next time its page
     * appeared. And a book from the reader's files open over this window
     * closes, so the server book is not pushed underneath it where nothing
     * can be seen.
     *
     * @return the book and where it goes, or null when there is nothing to push.
     */
    fun takePendingBook(app: AppModel): Pair<Book, AppModel.PendingBook.Destination>? {
        val pending = app.pendingBook ?: return null
        if (app.visibleReaderUuid == pending.uuid) {
            app.discardPendingBook()
            return null
        }
        val taken = app.consumePendingBook() ?: return null
        if (openBook != null) openBook = null
        return taken
    }

    // What the app found

    /**
     * The library has loaded, at launch.
     *
     * A launch that finds the list empty opens on sign-in, whatever was
     * remembered. Within a session the list stays, empty state and all, once
     * the reader has removed the last book.
     *
     * A catalog counts the way a book does (1.11.0): "This is where the app
     * opens whenever no server is connected, once the first catalog or book
     * exists." So with something here and no server this install has ever
     * connected to, the list is the root whatever was remembered; with a
     * server remembered, what was remembered stands — a reader whose session
     * has ended is shown that, not their other books.
     *
     * @param hasAnything a book, a catalog, or a file on its way in.
     * @param hasServer a server address is remembered from an earlier connect.
     */
    fun libraryLoaded(hasAnything: Boolean, hasServer: Boolean) {
        if (!hasAnything) {
            showsListSignedOut = false
        } else if (!hasServer && !showsListSignedOut) {
            showsListSignedOut = true
        }
    }

    /**
     * The app's phase moved. Signed in, the list is a row in Settings; signed
     * out, the books are where the app opens if there are any.
     */
    fun phaseChanged(old: AppModel.Phase, new: AppModel.Phase, hasAnything: Boolean) {
        when {
            new == AppModel.Phase.READY -> {
                showsListSignedOut = false
                showsAddBooks = false
                isChoosingServer = false
            }
            new == AppModel.Phase.CHOOSE_SERVER && old == AppModel.Phase.READY -> {
                showsListSignedOut = hasAnything
                isChoosingServer = false
            }
        }
    }

    /**
     * What the root view does with this route, without the view: the list is
     * the root by [libraryLoaded]'s and [phaseChanged]'s rules, and a book
     * removed while its reader is open takes the reader with it — as soon as
     * it leaves the list, not when its undo runs out.
     *
     * @return the job to cancel when the window goes.
     */
    fun observe(app: AppModel, local: LocalLibrary, scope: CoroutineScope): Job = scope.launch {
        launch {
            // Once, or a window coming back (a rotation, E-Ink mode's restart)
            // would send a reader looking at an empty list to sign-in.
            snapshotFlow { local.isLoaded }.filter { it }.collect {
                if (!launchSettled) {
                    launchSettled = true
                    libraryLoaded(local.hasAnything, hasServer = app.serverAddress.isNotEmpty())
                }
            }
        }
        launch {
            var old = app.phase
            snapshotFlow { app.phase }.collect { new ->
                if (new != old) phaseChanged(old, new, local.hasAnything)
                old = new
            }
        }
        launch {
            // A file chosen or a catalog added on "Add your books" is on the
            // list, so the list is where this window goes; and the first book
            // or catalog to exist means that screen has done its job for good.
            snapshotFlow {
                val hasBookOrCatalog = local.books.isNotEmpty() || local.missingFiles.isNotEmpty() ||
                    local.catalogs.catalogs.isNotEmpty()
                local.isLoaded to (local.hasAnything to hasBookOrCatalog)
            }.collect { (loaded, contents) ->
                if (loaded) contentsChanged(hasAnything = contents.first, hasBookOrCatalog = contents.second)
            }
        }
        launch {
            snapshotFlow { openBook?.let { uuid -> local.book(uuid) == null } ?: false }
                .collect { gone -> if (gone) openBook = null }
        }
    }

    companion object {
        const val SHOWS_LIST_KEY = "issa.local.showsListSignedOut"
        const val HAS_ADDED_KEY = "issa.local.hasAddedBefore"
    }
}
