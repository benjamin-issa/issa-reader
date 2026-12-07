package com.benjaminissa.issareader.app.catalogs

import android.net.Uri
import com.benjaminissa.issareader.app.AppSuite
import com.benjaminissa.issareader.app.TestMedia
import com.benjaminissa.issareader.app.catalogs.CatalogStub.Reply
import com.benjaminissa.issareader.app.close
import com.benjaminissa.issareader.app.local.LocalLibrary
import com.benjaminissa.issareader.app.mainTest
import com.benjaminissa.issareader.app.settle
import com.benjaminissa.issareader.app.testScope
import com.benjaminissa.issareader.app.waitUntil
import com.benjaminissa.issareader.core.model.LocalCopy
import com.benjaminissa.issareader.core.model.ReadiumLocator
import com.benjaminissa.issareader.core.opds.OpdsAcquisitionLink
import com.benjaminissa.issareader.core.opds.OpdsCatalog.SignInScheme
import com.benjaminissa.issareader.core.opds.OpdsEntry
import com.benjaminissa.issareader.core.opds.OpdsError
import com.benjaminissa.issareader.core.opds.OpdsOrigin
import com.benjaminissa.issareader.core.opds.OpdsProbe
import com.benjaminissa.issareader.core.sync.PositionOrigin
import com.benjaminissa.issareader.testing.Fixtures
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.cancelAndJoin
import kotlinx.coroutines.launch
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test
import java.io.File
import java.net.URI
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import kotlin.time.Duration.Companion.seconds

/**
 * The reader's catalogs end to end, against a catalog that is not there
 * ([CatalogStub]): the list, what is sent to a catalog and when, and a book
 * downloaded from one landing on the same list as a book from the reader's
 * files. Ported from `CatalogLibraryTests.swift`.
 */
class CatalogLibraryTest : AppSuite() {
    private val maple = "<feed xmlns=\"http://www.w3.org/2005/Atom\"><title>Maple Street Library</title></feed>"

    /** A page of folders, with a link to the next when there is one. */
    private fun page(ids: List<String>, next: String?): String {
        val entries = ids.joinToString("") {
            "<entry><id>$it</id><title>$it</title><link href=\"/f/$it\" type=\"application/atom+xml\"/></entry>"
        }
        val link = next?.let { "<link rel=\"next\" href=\"$it\"/>" } ?: ""
        return "<feed xmlns=\"http://www.w3.org/2005/Atom\"><title>Shelf</title>$link$entries</feed>"
    }

    private fun bundled(name: String): ByteArray = Fixtures.epub("$name.epub").readBytes()

    private fun probe(stub: CatalogStub, signIn: SignInScheme? = null) = OpdsProbe(stub.url(), "Maple Street Library", signIn)

    private fun entry(id: String, title: String, url: URI) = OpdsEntry(
        id = id, title = title, authors = listOf("Lewis Carroll"),
        content = OpdsEntry.Content.Publication(
            listOf(OpdsAcquisitionLink(url, "application/epub+zip", OpdsAcquisitionLink.OPEN_ACCESS)),
        ),
    )

    private fun epub(body: ByteArray): Reply = Reply.Respond(type = "application/epub+zip", body = body)

    private fun guardedFeed(password: String = "maple-street"): Reply =
        Reply.Guarded(username = "reader", password = password, granted = maple.encodeToByteArray())

    /** A library on [stub], run, and its folders removed after. */
    private fun withLibrary(stub: CatalogStub, block: suspend CoroutineScope.(LocalLibrary, File) -> Unit) = mainTest {
        val scope = testScope()
        val (library, base) = stub.library(scope)
        try {
            block(library, base)
        } finally {
            library.cancelAllImports()
            scope.close()
            base.deleteRecursively()
        }
    }

    private fun model(library: LocalLibrary): AddCatalogModel = AddCatalogModel(library.catalogs).also { it.pauseMillis = 0 }

    // The list

