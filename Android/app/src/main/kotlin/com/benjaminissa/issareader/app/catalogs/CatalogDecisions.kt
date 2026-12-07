package com.benjaminissa.issareader.app.catalogs

import com.benjaminissa.issareader.app.local.LocalDevice
import com.benjaminissa.issareader.core.opds.OpdsAddress
import com.benjaminissa.issareader.core.opds.OpdsEntry
import com.benjaminissa.issareader.core.opds.OpdsError
import com.benjaminissa.issareader.core.opds.OpdsOrigin
import com.benjaminissa.issareader.core.opds.OpdsProbe
import com.benjaminissa.issareader.core.opds.OpdsText
import java.net.URI

/**
 * The words of the screens a reader without Storyteller sees, in one place:
 * the design's, exactly as written, and the few lines it left to be written
 * (what went wrong, and what a book's download is doing).
 */
object CatalogCopy {
    // Sign-in

    const val WITHOUT_STORYTELLER = "Use Issa Reader without Storyteller"
    const val WITHOUT_STORYTELLER_CAPTION = "Read your own EPUB files, or browse an OPDS catalog."

    // Add your books

    const val ADD_BOOKS_EYEBROW = "Without Storyteller"
    const val ADD_BOOKS_TITLE = "Add your books."
    val addBooksLead: String
        get() = "Books you add are kept on this ${LocalDevice.noun}, along with your place and highlights."
    const val CATALOG_CARD_TITLE = "Add an OPDS catalog"
    const val CATALOG_CARD_DETAIL = "Browse and download books from an online catalog."
    const val FILES_CARD_TITLE = "Choose EPUB files"

    /**
     * "From Files or iCloud Drive…" on the iPhone. Android has no one app the
     * reader's files live in, so they are named by what they are, as the
     * list's own copy names them.
     */
    val filesCardDetail: String
        get() = "From your files. They're copied here and read on this ${LocalDevice.noun} only."
    val addBooksFooter: String
        get() = "Issa Reader contacts a catalog only to browse and download. Your books stay on this ${LocalDevice.noun}."

    // Add a catalog

    const val ADD_CATALOG_TITLE = "Add a catalog"
    const val ADDRESS_LABEL = "Catalog address"
    const val ADDRESS_EXAMPLE = "https://books.example.org/opds"
    const val ADDRESS_HELPER = "The OPDS address from your library or book server."
    fun found(name: String): String = "Found “$name”"
    const val NO_SIGN_IN_NEEDED = "No sign-in needed."
    const val NAME_LABEL = "Name"
    const val NAME_HELPER = "Shown in your list. Filled in from the catalog; change it if you like."
    const val ADD_CATALOG = "Add Catalog"
    const val NOTHING_DOWNLOADED = "Nothing is downloaded until you choose a book."

    const val ASKS_TO_SIGN_IN = "This catalog asks you to sign in."
    const val USE_ITS_CREDENTIALS = "Use the username and password for this catalog."

    /**
     * The same, when the address typed handed the question on to another
     * host: the reader is told whose username and password are being asked
     * for before they type them.
     */
    fun useCredentials(host: String): String = "Use the username and password for $host."
    const val USERNAME_LABEL = "Username"
    const val PASSWORD_LABEL = "Password"
    const val SIGN_IN_AND_ADD = "Sign in and Add Catalog"
    const val NOT_ENCRYPTED = "Not encrypted — this catalog is on http://."
    fun signInOver(address: String): String = "Sign in over $address (not encrypted)"
    const val PLAIN_TEXT_WARNING =
        "Your password would cross this network as plain text. Nothing is sent until you press the button."

    const val CHECKING = "Looking for a catalog…"
    const val ALREADY_LISTED = "This catalog is already on your list."
    val couldNotSave: String get() = "The catalog couldn't be saved on this ${LocalDevice.noun}. Try again."

    /**
     * Why an address did not turn out to be a catalog, or a sign-in did not
     * work, as one line under the form.
     */
    fun failure(error: OpdsError): String = when (error) {
        is OpdsError.Unreachable -> "Couldn't reach this address. Check it, and that this ${LocalDevice.noun} is online."
        is OpdsError.NotACatalog -> "Something answered at this address, but it isn't an OPDS catalog."
        is OpdsError.SignInRequired -> "That username or password wasn't accepted."
        is OpdsError.UnsupportedSignIn -> "This catalog uses a kind of sign-in Issa Reader doesn't support."
        is OpdsError.Server -> "The catalog's server had a problem (${error.status}). Try again in a while."
        is OpdsError.TooLarge -> "This catalog's page is too large to read."
        is OpdsError.NotABook, is OpdsError.Cancelled -> "Something went wrong. Try again."
    }

