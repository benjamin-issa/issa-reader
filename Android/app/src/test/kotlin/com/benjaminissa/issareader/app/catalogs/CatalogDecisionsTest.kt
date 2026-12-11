package com.benjaminissa.issareader.app.catalogs

import com.benjaminissa.issareader.app.AppSuite
import com.benjaminissa.issareader.app.SharedFixtures
import com.benjaminissa.issareader.app.local.LocalBookFacts
import com.benjaminissa.issareader.app.local.LocalBookInfo
import com.benjaminissa.issareader.app.local.LocalBooksCopy
import com.benjaminissa.issareader.app.local.LocalDevice
import com.benjaminissa.issareader.app.local.LocalLibrary
import com.benjaminissa.issareader.app.local.LocalRowNotice
import com.benjaminissa.issareader.app.model.SignInGreeting
import com.benjaminissa.issareader.app.model.SignInHistory
import com.benjaminissa.issareader.core.model.Book
import com.benjaminissa.issareader.core.model.LocalBookMetadata
import com.benjaminissa.issareader.core.model.LocalCopy
import com.benjaminissa.issareader.core.model.local
import com.benjaminissa.issareader.core.opds.OpdsAcquisitionLink
import com.benjaminissa.issareader.core.opds.OpdsCatalog.SignInScheme
import com.benjaminissa.issareader.core.opds.OpdsEntry
import com.benjaminissa.issareader.core.opds.OpdsError
import com.benjaminissa.issareader.core.opds.OpdsProbe
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.net.URI
import java.time.Instant
import java.util.UUID

// Ported from `CatalogDecisionsTests.swift`, suite for suite.

/**
 * "Welcome." or "Welcome back.": the one flag, and the install that
 * predates it.
 */
class SignInHistoryTest {
    private val lastServer = "issa.lastServer"

    @Test
    fun `a fresh install is welcomed, one that has signed in is welcomed back`() {
        val defaults = SharedFixtures.scratchDefaults()
        assertFalse(SignInHistory.hasSignedInBefore(defaults))
        assertEquals(SignInGreeting.FIRST, SignInGreeting.of(SignInHistory.hasSignedInBefore(defaults)))

        SignInHistory.noteSignedIn(defaults)
        assertTrue(SignInHistory.hasSignedInBefore(defaults))
        assertEquals(SignInGreeting.RETURNING, SignInGreeting.of(SignInHistory.hasSignedInBefore(defaults)))
    }

    /**
     * The build that added the flag meets installs that never wrote it. A
     * remembered server is the sign that one of them has signed in.
     */
    @Test
    fun `an install updating from an earlier build is welcomed back by its remembered server`() {
        val defaults = SharedFixtures.scratchDefaults()
        defaults.putString(lastServer, "https://books.example.org")
        assertTrue(SignInHistory.hasSignedInBefore(defaults))
        // Settled once: the answer no longer depends on the address.
        defaults.remove(lastServer)
        assertTrue(SignInHistory.hasSignedInBefore(defaults))
    }

    /**
     * The address is stored as soon as a server answers, before anyone has
     * signed in: typing one and backing out of the browser is not a return.
     */
    @Test
    fun `an address typed on a fresh install, with no sign-in, is still a first visit`() {
        val defaults = SharedFixtures.scratchDefaults()
        assertFalse("asked as the form first appears", SignInHistory.hasSignedInBefore(defaults))
        defaults.putString(lastServer, "https://books.example.org")
        assertFalse(SignInHistory.hasSignedInBefore(defaults))
    }

    @Test
    fun `the two greetings are the design's words`() {
        assertEquals("Welcome.", SignInGreeting.FIRST.title)
        assertEquals("Connect to your Storyteller server for your library, sync and read-along.", SignInGreeting.FIRST.lead)
        assertEquals("Welcome back.", SignInGreeting.RETURNING.title)
        assertEquals("Connect to your server and pick up exactly where the narrator left off.", SignInGreeting.RETURNING.lead)
    }
}

/** The Add a catalog form. */
class AddCatalogFormTest {
    private fun probe(address: String, title: String? = "Maple Street Library", signIn: SignInScheme? = null) =
        OpdsProbe(URI(address), title, signIn)