    /**
     * By identity, on the middle and the last of three: the catalog renamed
     * or removed is the one named, and the others are as they were.
     */
    @Test
    fun `rename and remove reach the catalog named, not the first`() {
        val stub = CatalogStub { Reply.feed(maple) }
        withLibrary(stub) { library, _ ->
            val catalogs = library.catalogs
            val added = listOf("First", "Middle", "Last").mapIndexed { index, name ->
                checkNotNull(
                    catalogs.add(
                        name = name,
                        found = OpdsProbe(stub.url("/opds/$index"), name, SignInScheme.CHALLENGE),
                        credentials = "reader" to "secret-$index",
                    ),
                )
            }

            catalogs.rename(added[1].id, "  Evening Reading ")
            assertEquals(listOf("First", "Evening Reading", "Last"), catalogs.catalogs.map { it.name })
            catalogs.rename(added[2].id, "   ")
            assertEquals("an empty name is not a rename", listOf("First", "Evening Reading", "Last"), catalogs.catalogs.map { it.name })
            assertEquals(added.map { it.id }, catalogs.catalogs.map { it.id })

            catalogs.remove(added[1].id)
            assertEquals(listOf(added[0].id, added[2].id), catalogs.catalogs.map { it.id })
            assertNull("its password goes with it", catalogs.store.password(added[1].id))
            assertEquals("secret-0", catalogs.store.password(added[0].id))
            assertEquals("secret-2", catalogs.store.password(added[2].id))

            catalogs.remove(added[2].id)
            assertEquals(listOf("First"), catalogs.catalogs.map { it.name })
            assertNull(catalogs.store.password(added[2].id))
            assertEquals("secret-0", catalogs.signIn(added[0])?.password)
        }
    }

    @Test
    fun `a catalog's sign-in is for its own origin, and a catalog without one has none`() {
        val stub = CatalogStub { Reply.feed(maple) }
        withLibrary(stub) { library, _ ->
            val open = checkNotNull(library.catalogs.add(name = "Open", found = probe(stub)))
            assertNull(library.catalogs.signIn(open))

            val guarded = checkNotNull(
                library.catalogs.add(
                    name = "Guarded", found = OpdsProbe(stub.url("/members"), null, SignInScheme.CHALLENGE),
                    credentials = "reader" to "maple-street",
                ),
            )
            val signIn = checkNotNull(library.catalogs.signIn(guarded))
            assertEquals(OpdsOrigin.of(stub.url()), signIn.origin)
            assertEquals("reader", signIn.username)
            assertTrue(library.catalogs.isListed(stub.url("/members")))
            assertFalse(library.catalogs.isListed(stub.url("/elsewhere")))
        }
    }

    // Adding a catalog

    /**
     * Board 3's promise, through the form's own model: looking an address up
     * sends the question and nothing else, and the username and password go
     * only when the button is pressed.
     */
    @Test
    fun `nothing is sent with a credential until the button is pressed`() {
        val stub = CatalogStub { guardedFeed() }
        withLibrary(stub) { library, _ ->
            val model = model(library)
            model.address = "https://${stub.host}/opds"
            model.look()
            assertTrue(model.form.needsSignIn)
            assertEquals(AddCatalogForm.Action.SignIn, model.form.action)
            assertFalse(model.form.canSubmit)
            // Typed, and still nothing sent.
            model.username = "reader"
            model.password = "maple-street"
            assertTrue(model.form.canSubmit)
            settle()
            assertTrue("a credential was sent before the button: ${stub.credentials}", stub.credentials.all { it == "-" })
            assertFalse("the catalog never asked", stub.credentials.isEmpty())
            assertTrue(stub.authorizations.isEmpty())
            assertTrue(library.catalogs.catalogs.isEmpty())

            val catalog = checkNotNull(model.submit())
            assertEquals("reader:maple-street", stub.credentials.last())
            assertTrue(catalog.needsSignIn)
            assertEquals("reader", catalog.username)
            // The catalog could say its name once signed in, and the reader had
            // typed none of their own.
            assertEquals("Maple Street Library", catalog.name)
            assertEquals(listOf(catalog.id), library.catalogs.catalogs.map { it.id })
            assertEquals("maple-street", library.catalogs.store.password(catalog.id))
        }
    }