    // The list

    const val CATALOGS_HEADER = "Catalogs"
    const val BOOKS_HEADER = "Books"
    const val NOT_ENCRYPTED_MARK = "· Not encrypted"
    val noBooksYet: String get() = "No books on this ${LocalDevice.noun} yet"
    const val NO_BOOKS_HINT = "Open a catalog to download one, or use + to choose EPUB files."

    fun removeTitle(name: String): String = "Remove “$name”?"
    val removeDetail: String
        get() = "Its sign-in is forgotten. Books you downloaded from it stay on this ${LocalDevice.noun}."

    // Browsing

    const val NOT_SUPPORTED = "Not supported"
    val onThisDevice: String get() = "On this ${LocalDevice.noun}"
    const val ADDING = "Adding…"
    const val EMPTY_FEED = "Nothing here yet"
    const val NO_RESULTS = "No results"

    /** What a page with no entries says: a search's, that it found none. */
    fun emptyPage(isSearch: Boolean): String = if (isSearch) NO_RESULTS else EMPTY_FEED
    const val TRY_AGAIN = "Try Again"
    const val SIGN_IN_AGAIN_TITLE = "Sign in to this catalog"
    const val SIGN_IN_AGAIN_DETAIL = "Its saved sign-in is missing or no longer works."
    const val SIGN_IN = "Sign In"
    const val SEARCH_PROMPT = "Search this catalog"
    const val SEARCH_FAILED = "This catalog couldn't be searched"
    const val NOT_SUPPORTED_DETAIL =
        "This catalog doesn't offer this book as an EPUB to download, which is the one kind Issa Reader opens."

    /** A page that would not load: what happened, then what to make of it. */
    fun browseFailure(error: OpdsError): Pair<String, String> = when (error) {
        is OpdsError.Unreachable ->
            "Couldn't reach this catalog" to "Check that this ${LocalDevice.noun} is online, then try again."
        is OpdsError.NotACatalog ->
            "This page couldn't be read" to "The catalog sent something that isn't a catalog page."
        is OpdsError.UnsupportedSignIn ->
            "This catalog can't be signed in to" to "It uses a kind of sign-in Issa Reader doesn't support."
        is OpdsError.Server ->
            "The catalog had a problem" to "Its server answered with an error (${error.status}). Try again in a while."
        is OpdsError.TooLarge ->
            "This page is too large" to "The catalog sent more than Issa Reader will read as one page."
        is OpdsError.SignInRequired, is OpdsError.NotABook, is OpdsError.Cancelled ->
            "Something went wrong" to "Try again."
    }

    /** Why a book did not download, in the few words a row has room for. */
    fun downloadFailure(error: OpdsError): String = when (error) {
        is OpdsError.Unreachable -> "Couldn't download"
        is OpdsError.SignInRequired, is OpdsError.UnsupportedSignIn -> "Sign-in needed"
        is OpdsError.NotABook, is OpdsError.NotACatalog -> "Not an EPUB file"
        is OpdsError.TooLarge -> "Too large"
        is OpdsError.Server -> "Catalog error"
        is OpdsError.Cancelled -> "Stopped"
    }

    // Names

    /** The longest name a catalog is given. */
    const val NAME_LIMIT = 80

    /**
     * The name a catalog is saved under: what the reader typed, on one line,
     * or its host when they left the field empty.
     */
    fun tidied(name: String, fallback: URI): String =
        OpdsText.line(name, limit = NAME_LIMIT).ifEmpty { host(fallback) }

    /** An address's host, as a name of last resort, or the address itself. */
    internal fun host(url: URI): String = OpdsOrigin.of(url)?.host ?: url.toString()

    /**
     * `Dracula.epub`: the name a downloaded book's file is given, which the
     * importer keeps as the name the reader knows it by. A title is the
     * catalog's to write, so anything that means something in a path goes.
     */
    fun fileName(title: String): String {
        val words = title.map { if (isUnsafeInAName(it)) ' ' else it }.joinToString("")
            .split(WHITE_SPACE).filter { it.isNotEmpty() }.joinToString(" ")
        // No leading dots: a file that hides itself, or names the folder above.
        var stem = words.dropWhile { it == '.' || it == ' ' }.take(80)
        // Never half of a character outside the basic plane.
        if (stem.lastOrNull()?.isHighSurrogate() == true) stem = stem.dropLast(1)
        return stem.trim().ifEmpty { "Book" } + ".epub"
    }