    private fun form(finding: AddCatalogForm.Finding, name: String = "Maple Street Library") =
        AddCatalogForm(finding = finding, name = name)

    private fun found(address: String, title: String? = "Maple Street Library", signIn: SignInScheme? = null) =
        AddCatalogForm.Finding.Found(probe(address, title, signIn))

    // Which button

    @Test
    fun `no sign-in - Add Catalog, with the line that nothing is downloaded yet`() {
        val form = form(found("https://books.example.org/opds"))
        assertEquals(AddCatalogForm.Action.Add, form.action)
        assertEquals("Add Catalog", form.buttonTitle)
        assertEquals("Nothing is downloaded until you choose a book.", form.caption)
        assertEquals("Found “Maple Street Library”", form.chip?.first)
        assertEquals("No sign-in needed.", form.chip?.second)
        assertTrue(form.canSubmit)
        assertFalse(form.isCleartext)
    }

    @Test
    fun `a sign-in over HTTPS - the ordinary filled button, and no warning`() {
        var form = form(found("https://books.example.org/opds", title = null, signIn = SignInScheme.CHALLENGE))
        assertEquals(AddCatalogForm.Action.SignIn, form.action)
        assertEquals("Sign in and Add Catalog", form.buttonTitle)
        assertEquals("Nothing is downloaded until you choose a book.", form.caption)
        assertEquals("This catalog asks you to sign in.", form.chip?.first)
        assertEquals("Use the username and password for this catalog.", form.chip?.second)
        // Not until there is a username to send. A password is not insisted
        // on: some catalogs are signed in to with a name alone.
        assertFalse(form.canSubmit)
        form = form.copy(password = "maple-street")
        assertFalse(form.canSubmit)
        form = form.copy(username = "reader")
        assertTrue(form.canSubmit)
        form = form.copy(password = "")
        assertTrue(form.canSubmit)
    }

    /** Board 3: never the ordinary button, and the button names the address. */
    @Test
    fun `a sign-in over plain HTTP - the button names the address and says it is not encrypted`() {
        val form = form(found("http://192.168.1.10:8080/opds", title = null, signIn = SignInScheme.CHALLENGE))
            .copy(username = "reader", password = "maple-street")
        assertTrue(form.isCleartext)
        assertEquals(AddCatalogForm.Action.SignInInTheClear("http://192.168.1.10:8080"), form.action)
        assertEquals("Sign in over http://192.168.1.10:8080 (not encrypted)", form.buttonTitle)
        assertEquals(
            "Your password would cross this network as plain text. Nothing is sent until you press the button.",
            form.caption,
        )
        assertTrue(form.canSubmit)
    }

    @Test
    fun `an open catalog on plain HTTP is added by the ordinary button, only a sign-in is behind the red one`() {
        val form = form(found("http://192.168.1.10:8080/opds"))
        assertTrue(form.isCleartext)
        assertEquals(AddCatalogForm.Action.Add, form.action)
        assertEquals("Add Catalog", form.buttonTitle)
    }

    @Test
    fun `a catalog whose sign-in is sent unasked is warned about over HTTP just the same`() {
        val form = form(found("http://books.example.org/opds", signIn = SignInScheme.BASIC_HEADER))
        assertEquals(AddCatalogForm.Action.SignInInTheClear("http://books.example.org"), form.action)
    }

    // When it can be pressed

    @Test
    fun `nothing can be pressed until a catalog has answered`() {
        val findings = listOf(
            AddCatalogForm.Finding.Nothing, AddCatalogForm.Finding.Checking, AddCatalogForm.Finding.Failed(OpdsError.Unreachable()),
        )
        for (finding in findings) {
            val form = form(finding)
            assertFalse("$finding", form.canSubmit)
            assertNull(form.chip)
            assertNull(form.probe)
            assertEquals(AddCatalogForm.Action.Add, form.action)
        }
    }