    @Test
    fun `a refused username or password adds nothing, and says so`() {
        val stub = CatalogStub { guardedFeed() }
        withLibrary(stub) { library, _ ->
            val model = model(library)
            model.address = stub.url().toString()
            model.look()
            model.username = "reader"
            model.password = "guess"

            assertNull(model.submit())
            assertEquals("That username or password wasn't accepted.", model.form.problem)
            assertTrue(library.catalogs.catalogs.isEmpty())
            assertFalse(model.form.isBusy)
            // Typing again clears the complaint.
            model.password = "maple-street"
            assertNull(model.form.problem)
        }
    }

    @Test
    fun `an open catalog is named from its feed, unless the reader has typed a name of their own`() {
        val stub = CatalogStub { Reply.feed(maple) }
        withLibrary(stub) { library, _ ->
            val model = model(library)
            model.address = stub.url().toString()
            model.look()
            assertEquals("Found “Maple Street Library”", model.form.chip?.first)
            assertEquals("Maple Street Library", model.name)

            model.name = "Evening Reading"
            model.look()
            assertEquals("a look-up overwrote the reader's own name", "Evening Reading", model.name)
            val catalog = checkNotNull(model.submit())
            assertEquals("Evening Reading", catalog.name)
            assertFalse(catalog.needsSignIn)

            // The same address again is already on the list.
            val again = model(library)
            again.address = stub.url().toString()
            again.look()
            assertTrue(again.form.isListed)
            assertFalse(again.form.canSubmit)
        }
    }

    /**
     * The button always acts on what the address field says now: what was
     * found for the address before it was edited no longer stands.
     */
    @Test
    fun `editing the address withdraws what was found for the old one at once`() {
        val stub = CatalogStub { request -> if (request.url.encodedPath == "/opds") Reply.feed(maple) else Reply.Respond(status = 404) }
        withLibrary(stub) { library, _ ->
            val model = model(library)
            model.address = stub.url().toString()
            model.look()
            assertTrue(model.form.canSubmit)

            // The address is edited. The look-up for the new one is a long
            // pause away; what the form says must not wait for it.
            model.address = stub.url("/nothing-here").toString()
            model.pauseMillis = 30_000
            val edited = launch { model.look() }
            assertTrue("the button still stood for the address before the edit", waitUntil(5.seconds) { !model.form.canSubmit })
            assertNull(model.form.probe)
            edited.cancelAndJoin()
        }
    }

    /**
     * A username and password are for the catalog they were typed for: the
     * address edited to a catalog elsewhere empties them before that one's
     * fields are shown, and the same catalog looked up again keeps them.
     */
    @Test
    fun `a sign-in typed for one catalog is not offered to another`() {
        val first = CatalogStub { guardedFeed() }
        val second = CatalogStub { guardedFeed() }
        withLibrary(first) { library, _ ->
            val model = model(library)
            model.address = first.url().toString()
            model.look()
            model.username = "reader"
            model.password = "guess"
            assertNull(model.submit())
            // Refused, and the same catalog looked up again: still there to correct.
            model.look()
            assertEquals("reader", model.username)
            assertEquals("guess", model.password)

            model.address = second.url().toString()
            model.look()
            assertTrue(model.form.needsSignIn)
            assertEquals("the other catalog's username was kept", "", model.username)
            assertEquals("the other catalog's password was kept", "", model.password)
            assertFalse(model.form.canSubmit)
            assertTrue("a credential reached the other catalog: ${second.credentials}", second.credentials.all { it == "-" })
        }
    }

    /** A second press, landing after the first has added the catalog, adds nothing. */
    @Test
    fun `pressing the button twice lists the catalog once`() {
        val stub = CatalogStub { Reply.feed(maple) }
        withLibrary(stub) { library, _ ->
            val model = model(library)
            model.address = stub.url().toString()
            model.look()
            val catalog = checkNotNull(model.submit())
            assertNull(model.submit())
            assertEquals(listOf(catalog.id), library.catalogs.catalogs.map { it.id })
            assertEquals(CatalogCopy.ALREADY_LISTED, model.form.problem)
        }
    }

