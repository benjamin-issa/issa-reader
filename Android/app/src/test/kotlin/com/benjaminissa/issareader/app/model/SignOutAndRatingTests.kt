package com.benjaminissa.issareader.app.model

import com.benjaminissa.issareader.app.AppSuite
import com.benjaminissa.issareader.app.ScriptedServer
import com.benjaminissa.issareader.app.SharedFixtures
import com.benjaminissa.issareader.app.TestTokens
import com.benjaminissa.issareader.app.Answer
import com.benjaminissa.issareader.app.StubServer
import com.benjaminissa.issareader.app.close
import com.benjaminissa.issareader.app.mainTest
import com.benjaminissa.issareader.app.temporaryDirectory
import com.benjaminissa.issareader.app.testApp
import com.benjaminissa.issareader.app.testScope
import com.benjaminissa.issareader.app.waitUntil
import com.benjaminissa.issareader.core.IssaJson
import com.benjaminissa.issareader.core.download.BookContentService
import com.benjaminissa.issareader.core.model.PersonalRating
import com.benjaminissa.issareader.core.networking.Endpoint
import com.benjaminissa.issareader.core.store.LibraryStore
import com.benjaminissa.issareader.core.sync.MutationDrain
import com.benjaminissa.issareader.core.sync.MutationQueue
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.async
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File
import java.util.UUID
import kotlin.time.Duration.Companion.milliseconds

/**
 * What must not survive a sign-out. Ported from `SignOutStateTests.swift`.
 */
class SignOutStateTest : AppSuite() {
    /** A pending deep link does not survive into the next account. */
    @Test
    fun pendingBookIsCleared() = mainTest {
        val scope = testScope()
        val app = testApp(scope)
        app.requestBook("11111111-1111-4111-8111-111111111111", AppModel.PendingBook.Destination.READ)
        assertNotNull("the link has to be armed for the test to mean anything", app.pendingBook)

        app.signOut(keepDownloads = true)
        assertNull(app.pendingBook)
        scope.close()
    }

    /** The catalogue and everything derived from it is dropped. */
    @Test
    fun catalogueStateIsCleared() = mainTest {
        val scope = testScope()
        val app = testApp(scope)
        app.ratings = app.ratings + ("11111111-1111-4111-8111-111111111111" to PersonalRating(4.0))

        app.signOut(keepDownloads = true)
        assertTrue(app.books.isEmpty())
        assertTrue(app.ratings.isEmpty())
        assertTrue(app.statuses.isEmpty())
        assertNull(app.loadError)
        scope.close()
    }

    /** A sign-out that keeps the downloads leaves them on the device, and listed. */
    @Test
    fun keptDownloadsStayOnTheDevice() = mainTest {
        val scope = testScope()
        val app = testApp(scope)
        val uuid = UUID.randomUUID().toString()
        val directory = BookContentService.defaultDirectory()
        directory.mkdirs()
        val file = BookContentService.localUrl(directory, uuid, BookContentService.Format.EBOOK)
        file.writeBytes(ByteArray(32))

        app.signOut(keepDownloads = true)

        assertTrue("a sign-out asked to keep the downloads deleted the app's own", file.exists())
        assertTrue("a download kept on the device was dropped from the shelves", uuid in app.downloadedUuids)
        scope.close()
    }

    /** Per-book reader styles are told to go too. */
    @Test
    fun perBookStylesAreNotified() = mainTest {
        val scope = testScope()
        val centre = SignOutCentre()
        val app = testApp(scope, centre = centre)
        var received = false
        val token = centre.observe { received = true }
        try {
            app.signOut(keepDownloads = true)
            assertTrue("PlaybackSettings.bookStyles is keyed by book uuid like the rest", received)
        } finally {
            token.close()
            scope.close()
        }
    }

    /**
     * The store a sign-out lets go of is closed, not left to the collector:
     * an open connection on the file kept contending for its locks with the
     * next account's.
     */
    @Test
    fun theStoreASignOutLetsGoOfIsClosed() = mainTest {
        val scope = testScope()
        val app = testApp(scope)
        val directory = temporaryDirectory("sign-out-store")
        val store = LibraryStore("https://departed.storyteller.test", directory)
        app.useStore(store)

        app.signOut(keepDownloads = true)

        assertTrue(
            "the departed account's store is still open",
            waitUntil { runCatching { store.allBooks() }.isFailure },
        )
        scope.close()
        directory.deleteRecursively()
    }