    /**
     * What a path, a shell or a file system reads as its own, and anything
     * that is not a printing character: Foundation's control characters
     * (categories Cc and Cf) and its newlines.
     */
    private fun isUnsafeInAName(char: Char): Boolean {
        if (char in UNSAFE_IN_A_NAME || char.code == 0x2028 || char.code == 0x2029) return true
        val type = Character.getType(char)
        return type == Character.CONTROL.toInt() || type == Character.FORMAT.toInt()
    }

    /** Unicode's White_Space, which is what Swift's `Character.isWhitespace` asks. */
    private val WHITE_SPACE = Regex("[\\s\\x{0085}\\x{00A0}\\x{1680}\\x{2000}-\\x{200A}\\x{2028}\\x{2029}\\x{202F}\\x{205F}\\x{3000}]+")

    private const val UNSAFE_IN_A_NAME = "/\\:?%*|\"<>"
}

/**
 * What the control at the trailing edge of a catalog's book shows.
 *
 * One decision for the row and for the book's own page, so the two can never
 * disagree about whether a book is here.
 */
sealed interface CatalogEntryControl {
    /** Offered only in a format, or on terms, this app does not take. */
    data object NotSupported : CatalogEntryControl

    /** Can be downloaded; its size when the catalog states one. */
    data class Download(val size: Long?) : CatalogEntryControl

    /** Arriving: a ring, determinate once the catalog has said how much. */
    data class Downloading(val fraction: Double?) : CatalogEntryControl

    /** Arrived, and being checked and added. */
    data object Adding : CatalogEntryControl

    /** On this device, as this book. */
    data class OnDevice(val bookUuid: String) : CatalogEntryControl

    /** Did not arrive, and why. Tapping tries again. */
    data class Failed(val reason: String) : CatalogEntryControl

    companion object {
        /**
         * @param onDevice the uuid of the book this entry is on this device as.
         * @param download the entry's download, under way or failed.
         */
        fun decide(entry: OpdsEntry, onDevice: String?, download: CatalogDownload?): CatalogEntryControl {
            // Here wins over everything: a second download of a book already
            // on the list would only be refused as a duplicate.
            if (onDevice != null) return OnDevice(onDevice)
            if (download != null) {
                return when (val stage = download.stage) {
                    is CatalogDownload.Stage.Downloading -> Downloading(stage.fraction)
                    CatalogDownload.Stage.Adding -> Adding
                    is CatalogDownload.Stage.Failed -> Failed(stage.reason)
                }
            }
            val link = entry.download ?: return NotSupported
            return Download(link.size)
        }
    }
}

/**
 * The "Add a catalog" form's state, and everything the screen derives from
 * it: which button, what it says, whether it can be pressed, what the chip
 * and the lines under the fields read.
 *
 * The screen has no unit tests of its own, and every one of these is a
 * promise the design makes: that a plain-HTTP sign-in is never behind the
 * ordinary button, that the button names the address, that nothing can be
 * pressed before the catalog has answered.
 */