    @Test
    fun `a catalog needs a name, is not added twice, and not while it is being added`() {
        val found = found("https://books.example.org/opds")
        assertFalse(form(found, name = "   ").canSubmit)

        val listed = form(found).copy(isListed = true)
        assertFalse(listed.canSubmit)
        assertEquals("This catalog is already on your list.", listed.problem)

        assertFalse(form(found).copy(isBusy = true).canSubmit)
    }

    // What it says

    @Test
    fun `each way an address can fail has a line of its own`() {
        val errors = listOf(
            OpdsError.Unreachable(), OpdsError.NotACatalog(), OpdsError.UnsupportedSignIn(), OpdsError.SignInRequired(),
            OpdsError.Server(503), OpdsError.TooLarge(),
        )
        val lines = errors.map { form(AddCatalogForm.Finding.Failed(it)).problem ?: "" }
        assertTrue(lines[0].startsWith("Couldn't reach this address."))
        assertEquals("Something answered at this address, but it isn't an OPDS catalog.", lines[1])
        assertEquals("This catalog uses a kind of sign-in Issa Reader doesn't support.", lines[2])
        assertEquals("That username or password wasn't accepted.", lines[3])
        assertTrue(lines[4].contains("503"))
        assertEquals("two failures share a line", lines.size, lines.toSet().size)
        assertTrue(lines.all { it.isNotEmpty() })
        assertNull(form(AddCatalogForm.Finding.Nothing).problem)
    }

    @Test
    fun `what pressing the button came to is said in place of what was found`() {
        val form = form(found("https://books.example.org/opds", signIn = SignInScheme.CHALLENGE))
            .copy(submitFailure = CatalogCopy.failure(OpdsError.SignInRequired()))
        assertEquals("That username or password wasn't accepted.", form.problem)
    }

    @Test
    fun `the name is the catalog's own title, or its host when it gave none`() {
        assertEquals("Maple Street Library", AddCatalogForm.suggestedName(probe("https://books.example.org/opds")))
        assertEquals("books.example.org", AddCatalogForm.suggestedName(probe("https://books.example.org/opds", title = null)))
        assertEquals("192.168.1.10", AddCatalogForm.suggestedName(probe("http://192.168.1.10:8080/opds", title = "")))
        val long = AddCatalogForm.suggestedName(probe("https://a.example.org", title = "x".repeat(500)))
        assertEquals(CatalogCopy.NAME_LIMIT, long.length)
        assertEquals("Found “books.example.org”", form(found("https://books.example.org/opds", title = null)).chip?.first)
    }

    /**
     * The reader typed one host and a redirect put the question to another:
     * they are told whose password is being asked for.
     */
    @Test
    fun `a sign-in asked for by another host than the one typed names that host`() {
        val elsewhere = probe("https://login.example.net/opds", title = null, signIn = SignInScheme.CHALLENGE)
        assertEquals("login.example.net", AddCatalogForm.handedOn("books.example.org/opds", elsewhere))
        val form = form(AddCatalogForm.Finding.Found(elsewhere)).copy(handedOnTo = "login.example.net")
        assertEquals("Use the username and password for login.example.net.", form.chip?.second)

        val same = probe("https://books.example.org/catalog/", title = null, signIn = SignInScheme.CHALLENGE)
        assertNull(AddCatalogForm.handedOn("books.example.org/opds", same))
        assertNull(AddCatalogForm.handedOn("http://BOOKS.example.org", same))
        // An open catalog asks for nothing, wherever it landed.
        assertNull(AddCatalogForm.handedOn("books.example.org", probe("https://cdn.example.net/opds")))
    }
}

/** A catalog book's control. */
class CatalogEntryControlTest {
    private val epub = OpdsAcquisitionLink(
        URI("https://books.example.org/a.epub"), "application/epub+zip", OpdsAcquisitionLink.OPEN_ACCESS, size = 189_231,
    )
    private val pdf = OpdsAcquisitionLink(URI("https://books.example.org/a.pdf"), "application/pdf", OpdsAcquisitionLink.OPEN_ACCESS)

    private fun entry(links: List<OpdsAcquisitionLink>) = OpdsEntry(id = "a", title = "A", content = OpdsEntry.Content.Publication(links))

    private fun download(stage: CatalogDownload.Stage) = CatalogDownload("A", stage)