    /**
     * And so is the one a connect to another server replaces. The new store
     * is another connection, to another file, and stays open.
     */
    @Test
    fun theStoreAServerSwitchReplacesIsClosed() = mainTest {
        val scope = testScope()
        val app = testApp(scope)
        val directory = temporaryDirectory("switch-store")
        val departed = LibraryStore("https://departed.storyteller.test", directory)
        app.useStore(departed)
        val server = StubServer { Answer(401) }

        app.connect(server.url.toString())

        val arrived = checkNotNull(app.store)
        assertTrue("connect has to have opened the second server's store", arrived !== departed)
        assertTrue(
            "the first server's store is still open",
            waitUntil { runCatching { departed.allBooks() }.isFailure },
        )
        assertTrue("the second server's store was closed with it", runCatching { arrived.allBooks() }.isSuccess)
        server.close()
        scope.close()
        directory.deleteRecursively()
    }
}

/**
 * A rating keeps the reader's last choice, against an older rating still on
 * its way into the queue and against a refresh in flight. Ported from
 * `RatingRaceTests.swift`.
 */
class RatingRaceTest : AppSuite() {
    private val uuid = "66666666-6666-4666-8666-666666666666"

    private class Fixture(val app: AppModel, val server: ScriptedServer, val store: LibraryStore, val directory: File, val scope: CoroutineScope) {
        /** The queued rating: null when there is no row, a row whose rating may itself be null otherwise. */
        suspend fun queuedRating(uuid: String): Pair<Double?, Unit>? = queuedPayload(uuid)?.let { it.rating to Unit }

        suspend fun queuedPayload(uuid: String): MutationDrain.RatingPayload? =
            MutationQueue(store).use { it.pending() }.firstOrNull { it.kind == MutationQueue.Kind.RATING && it.bookUuid == uuid }
                ?.let { IssaJson.decodeFromString(MutationDrain.RatingPayload.serializer(), it.payload.decodeToString()) }

        fun tearDown() {
            server.close()
            directory.deleteRecursively()
            scope.close()
        }
    }

    private fun fixture(): Fixture {
        val scope = testScope()
        val server = ScriptedServer()
        server.answer(Endpoint.books, json = listOf(ScriptedServer.book(uuid, "Dracula")))
        // The server holds no rating for the book.
        server.answer(Endpoint.userRatings, json = emptyList<Any>())
        val directory = temporaryDirectory("rating-race")
        val store = LibraryStore(server.url.toString(), directory)
        val tokens = TestTokens()
        val app = testApp(scope, keychain = tokens)
        app.useStore(store)
        app.session = server.session(storing = "token-A", keychain = tokens)
        app.books = listOf(SharedFixtures.book("Dracula", uuid = uuid))
        app.rebuildDerived()
        return Fixture(app, server, store, directory, scope)
    }

    /** An older rating that resumes after a newer one does not replace it in the queue. */
    @Test
    fun anOlderRatingDoesNotReplaceANewerOne() = mainTest {
        val fixture = fixture()
        try {
            fixture.server.refuseWrites()
            val app = fixture.app
            val book = checkNotNull(app.bookByUuid[uuid])
            val hold = FirstArrivalHold()
            app.beforeQueueingRating = { hold.arrive() }

            val older = fixture.scope.async { app.setRating(4.0, book) }
            assertTrue("the four has to be waiting to queue", waitUntil { hold.arrivals == 1 })
            app.setRating(5.0, book)
            hold.release()
            older.await()

            assertEquals("the older rating was queued last and replaced the newer one", 5.0, fixture.queuedRating(uuid)?.first)
            assertEquals(5.0, app.ratings[uuid]?.rating)
            assertEquals(5.0, fixture.store.ratings()[uuid]?.rating)
        } finally {
            fixture.tearDown()
        }
    }

