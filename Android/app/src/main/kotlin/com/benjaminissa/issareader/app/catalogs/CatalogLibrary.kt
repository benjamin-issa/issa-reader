package com.benjaminissa.issareader.app.catalogs

import android.util.LruCache
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.asImageBitmap
import com.benjaminissa.issareader.app.local.LocalLibrary
import com.benjaminissa.issareader.app.model.CoverCache
import com.benjaminissa.issareader.core.StorageRoot
import com.benjaminissa.issareader.core.auth.TokenPersisting
import com.benjaminissa.issareader.core.diagnostics.IssaLog
import com.benjaminissa.issareader.core.model.LocalCopy
import com.benjaminissa.issareader.core.opds.CatalogStore
import com.benjaminissa.issareader.core.opds.OpdsCatalog
import com.benjaminissa.issareader.core.opds.OpdsClient
import com.benjaminissa.issareader.core.opds.OpdsEntry
import com.benjaminissa.issareader.core.opds.OpdsError
import com.benjaminissa.issareader.core.opds.OpdsFeed
import com.benjaminissa.issareader.core.opds.OpdsOrigin
import com.benjaminissa.issareader.core.opds.OpdsProbe
import com.benjaminissa.issareader.core.opds.OpdsSearchLink
import com.benjaminissa.issareader.core.opds.OpdsSignIn
import com.benjaminissa.issareader.core.opds.OpdsText
import com.benjaminissa.issareader.epub.OpdsDocuments
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import okhttp3.OkHttpClient
import java.io.File
import java.net.URI
import java.util.UUID
import java.util.concurrent.atomic.AtomicInteger

/**
 * The reader's OPDS catalogs: the list, what is being downloaded from them,
 * and the one client that talks to them.
 *
 * One per process, owned by the local library (`LocalLibrary.catalogs`),
 * because a book downloaded here is a book on that list from the moment its
 * bytes arrive: the download is handed to the library's own importer and
 * goes through every check a file from the picker does.
 *
 * What it keeps is deliberately little. The list is [CatalogStore]'s: a name,
 * an address and a username in a file, a password sealed by the Keystore.
 * Nothing a catalog serves is kept — no feed, no cover — beyond the process's
 * memory, and nothing is sent to a catalog but the requests the reader's own
 * taps make: a page to browse, a cover to draw, a book to download.
 *
 * Observable through Compose snapshot state. Main-thread only.
 *
 * @param store the list and its passwords.
 * @param http stands in for the network, under the screenshot tests' fixture
 *   and in a unit test; the client's own in the app.
 * @param scratch where downloads wait between arriving and being imported; a
 *   test passes its own folder.
 * @param scope the main thread's, which downloads run on and outlive a screen in.
 */