    @Test
    fun `an address that fails says how, and on plain HTTP is flagged before it is looked up`() {
        val stub = CatalogStub { Reply.Unreachable }
        withLibrary(stub) { library, _ ->
            val model = model(library)
            model.address = "http://${stub.host}/opds"
            assertTrue("typed with http://, the line shows at once", model.isCleartext)
            model.look()
            assertEquals(AddCatalogForm.Finding.Failed(OpdsError.Unreachable()), model.form.finding)
            assertTrue(model.form.problem?.startsWith("Couldn't reach this address.") == true)

            model.address = "   "
            model.look()
            assertEquals(AddCatalogForm.Finding.Nothing, model.form.finding)
            assertNull(model.form.problem)
            assertFalse(model.isCleartext)
        }
    }

    @Test
    fun `a sign-in that has stopped working is replaced in place, once the new one works`() {
        val stub = CatalogStub { guardedFeed(password = "new-password") }
        withLibrary(stub) { library, _ ->
            val catalog = checkNotNull(
                library.catalogs.add(name = "Maple", found = probe(stub, SignInScheme.CHALLENGE), credentials = "reader" to "old-password"),
            )
            val page = CatalogFeedModel(library.catalogs, catalog.id, stub.url(), this)
            page.load()
            assertEquals(CatalogFeedModel.Phase.NeedsSignIn, page.phase)

            try {
                library.catalogs.signInAgain(catalog, username = "reader", password = "still-wrong")
                fail("a refused password was accepted")
            } catch (error: OpdsError) {
                assertEquals(OpdsError.SignInRequired(), error)
            }
            assertEquals("a refused password was kept", "old-password", library.catalogs.store.password(catalog.id))

            library.catalogs.signInAgain(catalog, username = "reader", password = "new-password")
            assertEquals("new-password", library.catalogs.store.password(catalog.id))
            page.reload()
            assertEquals(CatalogFeedModel.Phase.Loaded, page.phase)
            assertEquals("Maple Street Library", page.title)
        }
    }

    // Browsing

    @Test
    fun `pages are strung together as the reader nears the end, and a page that repeats ends the list`() {
        val stub = CatalogStub { request ->
            when (request.url.encodedQuery) {
                null -> Reply.feed(page(listOf("a", "b"), next = "?page=2"))
                "page=2" -> Reply.feed(page(listOf("b", "c"), next = "?page=3"))
                // The last page names the first as its next: read once, not round.
                else -> Reply.feed(page(listOf("d"), next = "/opds"))
            }
        }
        withLibrary(stub) { library, _ ->
            val catalog = checkNotNull(library.catalogs.add(name = "Maple", found = probe(stub)))
            val model = CatalogFeedModel(library.catalogs, catalog.id, stub.url(), this)

            model.load()
            assertEquals(CatalogFeedModel.Phase.Loaded, model.phase)
            assertEquals("Shelf", model.title)
            assertEquals(listOf("a", "b"), model.entries.map { it.id })
            assertTrue(model.hasMore)

            model.loadMore()
            assertEquals("an entry on two pages is listed once", listOf("a", "b", "c"), model.entries.map { it.id })
            model.loadMore()
            assertEquals(listOf("a", "b", "c", "d"), model.entries.map { it.id })
            assertFalse(model.hasMore)
            model.loadMore()
            assertEquals(3, stub.requested.size)

            // A refresh starts again from the first page.
            model.reload()
            assertEquals(listOf("a", "b"), model.entries.map { it.id })
        }
    }