    /**
     * Only what changed is sent, so the one that queues has to speak for both: a
     * review saved, and a star tapped before it reached the queue.
     */
    @Test
    fun aReviewSavedJustBeforeAStarIsSentWithIt() = mainTest {
        val fixture = fixture()
        try {
            fixture.server.refuseWrites()
            val app = fixture.app
            val book = checkNotNull(app.bookByUuid[uuid])
            val hold = FirstArrivalHold()
            app.beforeQueueingRating = { hold.arrive() }

            val review = fixture.scope.async { app.setPersonalRating(PersonalRating(4.0, "Good."), book) }
            assertTrue("the review has to be waiting to queue", waitUntil { hold.arrivals == 1 })
            app.setRating(5.0, book)
            hold.release()
            review.await()

            val sent = checkNotNull(fixture.queuedPayload(uuid))
            assertEquals(5.0, sent.rating)
            assertEquals("Good.", sent.review)
            assertEquals(setOf(PersonalRating.Field.RATING, PersonalRating.Field.REVIEW), sent.fields)
            assertEquals(PersonalRating(5.0, "Good."), fixture.store.ratings()[uuid])
        } finally {
            fixture.tearDown()
        }
    }

    /** A rating set and sent while the library was being fetched is kept. */
    @Test
    fun aRatingSetDuringARefreshIsKept() = mainTest {
        val fixture = fixture()
        try {
            val app = fixture.app
            val book = checkNotNull(app.bookByUuid[uuid])
            fixture.server.hold(Endpoint.userRatings)

            val refreshing = fixture.scope.async { app.refreshLibrary() }
            assertTrue("the ratings fetch has to be in flight", waitUntil { fixture.server.held(Endpoint.userRatings) == 1 })
            app.setRating(5.0, book)
            assertNull("the server took the rating, so it has left the queue", fixture.queuedRating(uuid))
            fixture.server.release(Endpoint.userRatings)
            refreshing.await()

            assertEquals("an answer older than the reader's rating took it off the screen", 5.0, app.ratings[uuid]?.rating)
        } finally {
            fixture.tearDown()
        }
    }
}

/** What is still queued when the reader signs out. */
class SignOutSendsUnsentTest : AppSuite() {
    private val uuid = "77777777-7777-4777-8777-777777777777"

    private class Fixture(val app: AppModel, val server: ScriptedServer, val directory: File, val scope: CoroutineScope) {
        fun tearDown() {
            server.close()
            directory.deleteRecursively()
            scope.close()
        }
    }

    /** A signed-in reader with a rating the server has not taken: the write was refused, so it is queued. */
    private suspend fun fixtureWithAnUnsentRating(): Fixture {
        val scope = testScope()
        val server = ScriptedServer()
        server.answer(Endpoint.books, json = listOf(ScriptedServer.book(uuid, "Dracula")))
        server.answer(Endpoint.userRatings, json = emptyList<Any>())
        val directory = temporaryDirectory("sign-out-unsent")
        val tokens = TestTokens()
        val app = testApp(scope, keychain = tokens)
        app.useStore(LibraryStore(server.url.toString(), directory))
        app.session = server.session(storing = "token-A", keychain = tokens)
        app.books = listOf(SharedFixtures.book("Dracula", uuid = uuid))
        app.rebuildDerived()
        server.refuseWrites()
        app.setRating(5.0, checkNotNull(app.bookByUuid[uuid]))
        assertEquals("the rating has to be waiting in the queue", 1, app.pendingWrites)
        server.acceptWrites()
        return Fixture(app, server, directory, scope)
    }

    private fun ratingWrites(server: ScriptedServer) =
        server.requests().filter { it.method == "PUT" && it.path == Endpoint.rating(uuid) && it.bearer == "token-A" }

    /** A change the reader made while offline reaches the server before the token is revoked. */
    @Test
    fun anUnsentChangeIsSentBeforeSigningOut() = mainTest {
        val fixture = fixtureWithAnUnsentRating()
        try {
            val before = ratingWrites(fixture.server).size

            fixture.app.signOut(keepDownloads = true)

            assertEquals("the queued rating was thrown away with the account", before + 1, ratingWrites(fixture.server).size)
            assertEquals(AppModel.Phase.CHOOSE_SERVER, fixture.app.phase)
        } finally {
            fixture.tearDown()
        }
    }

    private fun positionWrites(server: ScriptedServer) =
        server.requests().filter { it.method == "POST" && it.path == Endpoint.positions(uuid) && it.bearer == "token-A" }