    private fun decide(links: List<OpdsAcquisitionLink>, onDevice: String? = null, download: CatalogDownload? = null) =
        CatalogEntryControl.decide(entry(links), onDevice, download)

    @Test
    fun `an EPUB can be downloaded, anything else is not supported`() {
        assertEquals(CatalogEntryControl.Download(189_231), decide(listOf(pdf, epub)))
        assertEquals(CatalogEntryControl.NotSupported, decide(listOf(pdf)))
        assertEquals(CatalogEntryControl.NotSupported, decide(emptyList()))
    }

    @Test
    fun `a download shows its ring, then that it is being added, or why it failed`() {
        val book = listOf(epub)
        assertEquals(CatalogEntryControl.Downloading(null), decide(book, download = download(CatalogDownload.Stage.Downloading(null))))
        assertEquals(CatalogEntryControl.Downloading(0.42), decide(book, download = download(CatalogDownload.Stage.Downloading(0.42))))
        assertEquals(CatalogEntryControl.Adding, decide(book, download = download(CatalogDownload.Stage.Adding)))
        assertEquals(
            CatalogEntryControl.Failed("Couldn't download"),
            decide(book, download = download(CatalogDownload.Stage.Failed("Couldn't download"))),
        )
    }

    @Test
    fun `a book on this device says so, whatever else is true of it`() {
        assertEquals(CatalogEntryControl.OnDevice("u-1"), decide(listOf(epub), onDevice = "u-1"))
        assertEquals(CatalogEntryControl.OnDevice("u-1"), decide(listOf(pdf), onDevice = "u-1"))
        assertEquals(
            CatalogEntryControl.OnDevice("u-1"),
            decide(listOf(epub), onDevice = "u-1", download = download(CatalogDownload.Stage.Failed("x"))),
        )
    }

    @Test
    fun `a failed download can be started again, one under way cannot`() {
        assertTrue(download(CatalogDownload.Stage.Downloading(0.1)).isActive)
        assertTrue(download(CatalogDownload.Stage.Adding).isActive)
        assertFalse(download(CatalogDownload.Stage.Failed("x")).isActive)
    }
}

/** Stringing a catalog's pages into a list. */
class CatalogPagingTest {
    private fun entries(ids: List<String>, group: String? = null) =
        ids.map { OpdsEntry(id = it, title = it, content = OpdsEntry.Content.Publication(emptyList()), group = group) }

    @Test
    fun `the next page is asked for as the reader nears the end, once`() {
        assertTrue(CatalogPaging.shouldLoadMore(appearing = 14, count = 20, hasNext = true, isLoading = false))
        assertTrue(CatalogPaging.shouldLoadMore(appearing = 19, count = 20, hasNext = true, isLoading = false))
        assertFalse(CatalogPaging.shouldLoadMore(appearing = 5, count = 20, hasNext = true, isLoading = false))
        assertFalse(CatalogPaging.shouldLoadMore(appearing = 19, count = 20, hasNext = false, isLoading = false))
        assertFalse(CatalogPaging.shouldLoadMore(appearing = 19, count = 20, hasNext = true, isLoading = true))
        assertFalse(
            CatalogPaging.shouldLoadMore(
                appearing = CatalogPaging.MAXIMUM_ENTRIES - 1, count = CatalogPaging.MAXIMUM_ENTRIES, hasNext = true, isLoading = false,
            ),
        )
    }

    @Test
    fun `pages that overlap do not list a book twice`() {
        val listed = entries(listOf("a", "b", "c"))
        val merged = CatalogPaging.appending(entries(listOf("c", "d", "d", "e")), listed)
        assertEquals(listOf("a", "b", "c", "d", "e"), merged.map { it.id })
        assertEquals(listOf("a"), CatalogPaging.appending(entries(listOf("a", "a")), emptyList()).map { it.id })
    }

    @Test
    fun `a next link that leads back to a page already read ends the list`() {
        val first = URI("https://books.example.org/opds?page=1")
        val second = URI("https://books.example.org/opds?page=2")
        assertEquals(second, CatalogPaging.next(second, setOf(first)))
        assertNull(CatalogPaging.next(first, setOf(first, second)))
        assertNull(CatalogPaging.next(null, setOf(first)))
    }