    /** Android's own: the row coming on screen is what asks, and it asks once. */
    @Test
    fun `a row near the end asks for the next page, and a row far from it does not`() {
        val ids = (1..20).map { "e$it" }
        val stub = CatalogStub { request ->
            if (request.url.encodedQuery == null) Reply.feed(page(ids, next = "?page=2")) else Reply.feed(page(listOf("last"), next = null))
        }
        withLibrary(stub) { library, _ ->
            val catalog = checkNotNull(library.catalogs.add(name = "Maple", found = probe(stub)))
            val model = CatalogFeedModel(library.catalogs, catalog.id, stub.url(), this)
            model.load()

            model.appeared(model.entries[3])
            settle()
            assertEquals("a row at the top fetched the next page", 1, stub.requested.size)

            // The fifteenth and the last of twenty, both inside the look-ahead.
            model.appeared(model.entries[14])
            model.appeared(model.entries[19])
            assertTrue(waitUntil(5.seconds) { model.entries.size == 21 })
            assertEquals("the next page was asked for twice", 2, stub.requested.size)
            assertEquals("last", model.entries.last().id)
            assertFalse(model.hasMore)
        }
    }

    /**
     * Refreshed while the next page is on its way: that page belongs to the
     * list the refresh replaced. Added to the new one, it would skip the
     * page after the first.
     */
    @Test
    fun `a page that arrives after a refresh is not added to the refreshed list`() {
        val slow = CountDownLatch(1)
        val stub = CatalogStub { request ->
            when (request.url.encodedQuery) {
                null -> Reply.feed(page(listOf("a", "b"), next = "?page=2"))
                "page=2" -> Reply.feed(page(listOf("c"), next = "?page=3"))
                else -> {
                    slow.await(30, TimeUnit.SECONDS)
                    Reply.feed(page(listOf("d"), next = null))
                }
            }
        }
        withLibrary(stub) { library, _ ->
            val catalog = checkNotNull(library.catalogs.add(name = "Maple", found = probe(stub)))
            val model = CatalogFeedModel(library.catalogs, catalog.id, stub.url(), this)
            model.load()
            model.loadMore()
            assertEquals(listOf("a", "b", "c"), model.entries.map { it.id })

            val late = launch { model.loadMore() }
            assertTrue(waitUntil(5.seconds) { stub.requested.any { it.endsWith("?page=3") } })
            model.reload()
            assertEquals(listOf("a", "b"), model.entries.map { it.id })
            slow.countDown()
            late.join()

            assertEquals("a page of the old list was added to the new one", listOf("a", "b"), model.entries.map { it.id })
            assertTrue(model.hasMore)
            assertFalse(model.moreFailed)
            model.loadMore()
            assertEquals("the refreshed list's second page was skipped", listOf("a", "b", "c"), model.entries.map { it.id })
        }
    }

    @Test
    fun `a page that will not load says why, and a catalog taken off the list ends its pages`() {
        val stub = CatalogStub { Reply.Respond(status = 503) }
        withLibrary(stub) { library, _ ->
            val catalog = checkNotNull(library.catalogs.add(name = "Maple", found = probe(stub)))
            val model = CatalogFeedModel(library.catalogs, catalog.id, stub.url(), this)
            model.load()
            assertEquals(CatalogFeedModel.Phase.Failed(OpdsError.Server(503)), model.phase)

            library.catalogs.remove(catalog.id)
            model.reload()
            assertEquals(CatalogFeedModel.Phase.Failed(OpdsError.NotACatalog()), model.phase)
        }
    }

    // Downloading