    /** The page a reader turned to a moment ago, still waiting on its debounce, goes out with the queue. */
    @Test
    fun anOpenReadersUnsavedPlaceIsSentBeforeSigningOut() = mainTest {
        val fixture = fixtureWithAnUnsentRating()
        try {
            val book = checkNotNull(fixture.app.bookByUuid[uuid])
            val model = fixture.app.reader(book, checkNotNull(fixture.app.session))
            model.epubPackage = com.benjaminissa.issareader.epub.EpubPackage.open(com.benjaminissa.issareader.testing.Fixtures.epub("readalong.epub"))
            model.resize(com.benjaminissa.issareader.app.reader.PageSize(340.0, 560.0))
            model.go(toChapter = 1)
            assertEquals("nothing has been sent yet", 0, positionWrites(fixture.server).size)

            fixture.app.signOut(keepDownloads = true)

            assertTrue("the last page turned was lost with the account", positionWrites(fixture.server).isNotEmpty())
        } finally {
            fixture.tearDown()
        }
    }

    /** What the send touches is the app's own state, so it runs where that state lives, not on a pool thread. */
    @Test
    fun theSendRunsOnTheMainThread() = mainTest {
        val fixture = fixtureWithAnUnsentRating()
        try {
            val main = Thread.currentThread()
            val threads = ArrayList<Thread>()
            fixture.app.logFlush = { threads.add(Thread.currentThread()) }

            fixture.app.signOut(keepDownloads = true)

            assertTrue("the send ran", threads.isNotEmpty())
            assertTrue("and on the main thread", threads.all { it === main })
        } finally {
            fixture.tearDown()
        }
    }

    /** A send still out when the bound ends belongs to the account that left: it publishes nothing of its own. */
    @Test
    fun aSendThatOutlivesTheBoundLeavesNoCountBehind() = mainTest {
        val fixture = fixtureWithAnUnsentRating()
        try {
            fixture.app.signOutSendLimit = 300.milliseconds
            fixture.server.hold(Endpoint.rating(uuid))

            fixture.app.signOut(keepDownloads = true)
            assertEquals("the departed account's count outlived it", 0, fixture.app.pendingWrites)

            // The next account queues a write of its own, then the old send finishes.
            val other = "88888888-8888-4888-8888-888888888888"
            val directory = temporaryDirectory("sign-out-unsent-next")
            try {
                fixture.app.useStore(LibraryStore(fixture.server.url.toString(), directory))
                fixture.app.session = fixture.server.session(storing = "token-B")
                fixture.app.books = listOf(SharedFixtures.book("Carmilla", uuid = other))
                fixture.app.rebuildDerived()
                fixture.server.refuseWrites()
                fixture.app.setRating(4.0, checkNotNull(fixture.app.bookByUuid[other]))
                assertEquals("the next account's write is waiting", 1, fixture.app.pendingWrites)

                fixture.server.release(Endpoint.rating(uuid))
                kotlinx.coroutines.delay(400.milliseconds)

                assertEquals("the old send's end rewrote the next account's count", 1, fixture.app.pendingWrites)
            } finally {
                directory.deleteRecursively()
            }
        } finally {
            fixture.server.release(Endpoint.rating(uuid))
            fixture.tearDown()
        }
    }

    /** A server that does not answer holds the sign-out for the bound and no longer. */
    @Test
    fun aServerThatDoesNotAnswerDoesNotHoldSigningOutBeyondTheBound() = mainTest {
        val fixture = fixtureWithAnUnsentRating()
        try {
            fixture.app.signOutSendLimit = 300.milliseconds
            fixture.server.hold(Endpoint.rating(uuid))

            fixture.app.signOut(keepDownloads = true)

            assertEquals("the send was waiting on the server", 1, fixture.server.held(Endpoint.rating(uuid)))
            assertEquals("signing out waited for a server that was not answering", AppModel.Phase.CHOOSE_SERVER, fixture.app.phase)
        } finally {
            fixture.server.release(Endpoint.rating(uuid))
            fixture.tearDown()
        }
    }
}

/** Holds the first arrival at a seam until released, and lets every later one straight through. Main-thread only. */
class FirstArrivalHold {
    var arrivals = 0
        private set
    private var released = false
    private val gate = CompletableDeferred<Unit>()

    suspend fun arrive() {
        arrivals += 1
        if (arrivals != 1 || released) return
        gate.await()
    }

    fun release() {
        released = true
        gate.complete(Unit)
    }
}
