package com.benjaminissa.issareader.app.local

import com.benjaminissa.issareader.app.AppSuite
import com.benjaminissa.issareader.app.LocalFixtures
import com.benjaminissa.issareader.app.PlaybackSettingsForTests
import com.benjaminissa.issareader.app.RecordingPersistence
import com.benjaminissa.issareader.app.SharedFixtures
import com.benjaminissa.issareader.app.close
import com.benjaminissa.issareader.app.mainTest
import com.benjaminissa.issareader.app.testApp
import com.benjaminissa.issareader.app.settle
import com.benjaminissa.issareader.app.testScope
import com.benjaminissa.issareader.app.waitUntil
import com.benjaminissa.issareader.app.model.AppModel
import com.benjaminissa.issareader.app.model.RootScreen
import com.benjaminissa.issareader.app.reader.ReaderModel
import com.benjaminissa.issareader.core.opds.OpdsProbe
import kotlinx.coroutines.Job
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.net.URI
import kotlin.time.Duration.Companion.seconds

/**
 * Where a reader with no server lands, and what is saved when the app goes to
 * the background while signed out. Ported from `LocalBooksRootTests.swift`.
 */
class LocalBooksRootTest : AppSuite() {
    /** A launch opens on the list while it has books, and on sign-in when it has none. */
    @Test
    fun launchRule() {
        val defaults = SharedFixtures.scratchDefaults()
        val route = LocalBooksRoute(defaults)
        route.showsListSignedOut = true

        route.libraryLoaded(hasAnything = true, hasServer = false)
        assertTrue("a reader with books lands on them", route.showsListSignedOut)
        assertTrue("on every later launch too", LocalBooksRoute(defaults).showsListSignedOut)

        route.libraryLoaded(hasAnything = false, hasServer = false)
        assertFalse("an empty list is not the root on a later launch", route.showsListSignedOut)
    }

    /**
     * 1.11.0, 3.5: "This is where the app opens whenever no server is
     * connected, once the first catalog or book exists."
     */
    @Test
    fun `with something here and no server ever connected, a launch opens on the list whatever was remembered`() {
        val route = LocalBooksRoute(SharedFixtures.scratchDefaults())
        assertFalse(route.showsListSignedOut)

        route.libraryLoaded(hasAnything = true, hasServer = false)
        assertTrue(route.showsList)
        assertEquals(RootScreen.LOCAL_BOOKS, RootScreen.forPhase(AppModel.Phase.CHOOSE_SERVER, showsListSignedOut = route.showsList))
    }

    /**
     * A reader whose session has ended is shown that, not their other books:
     * with a server remembered, only what was remembered decides.
     */
    @Test
    fun `with a server remembered, a launch leaves the root as it was remembered`() {
        val route = LocalBooksRoute(SharedFixtures.scratchDefaults())

        route.libraryLoaded(hasAnything = true, hasServer = true)
        assertFalse("books added from Settings must not take over the session-ended notice", route.showsList)
        assertEquals(RootScreen.SIGN_IN, RootScreen.forPhase(AppModel.Phase.EXPIRED, showsListSignedOut = route.showsList))

        route.showsListSignedOut = true
        route.libraryLoaded(hasAnything = true, hasServer = true)
        assertTrue("a reader who signed out with books here still opens on them", route.showsList)
    }

    /** Signing in hands the root back to the library; signing out returns to the books. */
    @Test
    fun phaseRule() {
        val route = LocalBooksRoute(SharedFixtures.scratchDefaults())
        route.showsListSignedOut = true

        route.phaseChanged(AppModel.Phase.SIGNING_IN, AppModel.Phase.READY, hasAnything = true)
        assertFalse(route.showsListSignedOut)
        route.phaseChanged(AppModel.Phase.READY, AppModel.Phase.CHOOSE_SERVER, hasAnything = true)
        assertTrue("signed out with books here, the app opens on them", route.showsListSignedOut)
        route.phaseChanged(AppModel.Phase.READY, AppModel.Phase.CHOOSE_SERVER, hasAnything = false)
        assertFalse("and on sign-in when there are none", route.showsListSignedOut)
        // A connect that fails goes from signing in back to the form: not a sign-out.
        route.showsListSignedOut = true
        route.phaseChanged(AppModel.Phase.SIGNING_IN, AppModel.Phase.CHOOSE_SERVER, hasAnything = false)
        assertTrue(route.showsListSignedOut)
    }