class CatalogLibrary(
    internal val store: CatalogStore,
    http: OkHttpClient = OkHttpClient(),
    internal val scratch: File = File(StorageRoot.caches, "CatalogDownloads"),
    private val scope: CoroutineScope,
    private val io: CoroutineDispatcher = Dispatchers.IO,
) {
    /** Every catalog, in the order added. */
    var catalogs: List<OpdsCatalog> by mutableStateOf(store.catalogs)
        private set

    /**
     * Downloads under way, and the ones that failed and have not been tried
     * again, by the entry they are for.
     */
    var downloads: Map<CatalogEntryKey, CatalogDownload> by mutableStateOf(emptyMap())
        private set

    /**
     * Entries found to be on this device already when they were downloaded:
     * the same book, added from the reader's files or from another catalog.
     * For this run only; the book itself remembers nothing of this catalog.
     */
    var alreadyHere: Map<CatalogEntryKey, String> by mutableStateOf(emptyMap())
        private set

    internal val client = OpdsClient(decoder = OpdsDocuments(), http = http)
    private var local: LocalLibrary? = null

    /**
     * The download running for each entry, with a name of its own: a
     * download stopped and started again must not have its new state
     * cleared by the old one's last words.
     */
    private val tasks = HashMap<CatalogEntryKey, Running>()

    private class Running(val run: String, val job: Job)

    /**
     * Passwords already read this run, so a page of covers is not a page of
     * Keystore reads.
     */
    private val passwords = HashMap<String, String>()

    /** Decoded covers, a bounded number of them, least recently drawn out first. */
    private val covers = LruCache<String, ImageBitmap>(COVER_LIMIT)

    /**
     * Passwords in memory, for a library that must not touch the Keystore:
     * a test's, and the screenshot tests' fixture.
     */
    class MemorySecrets : TokenPersisting {
        private val stored = HashMap<String, String>()

        override fun read(account: String): String? = synchronized(stored) { stored[account] }

        override fun write(token: String, account: String): Boolean {
            synchronized(stored) { stored[account] = token }
            return true
        }

        override fun delete(account: String): Boolean {
            synchronized(stored) { stored.remove(account) }
            return true
        }
    }

    internal fun attach(library: LocalLibrary) {
        local = library
    }

    /**
     * Deletes what an earlier run's downloads left behind: a download cut
     * short by the app being closed is never resumed, so its file is only
     * taking room. Called once at launch, before anything is downloaded.
     */
    fun removeLeftovers() {
        if (tasks.isNotEmpty()) return
        scratch.deleteRecursively()
    }

    // The list

    fun catalog(id: String): OpdsCatalog? = catalogs.firstOrNull { it.id == id }

    /** Whether a catalog at this address is on the list already. */
    fun isListed(url: URI): Boolean = catalogs.any { it.url == url }

    /**
     * Adds the catalog a probe found, under the name the reader settled on.
     *
     * @param credentials the username and password the reader typed and
     *   pressed the button for, when the catalog asks for them. They have
     *   been tried against it by the time this is called.
     * @return the catalog, or null when it could not be kept (storage that
     *   refused the password, a disk that refused the file).
     */
    fun add(name: String, found: OpdsProbe, credentials: Pair<String, String>? = null): OpdsCatalog? {
        val catalog = OpdsCatalog(
            name = CatalogCopy.tidied(name, fallback = found.url),
            url = found.url,
            needsSignIn = found.signIn != null,
            username = credentials?.first,
            signInScheme = found.signIn,
        )
        if (!store.add(catalog, password = credentials?.second)) {
            IssaLog.error("catalog could not be saved")
            return null
        }
        if (credentials != null) passwords[catalog.id] = credentials.second
        catalogs = store.catalogs
        IssaLog.info(
            "catalog added",
            mapOf("signIn" to catalog.needsSignIn.toString(), "encrypted" to (!catalog.isCleartext).toString()),
        )
        return catalog
    }

    /** Gives a catalog the name the reader typed. An empty one is ignored. */
    fun rename(id: String, name: String) {
        val catalog = catalog(id) ?: return
        val tidy = OpdsText.line(name, limit = CatalogCopy.NAME_LIMIT)
        if (tidy.isEmpty() || tidy == catalog.name) return
        if (store.update(catalog.copy(name = tidy))) catalogs = store.catalogs
    }

    /**
     * Takes a catalog off the list. Its password leaves storage; the books
     * downloaded from it stay, and whatever it was still downloading stops.
     */
    fun remove(id: String) {
        for ((key, running) in tasks) if (key.catalogId == id) running.job.cancel()
        downloads = downloads.filterKeys { it.catalogId != id }
        store.remove(id)
        passwords.remove(id)
        catalogs = store.catalogs
        IssaLog.info("catalog removed")
    }

    // Signing in

    /**
     * The sign-in a saved catalog's requests may carry: what the reader
     * typed and pressed the button for when they added it, to that
     * catalog's own origin. Null for a catalog with none, and for one whose
     * password is not on this device (a restore from a backup can bring the
     * list and never the Keystore's key): its first page then asks again.
     */
    fun signIn(catalog: OpdsCatalog): OpdsSignIn? {
        if (!catalog.needsSignIn) return null
        val origin = catalog.origin ?: return null
        val username = catalog.username ?: return null
        val password = passwords[catalog.id] ?: store.password(catalog.id) ?: return null
        passwords[catalog.id] = password
        return OpdsSignIn(
            confirmedFor = origin, username = username, password = password,
            scheme = catalog.signInScheme ?: OpdsCatalog.SignInScheme.CHALLENGE,
        )
    }

    /**
     * Tries a username and password the reader has just pressed the button
     * for, against the address a probe found, before anything is saved.
     *
     * @return the catalog's first page, for its title.
     * @throws OpdsError.SignInRequired when the catalog refused them.
     */
    suspend fun verify(probe: OpdsProbe, username: String, password: String): OpdsFeed {
        val origin = OpdsOrigin.of(probe.url) ?: throw OpdsError.NotACatalog()
        val signIn = OpdsSignIn(
            confirmedFor = origin, username = username, password = password,
            scheme = probe.signIn ?: OpdsCatalog.SignInScheme.CHALLENGE,
        )
        return client.feed(probe.url, signIn)
    }

    /**
     * Signs in again to a catalog already on the list, whose saved sign-in
     * has stopped working or was never on this device.
     *
     * The catalog is asked afresh what it wants first, with nothing sent,
     * since a catalog added without a sign-in may have gained one. Then the
     * new username and password are tried, and kept only if they work.
     *
     * @throws OpdsError
     */
    suspend fun signInAgain(catalog: OpdsCatalog, username: String, password: String) {
        val origin = catalog.origin ?: throw OpdsError.NotACatalog()
        val asked = try {
            client.probe(catalog.url.toString())
        } catch (_: OpdsError) {
            null
        }
        val scheme = asked?.signIn ?: catalog.signInScheme ?: OpdsCatalog.SignInScheme.CHALLENGE
        val signIn = OpdsSignIn(confirmedFor = origin, username = username, password = password, scheme = scheme)
        client.feed(catalog.url, signIn)
        val updated = catalog.copy(needsSignIn = true, username = username, signInScheme = scheme)
        if (!store.setPassword(password, catalog.id) || !store.update(updated)) throw OpdsError.NotACatalog()
        passwords[catalog.id] = password
        catalogs = store.catalogs
    }

    // Reading

    /** @throws OpdsError */
    suspend fun probe(typed: String): OpdsProbe = client.probe(typed)

    /** @throws OpdsError */
    suspend fun feed(url: URI, catalog: OpdsCatalog): OpdsFeed = client.feed(url, signIn(catalog))

    /** @throws OpdsError */
    suspend fun searchUrl(link: OpdsSearchLink, query: String, catalog: OpdsCatalog): URI =
        client.searchUrl(link, query, signIn(catalog))

    /**
     * A cover, decoded to the size it is drawn at. From memory when it has
     * been drawn this run; never from disk, and never kept there.
     */
    suspend fun cover(url: URI, catalog: OpdsCatalog, maxPixel: Int): ImageBitmap? {
        val key = "$maxPixel|$url"
        covers.get(key)?.let { return it }
        val data = try {
            client.image(url, signIn(catalog))
        } catch (_: OpdsError) {
            return null
        }
        val image = withContext(Dispatchers.Default) { CoverCache.decode(data, maxPixel)?.asImageBitmap() } ?: return null
        covers.put(key, image)
        return image
    }

    // Books

    /** What an entry's trailing control shows right now. */
    fun control(entry: OpdsEntry, catalog: OpdsCatalog): CatalogEntryControl {
        val key = CatalogEntryKey(catalog.id, entry.id)
        val here = local?.book(fromCatalog = catalog.id, entry = entry.id)?.uuid
            ?: alreadyHere[key]?.let { local?.book(it)?.uuid }
        return CatalogEntryControl.decide(entry, onDevice = here, download = downloads[key])
    }

    /**
     * Downloads an entry's EPUB and hands it to the local library.
     *
     * Nothing happens for an entry with no EPUB to offer, or one already on
     * its way. The file arrives in a folder of the app's own, named as the
     * book, and is the importer's from there: checked, copied into `Local/`
     * and listed, or refused with the importer's own reason.
     */
    fun download(entry: OpdsEntry, catalog: OpdsCatalog) {
        val key = CatalogEntryKey(catalog.id, entry.id)
        val link = entry.download ?: return
        val local = local ?: return
        if (downloads[key]?.isActive == true) return
        val folder = File(scratch, UUID.randomUUID().toString())
        val file = File(folder, CatalogCopy.fileName(entry.title))
        val origin = LocalCopy.CatalogOrigin(catalogId = catalog.id, entryId = entry.id, catalogName = catalog.name)
        val signIn = signIn(catalog)
        downloads = downloads + (key to CatalogDownload(entry.title, CatalogDownload.Stage.Downloading(null)))
        IssaLog.info("catalog download started")

        val run = UUID.randomUUID().toString()
        val reported = AtomicInteger(-1)
        // Named before it runs: its first words must find it on the list.
        val job = scope.launch(start = CoroutineStart.LAZY) {
            try {
                client.download(link.url, signIn, file) { fraction ->
                    // Only when the whole percent the ring shows has moved:
                    // each report is a hop to the main thread and a redraw.
                    val percent = (fraction * 100).toInt()
                    if (reported.getAndUpdate { maxOf(it, percent) } < percent) {
                        scope.launch { progressed(key, run, fraction) }
                    }
                }
            } catch (error: OpdsError) {
                finished(key, run, error)
                discard(folder)
                return@launch
            } catch (stopped: CancellationException) {
                // Said first: a stopped coroutine may not come back from the
                // clearing-up to say anything.
                finished(key, run, OpdsError.Cancelled())
                discard(folder)
                throw stopped
            }
            if (!isCurrent(key, run)) {
                finished(key, run, OpdsError.Cancelled())
                discard(folder)
                return@launch
            }
            setStage(key, CatalogDownload.Stage.Adding)
            val outcome = try {
                local.importDownload(file, origin, scratch = folder)
            } catch (stopped: CancellationException) {
                // Its catalog was removed while the importer had the file. The
                // import goes on, as any file's does, and takes the folder
                // with it when its row leaves; only this side's record ends.
                finished(key, run, OpdsError.Cancelled())
                throw stopped
            }
            imported(key, run, outcome)
        }
        tasks[key] = Running(run, job)
        job.start()
    }

    /** Stops a download, or clears one that failed. */
    fun cancelDownload(entry: OpdsEntry, catalog: OpdsCatalog) {
        val key = CatalogEntryKey(catalog.id, entry.id)
        tasks.remove(key)?.job?.cancel()
        downloads = downloads - key
    }

    /** What the app fetched and will not keep goes, whether or not its download was stopped. */
    private suspend fun discard(folder: File) = withContext(NonCancellable + io) { folder.deleteRecursively() }

    /**
     * Whether [run] is still the download this entry has: not once it has
     * been stopped, or stopped and started again.
     */
    private fun isCurrent(key: CatalogEntryKey, run: String): Boolean = tasks[key]?.run == run

    private fun setStage(key: CatalogEntryKey, stage: CatalogDownload.Stage) {
        val download = downloads[key] ?: return
        downloads = downloads + (key to download.copy(stage = stage))
    }

    private fun progressed(key: CatalogEntryKey, run: String, fraction: Double) {
        if (!isCurrent(key, run) || downloads[key]?.stage !is CatalogDownload.Stage.Downloading) return
        setStage(key, CatalogDownload.Stage.Downloading(fraction))
    }

    private fun finished(key: CatalogEntryKey, run: String, failure: OpdsError) {
        if (!isCurrent(key, run)) return
        tasks.remove(key)
        if (failure is OpdsError.Cancelled) {
            downloads = downloads - key
        } else {
            setStage(key, CatalogDownload.Stage.Failed(CatalogCopy.downloadFailure(failure)))
            IssaLog.info("catalog download failed", mapOf("reason" to failure.toString()))
        }
    }

    private fun imported(key: CatalogEntryKey, run: String, outcome: LocalLibrary.DownloadedImport) {
        // A book found to be here already is worth knowing whoever asked.
        if (outcome is LocalLibrary.DownloadedImport.AlreadyHere) alreadyHere = alreadyHere + (key to outcome.bookUuid)
        if (!isCurrent(key, run)) return
        tasks.remove(key)
        when (outcome) {
            // The book says where it came from; the list reads it from there.
            is LocalLibrary.DownloadedImport.Added,
            is LocalLibrary.DownloadedImport.AlreadyHere,
            LocalLibrary.DownloadedImport.Cancelled,
            -> downloads = downloads - key
            is LocalLibrary.DownloadedImport.Failed -> setStage(key, CatalogDownload.Stage.Failed(outcome.error.title))
        }
    }

    /** Waits for every download and its import to finish, for tests. */
    internal suspend fun downloadsSettled() {
        while (true) {
            val (key, running) = tasks.entries.firstOrNull()?.toPair() ?: break
            running.job.join()
            // One that was stopped has said nothing since; it is done all the same.
            if (tasks[key]?.run == running.run) tasks.remove(key)
        }
    }

    companion object {
        /** How many decoded covers are held at once. */
        private const val COVER_LIMIT = 150
    }
}

/**
 * One entry of one catalog: what a download, and a book's memory of where
 * it came from, are keyed by. An entry's id alone is not enough; two
 * careless catalogs can both call their first book "1".
 */
data class CatalogEntryKey(val catalogId: String, val entryId: String)

/** A book on its way from a catalog. */
data class CatalogDownload(val title: String, val stage: Stage) {
    sealed interface Stage {
        /** Arriving: 0…1, or null until the catalog has said how much is coming. */
        data class Downloading(val fraction: Double?) : Stage

        /** Arrived, and with the importer: copied, checked, listed. */
        data object Adding : Stage

        /** Did not arrive, or was refused, and why, in a few words. */
        data class Failed(val reason: String) : Stage
    }

    /** Still to finish, and so not to be started again. */
    val isActive: Boolean get() = stage !is Stage.Failed
}