    @Test
    fun `a downloaded book goes through the importer and joins the list, remembering where it came from`() {
        val alice = bundled("alice")
        val stub = CatalogStub { epub(alice) }
        withLibrary(stub) { library, base ->
            library.load()
            val catalog = checkNotNull(library.catalogs.add(name = "Maple Street Library", found = probe(stub)))
            val book = entry("urn:test:alice", "Alice's Adventures in Wonderland", stub.url("/books/alice.epub"))
            assertEquals(CatalogEntryControl.Download(null), library.catalogs.control(book, catalog))

            library.catalogs.download(book, catalog)
            assertEquals(CatalogEntryControl.Downloading(null), library.catalogs.control(book, catalog))
            library.catalogs.downloadsSettled()

            val added = checkNotNull(library.books.firstOrNull())
            assertEquals(1, library.books.size)
            assertEquals("Alice's Adventures in Wonderland", added.title)
            assertEquals("Alice's Adventures in Wonderland.epub", added.localCopy?.fileName)
            assertEquals(
                LocalCopy.CatalogOrigin(catalogId = catalog.id, entryId = "urn:test:alice", catalogName = "Maple Street Library"),
                added.localCopy?.catalog,
            )
            assertTrue(library.files(added.uuid).epub.exists())
            assertEquals(CatalogEntryControl.OnDevice(added.uuid), library.catalogs.control(book, catalog))
            assertTrue(library.catalogs.downloads.isEmpty())
            assertTrue(stub.authorizations.isEmpty())

            // What the app fetched is gone once the importer has its copy.
            library.importsSettled()
            assertTrue(
                "the download outlived its import: ${library.catalogs.scratch.list()?.toList()}",
                waitUntil(5.seconds) { library.catalogs.scratch.list().isNullOrEmpty() },
            )

            // And the book is still from that catalog on the next launch.
            val relaunch = testScope()
            try {
                val relaunched = LocalLibrary(
                    root = library.root, storeDirectory = File(base, "Store"), scope = relaunch,
                    mediaSupport = TestMedia, contentResolver = null, catalogs = library.catalogs,
                )
                relaunched.load()
                assertEquals(added.uuid, relaunched.book(fromCatalog = catalog.id, entry = "urn:test:alice")?.uuid)
            } finally {
                relaunch.close()
            }
        }
    }

    /**
     * By identity, on the second and third of three entries: the book that
     * lands is the one whose control was pressed.
     */
    @Test
    fun `downloading one entry of several downloads that entry`() {
        val alice = bundled("alice")
        val readalong = bundled("readalong")
        val stub = CatalogStub { request ->
            when (request.url.pathSegments.last()) {
                "third.epub" -> epub(readalong)
                "second.epub" -> epub(alice)
                else -> Reply.Respond(status = 404)
            }
        }
        withLibrary(stub) { library, _ ->
            library.load()
            val catalog = checkNotNull(library.catalogs.add(name = "Maple", found = probe(stub)))
            val entries = listOf("first", "second", "third").map {
                entry("urn:test:$it", it.replaceFirstChar { first -> first.uppercaseChar() }, stub.url("/books/$it.epub"))
            }

            library.catalogs.download(entries[2], catalog)
            library.catalogs.downloadsSettled()
            assertEquals(listOf("The Patient Record of the Days"), library.books.map { it.title })
            assertEquals(listOf(stub.url("/books/third.epub").toString()), stub.requested)
            assertEquals(CatalogEntryControl.Download(null), library.catalogs.control(entries[0], catalog))
            assertEquals(CatalogEntryControl.Download(null), library.catalogs.control(entries[1], catalog))
            assertTrue(library.catalogs.control(entries[2], catalog) is CatalogEntryControl.OnDevice)

            library.catalogs.download(entries[1], catalog)
            library.catalogs.downloadsSettled()
            assertEquals(
                setOf("The Patient Record of the Days", "Alice's Adventures in Wonderland"), library.books.map { it.title }.toSet(),
            )
            assertEquals(
                "Alice's Adventures in Wonderland", library.book(fromCatalog = catalog.id, entry = "urn:test:second")?.title,
            )
            assertNull(library.book(fromCatalog = catalog.id, entry = "urn:test:first"))
        }
    }

