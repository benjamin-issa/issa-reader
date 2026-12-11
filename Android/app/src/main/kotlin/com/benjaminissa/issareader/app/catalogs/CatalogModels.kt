package com.benjaminissa.issareader.app.catalogs

import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import com.benjaminissa.issareader.core.opds.OpdsAddress
import com.benjaminissa.issareader.core.opds.OpdsCatalog
import com.benjaminissa.issareader.core.opds.OpdsEntry
import com.benjaminissa.issareader.core.opds.OpdsError
import com.benjaminissa.issareader.core.opds.OpdsOrigin
import com.benjaminissa.issareader.core.opds.OpdsSearchLink
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import java.net.URI

/**
 * What the "Add a catalog" screen is doing: looking the typed address up,
 * and, when the button is pressed, signing in and saving.
 *
 * The screen's every word and every enabled state is [AddCatalogForm]'s to
 * decide; this moves the form along. The order it keeps is the screen's one
 * promise: a look-up sends the question and nothing else, and a username and
 * password leave the device only from [submit], which only the button calls.
 *
 * Observable through Compose snapshot state. Main-thread only.
 */
class AddCatalogModel(private val catalogs: CatalogLibrary) {
    var address: String by mutableStateOf("")

    var form: AddCatalogForm by mutableStateOf(AddCatalogForm())
        private set

    /**
     * Whether the reader has typed a name of their own, which a look-up then
     * leaves alone.
     */
    private var nameIsTheirs = false

    /**
     * The origin the username and password fields were last shown for: the
     * catalog what is in them was typed for.
     */
    private var signInOrigin: OpdsOrigin? = null

    /**
     * How long the reader has to stop typing for before the address is
     * looked up.
     */
    internal var pauseMillis: Long = 600

    var name: String
        get() = form.name
        set(value) {
            form = form.copy(name = value)
            nameIsTheirs = true
        }

    var username: String
        get() = form.username
        set(value) {
            form = form.copy(username = value, submitFailure = null)
        }

    var password: String
        get() = form.password
        set(value) {
            form = form.copy(password = value, submitFailure = null)
        }

    /**
     * Whether the address would be spoken to in the clear: found on plain
     * HTTP, or typed with `http://` and not looked up yet.
     */
    val isCleartext: Boolean
        get() = if (form.probe != null) form.isCleartext else OpdsAddress.isExplicitCleartext(address)

    /**
     * The address changed: what was found for the old one no longer stands,
     * at once, and the new one is looked up when the typing pauses.
     *
     * Run as the screen's effect for the address, so a later keystroke cancels
     * the look-up an earlier one started.
     */
    suspend fun look() {
        val typed = address.trim()
        form = form.copy(finding = AddCatalogForm.Finding.Nothing, isListed = false, handedOnTo = null, submitFailure = null)
        if (typed.isEmpty()) return
        delay(pauseMillis)
        form = form.copy(finding = AddCatalogForm.Finding.Checking)
        try {
            val probe = catalogs.probe(typed)
            // A username and password typed for a catalog elsewhere are not
            // offered to this one: the address was edited after they were
            // typed, and the button would send them here.
            val origin = OpdsOrigin.of(probe.url)
            val keepsSignIn = origin == signInOrigin
            if (probe.signIn != null) signInOrigin = origin
            form = form.copy(
                finding = AddCatalogForm.Finding.Found(probe),
                isListed = catalogs.isListed(probe.url),
                handedOnTo = AddCatalogForm.handedOn(typed, probe),
                name = if (nameIsTheirs) form.name else AddCatalogForm.suggestedName(probe),
                username = if (keepsSignIn) form.username else "",
                password = if (keepsSignIn) form.password else "",
            )
        } catch (error: OpdsError) {
            form = form.copy(finding = AddCatalogForm.Finding.Failed(error))
        }
    }

    /**
     * The button was pressed.
     *
     * For a catalog that asks for a sign-in, this is the first moment the
     * username and password go anywhere: they are tried against the catalog,
     * and it is saved only if they work.
     *
     * @return the catalog added, or null with `form.problem` saying why not.
     */
    suspend fun submit(): OpdsCatalog? {
        val probe = form.probe
        if (!form.canSubmit || probe == null) return null
        // Pressed again as the page slides away: the first press may have
        // added it since the address was looked up.
        if (catalogs.isListed(probe.url)) {
            form = form.copy(isListed = true)
            return null
        }
        form = form.copy(isBusy = true, submitFailure = null)
        try {
            var name = form.name
            var credentials: Pair<String, String>? = null
            if (probe.signIn != null) {
                try {
                    val first = catalogs.verify(probe, form.username, form.password)
                    // Behind a sign-in the catalog could not say its name until
                    // now; the reader's own, if they typed one, still wins.
                    if (!nameIsTheirs && first.title.isNotEmpty()) name = first.title
                    credentials = form.username to form.password
                } catch (error: OpdsError) {
                    form = form.copy(submitFailure = CatalogCopy.failure(error))
                    return null
                }
            }
            val catalog = catalogs.add(name, probe, credentials)
            if (catalog == null) form = form.copy(submitFailure = CatalogCopy.couldNotSave)
            return catalog
        } finally {
            form = form.copy(isBusy = false)
        }
    }
}