    // Without Storyteller (1.11.0)

    private fun root(route: LocalBooksRoute, phase: AppModel.Phase = AppModel.Phase.CHOOSE_SERVER): RootScreen =
        RootScreen.forPhase(phase, showsListSignedOut = route.showsList, showsAddBooks = route.showsAddBooks)

    /**
     * 3.2: "Shown after the tap, the first time, with no catalogs or books
     * yet." 3.5: "'Add your books' does not come back."
     */
    @Test
    fun `the button leads to Add your books the first time, and to the list ever after`() {
        val defaults = SharedFixtures.scratchDefaults()
        val route = LocalBooksRoute(defaults)

        route.useWithoutStoryteller(hasAnything = false)
        assertTrue(route.showsAddBooks)
        assertFalse(route.showsList)
        assertEquals(RootScreen.ADD_BOOKS, root(route))
        assertFalse("Add your books is not a place to open on", LocalBooksRoute(defaults).showsListSignedOut)

        // A catalog is added: the list, and for good.
        route.contentsChanged(hasAnything = true, hasBookOrCatalog = true)
        assertFalse(route.showsAddBooks)
        assertTrue(route.showsList)
        assertTrue(route.hasAddedBefore)

        // Everything removed again, on a later launch: the button leads to
        // the list, empty as it is.
        val later = LocalBooksRoute(defaults)
        later.libraryLoaded(hasAnything = false, hasServer = false)
        assertFalse(later.showsList)
        later.useWithoutStoryteller(hasAnything = false)
        assertFalse(later.showsAddBooks)
        assertTrue(later.showsList)
    }

    @Test
    fun `a file still being checked shows the list, and settles nothing until it is a book`() {
        val defaults = SharedFixtures.scratchDefaults()
        val route = LocalBooksRoute(defaults)
        route.useWithoutStoryteller(hasAnything = false)

        // Chosen in the picker: its row is on the list, so the list shows.
        route.contentsChanged(hasAnything = true, hasBookOrCatalog = false)
        assertTrue(route.showsList)
        assertFalse(route.showsAddBooks)
        assertFalse("a file that may yet be refused is not a book", route.hasAddedBefore)

        // Refused and dismissed: the list stays for now, empty.
        route.contentsChanged(hasAnything = false, hasBookOrCatalog = false)
        assertTrue(route.showsList)
        // And the next time the button is used with nothing here, the two
        // ways to add are offered again.
        val later = LocalBooksRoute(defaults)
        later.libraryLoaded(hasAnything = false, hasServer = false)
        later.useWithoutStoryteller(hasAnything = false)
        assertTrue(later.showsAddBooks)
    }

    @Test
    fun `with books or a catalog here already, the button goes straight to the list`() {
        val route = LocalBooksRoute(SharedFixtures.scratchDefaults())
        route.useWithoutStoryteller(hasAnything = true)
        assertTrue(route.showsList)
        assertFalse(route.showsAddBooks)
    }

    @Test
    fun `Back on Add your books returns to the sign-in form`() {
        val route = LocalBooksRoute(SharedFixtures.scratchDefaults())
        route.useWithoutStoryteller(hasAnything = false)
        route.showSignIn()
        assertFalse(route.showsAddBooks)
        assertEquals(RootScreen.SIGN_IN, root(route))
    }