data class AddCatalogForm(
    val finding: Finding = Finding.Nothing,
    val name: String = "",
    val username: String = "",
    val password: String = "",
    /** The host that asked for the sign-in, when it is not the one typed. */
    val handedOnTo: String? = null,
    /** The catalog found is on the list already. */
    val isListed: Boolean = false,
    /** The button has been pressed and its work is not done. */
    val isBusy: Boolean = false,
    /** What pressing the button came to, when it did not work. */
    val submitFailure: String? = null,
) {
    /** What typing the address has found so far. */
    sealed interface Finding {
        /** Nothing typed, or nothing looked for yet. */
        data object Nothing : Finding
        data object Checking : Finding
        data class Found(val probe: OpdsProbe) : Finding
        data class Failed(val error: OpdsError) : Finding
    }

    sealed interface Action {
        /** "Add Catalog": no sign-in. */
        data object Add : Action

        /** "Sign in and Add Catalog": a sign-in, over HTTPS. */
        data object SignIn : Action

        /**
         * The red-outlined button that names the address: a sign-in that
         * would cross the network in the clear.
         */
        data class SignInInTheClear(val address: String) : Action
    }

    val probe: OpdsProbe? get() = (finding as? Finding.Found)?.probe

    val needsSignIn: Boolean get() = probe?.signIn != null

    /** Found, and spoken to over plain HTTP. */
    val isCleartext: Boolean get() = probe?.url?.scheme?.lowercase() == "http"

    val action: Action
        get() {
            val probe = probe
            if (probe == null || !needsSignIn) return Action.Add
            val origin = OpdsOrigin.of(probe.url)
            if (!isCleartext || origin == null) return Action.SignIn
            return Action.SignInInTheClear(origin.address)
        }

    val buttonTitle: String
        get() = when (val action = action) {
            Action.Add -> CatalogCopy.ADD_CATALOG
            Action.SignIn -> CatalogCopy.SIGN_IN_AND_ADD
            is Action.SignInInTheClear -> CatalogCopy.signInOver(action.address)
        }

    /** The line under the button. */
    val caption: String
        get() = if (action is Action.SignInInTheClear) CatalogCopy.PLAIN_TEXT_WARNING else CatalogCopy.NOTHING_DOWNLOADED

    /**
     * Nothing can be pressed until the catalog has answered, has a name,
     * and, where it asks for a sign-in, a username.
     *
     * Not a password: some catalogs are signed in to with a name and
     * nothing else, and a form that insisted on one could not add them.
     */
    val canSubmit: Boolean
        get() {
            if (probe == null || isBusy || isListed) return false
            if (name.isBlank()) return false
            return !needsSignIn || username.isNotEmpty()
        }

    /** The chip's two lines, once a catalog has answered. */
    val chip: Pair<String, String>?
        get() {
            val probe = probe ?: return null
            if (needsSignIn) {
                return CatalogCopy.ASKS_TO_SIGN_IN to (handedOnTo?.let(CatalogCopy::useCredentials) ?: CatalogCopy.USE_ITS_CREDENTIALS)
            }
            return CatalogCopy.found(suggestedName(probe)) to CatalogCopy.NO_SIGN_IN_NEEDED
        }

    /** The one line of trouble under the form, if there is any. */
    val problem: String?
        get() {
            submitFailure?.let { return it }
            if (isListed) return CatalogCopy.ALREADY_LISTED
            return (finding as? Finding.Failed)?.let { CatalogCopy.failure(it.error) }
        }

    companion object {
        /**
         * What the Name field is filled with: the catalog's own title, or its
         * host when it gave none (behind a sign-in it usually cannot).
         */
        fun suggestedName(probe: OpdsProbe): String {
            val title = probe.title
            if (!title.isNullOrEmpty()) return title.take(CatalogCopy.NAME_LIMIT)
            return CatalogCopy.host(probe.url)
        }

        /**
         * The host a sign-in is for, when the address typed did not name it: a
         * redirect handed the question to somewhere else.
         */
        fun handedOn(typed: String, found: OpdsProbe): String? {
            if (found.signIn == null) return null
            val landed = OpdsOrigin.of(found.url) ?: return null
            val asked = OpdsAddress.candidates(typed).mapNotNull { OpdsOrigin.of(it.url)?.host }
            return if (landed.host in asked) null else landed.host
        }
    }
}

/** How a catalog's pages are strung into one list. */
object CatalogPaging {
    /**
     * How close to the end of the list the reader gets before the next page
     * is asked for.
     */
    const val LOOKAHEAD = 6

    /** The most rows one list holds, however many pages a catalog offers. */
    const val MAXIMUM_ENTRIES = 20000

    /** Whether the row now appearing means the next page should be fetched. */
    fun shouldLoadMore(appearing: Int, count: Int, hasNext: Boolean, isLoading: Boolean): Boolean =
        hasNext && !isLoading && count < MAXIMUM_ENTRIES && appearing >= count - LOOKAHEAD

    /**
     * A page's entries added to the list, without the ones already on it: a
     * catalog whose pages overlap must not list a book twice, and a list's
     * rows are told apart by their ids.
     */
    fun appending(page: List<OpdsEntry>, listed: List<OpdsEntry>): List<OpdsEntry> {
        val seen = listed.mapTo(HashSet()) { it.id }
        val fresh = page.filter { seen.add(it.id) }
        return (listed + fresh).take(MAXIMUM_ENTRIES)
    }

    /**
     * The page after this one, unless it has been read already: a catalog
     * whose last page names itself, or its first, as the next would
     * otherwise be read round and round.
     */
    fun next(url: URI?, visited: Set<URI>): URI? = url?.takeIf { it !in visited }

    /** One run of entries, under the heading a grouped page gave them. */
    data class Section(val title: String?, val entries: List<OpdsEntry>)

    /**
     * Entries in the runs their headings put them in: an OPDS 2.0 page laid
     * out in groups, or one run with no heading for every other page.
     */
    fun sections(entries: List<OpdsEntry>): List<Section> {
        val sections = ArrayList<Section>()
        for (entry in entries) {
            val last = sections.lastOrNull()
            if (last != null && last.title == entry.group) {
                sections[sections.lastIndex] = last.copy(entries = last.entries + entry)
            } else {
                sections.add(Section(entry.group, listOf(entry)))
            }
        }
        return sections
    }
}