    @Test
    fun `entries fall under the headings a grouped page gave them, in order`() {
        val all = entries(listOf("a", "b")) + entries(listOf("c"), group = "Staff Picks") + entries(listOf("d", "e"), group = "Browse")
        val sections = CatalogPaging.sections(all)
        assertEquals(listOf(null, "Staff Picks", "Browse"), sections.map { it.title })
        assertEquals(listOf(listOf("a", "b"), listOf("c"), listOf("d", "e")), sections.map { section -> section.entries.map { it.id } })
        assertTrue(CatalogPaging.sections(emptyList()).isEmpty())
    }
}

/** Names the app gives to what a catalog sends. */
class CatalogNamesTest {
    @Test
    fun `a downloaded book's file is named for its title, with nothing a path would read`() {
        assertEquals("Dracula.epub", CatalogCopy.fileName("Dracula"))
        assertEquals(
            "Frankenstein; or, The Modern Prometheus.epub", CatalogCopy.fileName("Frankenstein; or, The Modern Prometheus"),
        )
        assertEquals("etc passwd.epub", CatalogCopy.fileName("../../etc/passwd"))
        assertEquals("a b c d e f g h i j.epub", CatalogCopy.fileName("a/b\\c:d*e?f\"g<h>i|j"))
        assertEquals("Book.epub", CatalogCopy.fileName("  \n\t "))
        assertEquals("hidden.epub", CatalogCopy.fileName("...hidden"))
        assertTrue(CatalogCopy.fileName("long ".repeat(100)).length <= 85)
        assertFalse(CatalogCopy.fileName("one\ntwo").contains("\n"))
    }

    @Test
    fun `a catalog's name is one tidy line, or its host when the reader left it empty`() {
        val url = URI("https://books.example.org/opds")
        assertEquals("Evening Reading", CatalogCopy.tidied("  Evening\nReading  ", fallback = url))
        assertEquals("books.example.org", CatalogCopy.tidied("   ", fallback = url))
        assertEquals(CatalogCopy.NAME_LIMIT + 1, CatalogCopy.tidied("n".repeat(300), fallback = url).length)
    }

    @Test
    fun `an empty page says nothing is here yet, and an empty search that it found nothing`() {
        assertEquals("Nothing here yet", CatalogCopy.emptyPage(isSearch = false))
        assertEquals("No results", CatalogCopy.emptyPage(isSearch = true))
    }
}

/**
 * A downloaded book has no original in the reader's files, and the list must
 * never say it has.
 */
class CatalogBookCopyTest : AppSuite() {
    private fun book(title: String, fromCatalog: Boolean): Book {
        val copy = LocalCopy(
            fileName = "$title.epub", fingerprint = title, byteCount = 1, importedAt = Instant.now(),
            catalog = if (fromCatalog) LocalCopy.CatalogOrigin("c", title, "Maple Street Library") else null,
        )
        return Book.local(
            uuid = UUID.randomUUID().toString().lowercase(), metadata = LocalBookMetadata(title = title),
            narrationDuration = null, copy = copy,
        )
    }

    @Test
    fun `removing a book from the reader's files says its original is kept, removing a downloaded one does not`() {
        val fromFiles = LocalLibrary.PendingRemoval(listOf(book("Dracula", fromCatalog = false)))
        assertTrue(fromFiles.originalsKept)
        assertEquals("Removed Dracula. Original kept in your files.", fromFiles.message)
        assertEquals("Removed Dracula. The original in your files is kept. Undo available.", fromFiles.spoken)

        val downloaded = LocalLibrary.PendingRemoval(listOf(book("Dracula", fromCatalog = true)))
        assertFalse(downloaded.originalsKept)
        assertEquals("Removed Dracula.", downloaded.message)
        assertEquals("Removed Dracula. Undo available.", downloaded.spoken)
    }