    /**
     * The way back is for now, not for good: a reader who looks at the form
     * and leaves still opens on their books.
     */
    @Test
    fun `Connect to a Storyteller server shows the form for now, and the next launch still opens on the books`() {
        val defaults = SharedFixtures.scratchDefaults()
        val route = LocalBooksRoute(defaults)
        route.useWithoutStoryteller(hasAnything = true)

        route.showSignIn()
        assertFalse(route.showsList)
        assertTrue(route.isChoosingServer)
        assertEquals(RootScreen.SIGN_IN, root(route))
        assertTrue("the next launch opens on the books", LocalBooksRoute(defaults).showsList)

        // The button on the form brings the list back.
        route.useWithoutStoryteller(hasAnything = true)
        assertTrue(route.showsList)

        // And signing in ends all of it.
        route.showSignIn()
        route.phaseChanged(AppModel.Phase.SIGNING_IN, AppModel.Phase.READY, hasAnything = true)
        assertFalse(route.showsListSignedOut)
        assertFalse(route.isChoosingServer)
        // Signed out again with books here: back on them.
        route.phaseChanged(AppModel.Phase.READY, AppModel.Phase.CHOOSE_SERVER, hasAnything = true)
        assertTrue(route.showsList)
    }

    @Test
    fun `a catalog counts the way a book does`() = mainTest {
        val scope = testScope()
        val local = LocalFixtures(scope)
        try {
            assertFalse(local.library.hasAnything)
            val probe = OpdsProbe(URI("https://books.example.org/opds"), "Maple Street Library", signIn = null)
            val catalog = checkNotNull(local.library.catalogs.add(name = "Maple Street Library", found = probe))
            assertTrue(local.library.hasAnything)
            assertFalse(local.library.hasBooks)
            // And is still there on the next launch.
            assertTrue(local.relaunched().hasAnything)
            local.library.catalogs.remove(catalog.id)
            assertFalse(local.library.hasAnything)
        } finally {
            local.tearDown()
            scope.close()
        }
    }

    /**
     * Android's own: the window's watch of the library is what moves a reader
     * from "Add your books" to the list, as Swift's root view does.
     */
    @Test
    fun `a catalog added on Add your books takes the window to the list`() = mainTest {
        val scope = testScope()
        val local = LocalFixtures(scope)
        var watching: Job? = null
        try {
            local.library.load()
            val app = testApp(scope)
            app.phase = AppModel.Phase.CHOOSE_SERVER
            val route = LocalBooksRoute(SharedFixtures.scratchDefaults())
            watching = route.observe(app, local.library, scope)
            settle()
            route.useWithoutStoryteller(hasAnything = local.library.hasAnything)
            assertEquals(RootScreen.ADD_BOOKS, root(route))

            val probe = OpdsProbe(URI("https://books.example.org/opds"), "Maple Street Library", signIn = null)
            checkNotNull(local.library.catalogs.add(name = "Maple Street Library", found = probe))

            assertTrue("the window stayed on Add your books", waitUntil(5.seconds) { root(route) == RootScreen.LOCAL_BOOKS })
            assertTrue(route.hasAddedBefore)
        } finally {
            watching?.cancel()
            local.tearDown()
            scope.close()
        }
    }

    /** A book, a missing file or an import in flight is something on the list. */
    @Test
    fun hasAnything() = mainTest {
        val scope = testScope()
        val local = LocalFixtures(scope)
        try {
            assertFalse(local.library.hasAnything)
            local.importAndWait(local.pick("alice"))
            assertTrue(local.library.hasAnything)
        } finally {
            local.tearDown()
            scope.close()
        }
    }

    /**
     * An old undo does not reach a later removal: a removal a later one has
     * carried out cannot be taken back by name, and takes back neither the
     * later removal nor a book already deleted. (Swift's undo-manager half is
     * not ported; see PORTING.md.)
     */
    @Test
    fun staleUndoIsHarmless() = mainTest {
        val scope = testScope()
        val local = LocalFixtures(scope)
        try {
            local.importAndWait(local.pick("alice"))
            local.importAndWait(local.pick("readalong"))
            val first = checkNotNull(local.library.books.firstOrNull { it.title.startsWith("Alice") })
            val second = checkNotNull(local.library.books.firstOrNull { !it.title.startsWith("Alice") })

            local.library.remove(listOf(first.uuid))
            // A second removal carries out the first.
            local.library.remove(listOf(second.uuid))
            local.library.undoRemoval(listOf(first.uuid))

            assertEquals("the stale undo took back the wrong removal", listOf(second.uuid), local.library.pendingRemoval?.books?.map { it.uuid })
            assertNull("a removal already carried out came back", local.library.book(first.uuid))
        } finally {
            local.tearDown()
            scope.close()
        }
    }