    /**
     * A backup restored the record of a downloaded book and not its file:
     * its entry offers the download again, and the file that arrives goes
     * back under the same record, with the reader's place.
     */
    @Test
    fun `a downloaded book whose file is missing is downloaded again into the same record`() {
        val alice = bundled("alice")
        val stub = CatalogStub { epub(alice) }
        withLibrary(stub) { library, base ->
            library.load()
            val catalog = checkNotNull(library.catalogs.add(name = "Maple Street Library", found = probe(stub)))
            val book = entry("urn:test:alice", "Alice's Adventures in Wonderland", stub.url("/books/alice.epub"))
            library.catalogs.download(book, catalog)
            library.catalogs.downloadsSettled()
            val added = checkNotNull(library.books.singleOrNull())
            val locator = ReadiumLocator(
                href = "chapter-2.xhtml", type = "application/xhtml+xml",
                locations = ReadiumLocator.Locations(progression = 0.5, totalProgression = 0.75),
            )
            assertTrue(library.writePosition(locator, 42.0, PositionOrigin.CHOSEN, added.uuid))
            library.importsSettled()

            // The backup brought back the store and not the copy.
            assertTrue(library.files(added.uuid).folder.deleteRecursively())
            val relaunch = testScope()
            val restored = LocalLibrary(
                root = library.root, storeDirectory = File(base, "Store"), scope = relaunch,
                mediaSupport = TestMedia, contentResolver = null, catalogs = library.catalogs,
            )
            try {
                restored.load()
                assertEquals(setOf(added.uuid), restored.missingFiles)
                assertEquals(
                    "a book with no file reads as on this device", CatalogEntryControl.Download(null), library.catalogs.control(book, catalog),
                )

                library.catalogs.download(book, catalog)
                library.catalogs.downloadsSettled()
                assertEquals("the download became a book of its own", listOf(added.uuid), restored.books.map { it.uuid })
                assertTrue(restored.missingFiles.isEmpty())
                assertTrue(restored.files(added.uuid).epub.exists())
                assertEquals(0.75, restored.books.single().position?.locator?.locations?.totalProgression)
                assertEquals(added.localCopy?.catalog, restored.books.single().localCopy?.catalog)
                assertEquals(CatalogEntryControl.OnDevice(added.uuid), library.catalogs.control(book, catalog))
            } finally {
                restored.cancelAllImports()
                relaunch.close()
            }
        }
    }

    @Test
    fun `a book already here from the reader's files is found, not added twice`() {
        val alice = bundled("alice")
        val stub = CatalogStub { epub(alice) }
        withLibrary(stub) { library, base ->
            library.load()
            val picked = File(base, "alice.epub")
            picked.writeBytes(alice)
            library.importBooks(listOf(Uri.fromFile(picked)))
            library.importsSettled()
            val fromFiles = checkNotNull(library.books.firstOrNull())

            val catalog = checkNotNull(library.catalogs.add(name = "Maple", found = probe(stub)))
            val book = entry("urn:test:alice", "Alice", stub.url("/books/alice.epub"))
            library.catalogs.download(book, catalog)
            library.catalogs.downloadsSettled()

            assertEquals(listOf(fromFiles.uuid), library.books.map { it.uuid })
            assertEquals(fromFiles.uuid, library.duplicate?.uuid)
            assertEquals(CatalogEntryControl.OnDevice(fromFiles.uuid), library.catalogs.control(book, catalog))
            // The book is still the reader's own file's: its original is in their files.
            assertNull(library.books.first().localCopy?.catalog)
            assertTrue("the reader's original was touched", picked.exists())
        }
    }

    @Test
    fun `what arrives and is not an EPUB is refused, with a reason, and can be tried again`() {
        val stub = CatalogStub { Reply.Respond(type = "text/html", body = "<html>Sign in</html>".encodeToByteArray()) }
        withLibrary(stub) { library, _ ->
            library.load()
            val catalog = checkNotNull(library.catalogs.add(name = "Maple", found = probe(stub)))
            val book = entry("urn:test:alice", "Alice", stub.url("/books/alice.epub"))

            library.catalogs.download(book, catalog)
            library.catalogs.downloadsSettled()
            assertEquals(CatalogEntryControl.Failed("Not an EPUB file"), library.catalogs.control(book, catalog))
            assertTrue(library.books.isEmpty())
            assertTrue(library.imports.isEmpty())

            // Trying again is allowed for a failed one.
            library.catalogs.download(book, catalog)
            assertEquals(CatalogEntryControl.Downloading(null), library.catalogs.control(book, catalog))
            library.catalogs.downloadsSettled()
            library.catalogs.cancelDownload(book, catalog)
            assertEquals(CatalogEntryControl.Download(null), library.catalogs.control(book, catalog))
        }
    }