    /** Several at once: one downloaded book among them and the promise cannot be made for the lot. */
    @Test
    fun `a removal of several promises originals only when every one came from the reader's files`() {
        val files = listOf(book("Dracula", fromCatalog = false), book("Emma", fromCatalog = false))
        assertEquals("Removed 2 books. Originals kept in your files.", LocalLibrary.PendingRemoval(files).message)
        val mixed = files + book("Alice", fromCatalog = true)
        assertEquals("Removed 3 books.", LocalLibrary.PendingRemoval(mixed).message)
        assertEquals("Removed 3 books. Undo available.", LocalLibrary.PendingRemoval(mixed).spoken)
    }

    @Test
    fun `a downloaded book whose file did not come back from a backup points at its catalog`() {
        assertEquals(
            "Download it again from Maple Street Library, or add its file from your files, to keep reading — " +
                "your place and highlights are kept.",
            LocalBookFacts.noticeText(LocalRowNotice.Missing, book("Dracula", fromCatalog = true)),
        )
        assertEquals(
            "Add it again from your files to keep reading — your place and highlights are kept.",
            LocalBookFacts.noticeText(LocalRowNotice.Missing, book("Dracula", fromCatalog = false)),
        )
    }

    /**
     * Book info for a downloaded book says where it came from, and never
     * that an original sits in the reader's files: removed on that word, the
     * only copy would be gone.
     */
    @Test
    fun `book info names the catalog a book was downloaded from`() {
        val downloaded = book("Dracula", fromCatalog = true)
        assertEquals("Maple Street Library", LocalBookInfo.addedFrom(downloaded.localCopy))
        assertEquals("A copy kept by Issa Reader, downloaded from Maple Street Library.", LocalBookInfo.footnote(downloaded.localCopy))
        assertEquals(
            "the missing card asks for the file the list's notice does not",
            LocalBooksCopy.restoredNotice(fromCatalog = "Maple Street Library"),
            LocalBookInfo.missingReason(downloaded, downloaded.localCopy),
        )

        // A book from the reader's files reads as it always has.
        val fromFiles = book("Dracula", fromCatalog = false)
        assertEquals("Your files", LocalBookInfo.addedFrom(fromFiles.localCopy))
        assertEquals("A copy kept by Issa Reader. The original in your files stays where it is.", LocalBookInfo.footnote(fromFiles.localCopy))
        assertEquals(
            "Your place and highlights came back from the backup, but the EPUB didn’t. Choose Dracula.epub again to keep reading.",
            LocalBookInfo.missingReason(fromFiles, fromFiles.localCopy),
        )
    }

    @Test
    fun `the list's lines are the design's, with this device's name in them`() {
        val noun = LocalDevice.noun
        assertEquals(
            "Books are kept only on this $noun. Issa Reader contacts a catalog only to browse and download.",
            LocalBooksCopy.privacyLine,
        )
        assertEquals("Books you add are kept on this $noun, along with your place and highlights.", CatalogCopy.addBooksLead)
        assertEquals(
            "Issa Reader contacts a catalog only to browse and download. Your books stay on this $noun.",
            CatalogCopy.addBooksFooter,
        )
        // "From Files or iCloud Drive." on the iPhone: Android names the
        // reader's files by what they are, as the list always has.
        assertEquals("From your files. They're copied here and read on this $noun only.", CatalogCopy.filesCardDetail)
        assertEquals("Use Issa Reader without Storyteller", CatalogCopy.WITHOUT_STORYTELLER)
        assertEquals("Read your own EPUB files, or browse an OPDS catalog.", CatalogCopy.WITHOUT_STORYTELLER_CAPTION)
        assertEquals("Not encrypted — this catalog is on http://.", CatalogCopy.NOT_ENCRYPTED)
        assertEquals("Shown in your list. Filled in from the catalog; change it if you like.", CatalogCopy.NAME_HELPER)
        assertEquals("The OPDS address from your library or book server.", CatalogCopy.ADDRESS_HELPER)
        assertEquals("Browse and download books from an online catalog.", CatalogCopy.CATALOG_CARD_DETAIL)
        assertEquals("On this $noun", CatalogCopy.onThisDevice)
        assertEquals("Not supported", CatalogCopy.NOT_SUPPORTED)
    }
}