    /**
     * Signed out, going to the background saves an open book from the
     * reader's files: what the root's lifecycle handler runs
     * (`AppGraph`'s background flush is `flushOpenReaders`).
     */
    @Test
    fun suspendFlushesSignedOut() = mainTest {
        val scope = testScope()
        val persistence = RecordingPersistence(accepts = true)
        try {
            val app = testApp(scope)
            app.phase = AppModel.Phase.CHOOSE_SERVER
            val model = app.reader(persistence.book, persistence)
            model.open(LocalReaderOpenTest.page)
            assertEquals(ReaderModel.Phase.Ready, model.phase)
            assertEquals(0, persistence.positions)
            // Read on a page, so there is a place to save.
            model.go(toChapter = 1)
            model.cancelPendingSave()

            app.flushOpenReaders()

            assertTrue(
                "the open local book was not saved on the way to the background",
                waitUntil(5.seconds) { persistence.positions > 0 },
            )
        } finally {
            persistence.tearDown()
            scope.close()
        }
    }
}

/**
 * The joins between the local library and the rest of the app. Ported from
 * `LocalBooksWiringTests.swift`, less the answer notification's routing,
 * which is the Ask port's.
 */
class LocalBooksWiringTest : AppSuite() {
    private val uuid = "33333333-3333-4333-8333-333333333333"

    /** The wiring hands the local library to the app at launch. */
    @Test
    fun wiringHandsTheLibraryOver() = mainTest {
        val scope = testScope()
        val local = LocalFixtures(scope)
        try {
            val app = testApp(scope)
            val settings = PlaybackSettingsForTests.make()
            LocalBooksWiring.connect(app, local.library, settings, ask = null, scope = scope)
            assertNotNull("a removed book's reader would be left playing", local.library.onRemove)
            assertNotNull("a removed book's index, style and level would stay", local.library.onForget)
            assertTrue("the local library never loaded", waitUntil(10.seconds) { local.library.isLoaded })
            app.localBooksLoaded()

            local.library.setBooksForTesting(listOf(SharedFixtures.book("Dracula", uuid = uuid)))
            assertTrue("an account's exit would not know which books are the device's", uuid in app.localBookUuids())
            assertEquals(local.library.uuids, app.localBookUuids())
        } finally {
            local.tearDown()
            scope.close()
        }
    }

    /** The list's place as the root is remembered, and a book opens by uuid. */
    @Test
    fun routeRemembers() {
        val defaults = SharedFixtures.scratchDefaults()
        val route = LocalBooksRoute(defaults)
        assertFalse(route.showsListSignedOut)
        route.showsListSignedOut = true
        assertTrue(LocalBooksRoute(defaults).showsListSignedOut)
        route.open(uuid)
        assertEquals(uuid, route.openBook)
    }
}

/**
 * What a window's root shows, and what happens to a book from the reader's
 * files open over it. Ported from `RootWindowTests.swift`: the root's
 * decisions, without the hosted SwiftUI window.
 */
class RootWindowTest : AppSuite() {
    /** Every signed-out phase is the one sign-in screen, or the books from Files. */
    @Test
    fun signedOutPhasesShareOneScreen() {
        for (phase in listOf(AppModel.Phase.EXPIRED, AppModel.Phase.SIGNING_IN, AppModel.Phase.CHOOSE_SERVER)) {
            assertEquals("$phase", RootScreen.SIGN_IN, RootScreen.forPhase(phase, showsListSignedOut = false))
            assertEquals("$phase", RootScreen.LOCAL_BOOKS, RootScreen.forPhase(phase, showsListSignedOut = true))
        }
        assertEquals(RootScreen.LIBRARY, RootScreen.forPhase(AppModel.Phase.READY, showsListSignedOut = true))
        assertEquals(RootScreen.LAUNCHING, RootScreen.forPhase(AppModel.Phase.LAUNCHING, showsListSignedOut = true))
    }