    @Test
    fun `a ZIP the importer refuses is reported in the importer's own words`() {
        val zip = byteArrayOf(0x50, 0x4B, 0x03, 0x04) + ByteArray(64)
        val stub = CatalogStub { epub(zip) }
        withLibrary(stub) { library, _ ->
            library.load()
            val catalog = checkNotNull(library.catalogs.add(name = "Maple", found = probe(stub)))
            val book = entry("urn:test:broken", "Broken", stub.url("/books/broken.epub"))

            library.catalogs.download(book, catalog)
            library.catalogs.downloadsSettled()
            val control = library.catalogs.control(book, catalog)
            assertTrue("a damaged book was not reported: $control", control is CatalogEntryControl.Failed)
            assertTrue((control as CatalogEntryControl.Failed).reason.isNotEmpty())
            assertTrue(library.books.isEmpty())
            // Its row is on the list, as any refused file's is, until dismissed.
            val row = checkNotNull(library.imports.firstOrNull())
            val downloaded = File(checkNotNull(row.source.path))
            assertTrue(downloaded.exists())
            library.dismissImport(row.id)
            assertFalse("the download outlived its row", downloaded.exists())
        }
    }

    @Test
    fun `a download can be stopped, and removing its catalog stops it too`() {
        val stub = CatalogStub { Reply.Hang }
        withLibrary(stub) { library, _ ->
            library.load()
            val catalog = checkNotNull(library.catalogs.add(name = "Maple", found = probe(stub)))
            val first = entry("urn:test:one", "One", stub.url("/books/one.epub"))
            val second = entry("urn:test:two", "Two", stub.url("/books/two.epub"))

            library.catalogs.download(first, catalog)
            library.catalogs.download(second, catalog)
            assertEquals(2, library.catalogs.downloads.size)
            // Both under way, and asked of the catalog, before either is stopped.
            assertTrue(waitUntil(5.seconds) { stub.requested.size == 2 })
            library.catalogs.cancelDownload(second, catalog)
            assertEquals(CatalogEntryControl.Download(null), library.catalogs.control(second, catalog))
            assertEquals("the other download was stopped", CatalogEntryControl.Downloading(null), library.catalogs.control(first, catalog))

            library.catalogs.remove(catalog.id)
            library.catalogs.downloadsSettled()
            assertTrue(library.catalogs.downloads.isEmpty())
            assertTrue(library.books.isEmpty())
            // The one stopped by hand is not among the tasks waited for.
            assertTrue(waitUntil(5.seconds) { library.catalogs.scratch.list().isNullOrEmpty() })
        }
    }

    @Test
    fun `a download signs in to its own catalog, and a book on another host is sent nothing`() {
        val alice = bundled("alice")
        val guarded = Reply.Guarded(username = "reader", password = "maple-street", granted = alice, type = "application/epub+zip")
        val stub = CatalogStub { request -> if (request.url.encodedPath.endsWith(".epub")) guarded else Reply.feed(maple) }
        val other = CatalogStub { guarded }
        withLibrary(stub) { library, _ ->
            library.load()
            val catalog = checkNotNull(
                library.catalogs.add(name = "Maple", found = probe(stub, SignInScheme.CHALLENGE), credentials = "reader" to "maple-street"),
            )

            // The catalog points one book at another host, which asks for a
            // password too. It gets none, and the download fails there.
            val away = entry("urn:test:away", "Away", other.url("/books/alice.epub"))
            library.catalogs.download(away, catalog)
            library.catalogs.downloadsSettled()
            assertEquals(other.credentials.toString(), listOf("-"), other.credentials)
            assertTrue(other.authorizations.isEmpty())
            assertEquals(CatalogEntryControl.Failed("Sign-in needed"), library.catalogs.control(away, catalog))

            val home = entry("urn:test:home", "Home", stub.url("/books/alice.epub"))
            library.catalogs.download(home, catalog)
            library.catalogs.downloadsSettled()
            assertEquals(listOf("reader:maple-street"), stub.credentials)
            assertEquals(1, library.books.size)
            assertNotNull(library.book(fromCatalog = catalog.id, entry = "urn:test:home"))
        }
    }
}