/**
 * One page of a catalog as a list is built from it: the first page, then
 * each next one as the reader nears the end.
 *
 * Observable through Compose snapshot state. Main-thread only.
 *
 * @param scope where the next page is fetched when a row coming on screen
 *   asks for it: the app's, so a fetch outlives the row.
 */
class CatalogFeedModel(
    private val catalogs: CatalogLibrary,
    private val catalogId: String,
    private val url: URI,
    private val scope: CoroutineScope,
) {
    sealed interface Phase {
        data object Loading : Phase
        data object Loaded : Phase
        data class Failed(val error: OpdsError) : Phase

        /**
         * The catalog wants a username and password it has not been given,
         * or no longer takes the ones it was.
         */
        data object NeedsSignIn : Phase
    }

    var phase: Phase by mutableStateOf(Phase.Loading)
        private set

    /** The feed's own title, once it has said it. */
    var title: String by mutableStateOf("")
        private set

    var entries: List<OpdsEntry> by mutableStateOf(emptyList())
        private set

    var search: OpdsSearchLink? by mutableStateOf(null)
        private set

    var isLoadingMore: Boolean by mutableStateOf(false)
        private set

    /** The next page did not arrive; the foot of the list offers it again. */
    var moreFailed: Boolean by mutableStateOf(false)
        private set

    private var next: URI? by mutableStateOf(null)
    private var visited: Set<URI> = emptySet()
    private var hasLoaded = false

    /**
     * Moved on each time [reload] puts a new first page in place. A next
     * page asked for before then is for the list that went.
     */
    private var generation = 0

    val hasMore: Boolean get() = next != null

    /** The first page, the first time the screen appears. */
    suspend fun load() {
        if (hasLoaded) return
        hasLoaded = true
        reload()
    }

    /**
     * The first page again: pull to refresh, Try Again, and a fresh sign-in.
     * What is on screen stays until the new page has arrived.
     */
    suspend fun reload() {
        // The catalog as it is now, not as it was when the screen opened: a
        // sign-in entered a moment ago is on this one.
        val catalog = catalogs.catalog(catalogId)
        if (catalog == null) {
            phase = Phase.Failed(OpdsError.NotACatalog())
            return
        }
        if (entries.isEmpty()) phase = Phase.Loading
        try {
            val feed = catalogs.feed(url, catalog)
            // A next page still on its way is for the list this replaces:
            // added to this one, it would skip this one's second page.
            generation += 1
            title = feed.title
            search = feed.search
            entries = CatalogPaging.appending(feed.entries, emptyList())
            visited = setOf(url)
            next = CatalogPaging.next(feed.next, visited)
            moreFailed = false
            isLoadingMore = false
            phase = Phase.Loaded
        } catch (error: OpdsError) {
            phase = if (error is OpdsError.SignInRequired) Phase.NeedsSignIn else Phase.Failed(error)
        }
    }

    /** A row has come on screen: near enough the end, the next page is fetched. */
    fun appeared(entry: OpdsEntry) {
        val index = entries.indexOfFirst { it.id == entry.id }
        if (index < 0 || moreFailed) return
        if (!CatalogPaging.shouldLoadMore(appearing = index, count = entries.size, hasNext = hasMore, isLoading = isLoadingMore)) return
        scope.launch { loadMore() }
    }

    suspend fun loadMore() {
        val page = next ?: return
        if (isLoadingMore) return
        val catalog = catalogs.catalog(catalogId) ?: return
        val started = generation
        isLoadingMore = true
        moreFailed = false
        try {
            val feed = catalogs.feed(page, catalog)
            // Refreshed while this page was on its way: it is not this list's.
            if (generation != started) return
            visited = visited + page
            val before = entries.size
            entries = CatalogPaging.appending(feed.entries, entries)
            // A page that adds nothing the list does not already have ends
            // it: a catalog that never runs out of pages of the same books
            // would otherwise be read for as long as the screen is open.
            next = if (entries.size > before) CatalogPaging.next(feed.next, visited) else null
        } catch (_: OpdsError) {
            if (generation == started) moreFailed = true
        } finally {
            // The refreshed list's own next page may be on its way by now.
            if (generation == started) isLoadingMore = false
        }
    }
}