    /**
     * "Add your books" is what the reader asked for a moment ago, so it
     * comes before the list in every signed-out phase, and never over the
     * library or the launch.
     */
    @Test
    fun `Add your books is a signed-out screen, ahead of the list`() {
        for (phase in listOf(AppModel.Phase.EXPIRED, AppModel.Phase.SIGNING_IN, AppModel.Phase.CHOOSE_SERVER)) {
            for (showsList in listOf(true, false)) {
                assertEquals("$phase", RootScreen.ADD_BOOKS, RootScreen.forPhase(phase, showsListSignedOut = showsList, showsAddBooks = true))
            }
        }
        assertEquals(RootScreen.LIBRARY, RootScreen.forPhase(AppModel.Phase.READY, showsListSignedOut = false, showsAddBooks = true))
        assertEquals(RootScreen.LAUNCHING, RootScreen.forPhase(AppModel.Phase.LAUNCHING, showsListSignedOut = false, showsAddBooks = true))
    }

    /** R-42: a book removed while its reader is open takes the reader with it. */
    @Test
    fun removedBookClosesItsReader() = mainTest {
        val scope = testScope()
        val local = LocalFixtures(scope)
        var watching: Job? = null
        try {
            local.library.load()
            local.importAndWait(local.pick("alice"))
            val book = checkNotNull(local.library.books.firstOrNull())
            val app = testApp(scope)
            app.phase = AppModel.Phase.CHOOSE_SERVER
            val route = LocalBooksRoute(SharedFixtures.scratchDefaults())
            watching = route.observe(app, local.library, scope)

            route.open(book.uuid)
            assertEquals(book.uuid, route.openBook)

            local.library.remove(listOf(book.uuid))

            assertTrue("the window was left on a reader for a book that is gone", waitUntil(5.seconds) { route.openBook == null })
        } finally {
            watching?.cancel()
            local.tearDown()
            scope.close()
        }
    }

    /**
     * The launch rule is the launch's. A window comes back on a rotation, and
     * on E-Ink mode's restart from the settings sheet, and a reader looking at
     * their empty list stays there.
     */
    @Test
    fun aWindowComingBackIsNotALaunch() = mainTest {
        val scope = testScope()
        val local = LocalFixtures(scope)
        var watching: Job? = null
        try {
            local.library.load()
            val app = testApp(scope)
            app.phase = AppModel.Phase.CHOOSE_SERVER
            val route = LocalBooksRoute(SharedFixtures.scratchDefaults())
            route.showsListSignedOut = true
            watching = route.observe(app, local.library, scope)
            assertTrue("a launch on an empty list opens on sign-in", waitUntil(5.seconds) { !route.showsListSignedOut })

            // "Use Issa Reader without Storyteller", and then the window restarts.
            route.showsListSignedOut = true
            watching.cancel()
            watching = route.observe(app, local.library, scope)
            assertFalse("the restart sent the reader back to sign-in", waitUntil(1.seconds) { !route.showsListSignedOut })
        } finally {
            watching?.cancel()
            local.tearDown()
            scope.close()
        }
    }

    /** R-43: a server book's link takes down the local reader to be seen. */
    @Test
    fun serverLinkClosesTheLocalReader() = mainTest {
        val scope = testScope()
        val local = LocalFixtures(scope)
        try {
            local.library.load()
            local.importAndWait(local.pick("alice"))
            val book = checkNotNull(local.library.books.firstOrNull())
            val app = testApp(scope)
            val server = SharedFixtures.book("Dracula", uuid = "server-dracula")
            app.books = listOf(server)
            app.rebuildDerived()
            app.phase = AppModel.Phase.READY
            val route = LocalBooksRoute(SharedFixtures.scratchDefaults())
            route.open(book.uuid)

            app.requestBook(server.uuid, AppModel.PendingBook.Destination.DETAILS)
            val taken = route.takePendingBook(app)

            assertEquals("the link was never taken", server.uuid, taken?.first?.uuid)
            assertNull(app.pendingBook)
            assertNull("the server book was pushed underneath the local reader", route.openBook)
        } finally {
            local.tearDown()
            scope.close()
        }
    }
}
