package com.benjaminissa.issareader.app.model

import com.benjaminissa.issareader.app.AppSuite
import com.benjaminissa.issareader.app.PlaybackSettingsForTests
import com.benjaminissa.issareader.app.ScriptedServer
import com.benjaminissa.issareader.app.SharedFixtures
import com.benjaminissa.issareader.app.close
import com.benjaminissa.issareader.app.mainTest
import com.benjaminissa.issareader.app.temporaryDirectory
import com.benjaminissa.issareader.app.testApp
import com.benjaminissa.issareader.app.testScope
import com.benjaminissa.issareader.app.waitUntil
import com.benjaminissa.issareader.core.download.BookContentService
import com.benjaminissa.issareader.core.model.AudiobookManifest
import com.benjaminissa.issareader.core.model.Book
import com.benjaminissa.issareader.core.model.ReadiumLocator
import com.benjaminissa.issareader.core.model.StoredPosition
import com.benjaminissa.issareader.core.networking.Endpoint
import com.benjaminissa.issareader.core.store.LibraryStore
import com.benjaminissa.issareader.epub.EpubPackage
import com.benjaminissa.issareader.epub.SmilParser
import com.benjaminissa.issareader.playback.AudioExtraction
import com.benjaminissa.issareader.testing.Fixtures
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.withTimeout
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNotSame
import org.junit.Assert.assertNull
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.util.UUID
import kotlin.time.Duration.Companion.milliseconds
import kotlin.time.Duration.Companion.minutes
import kotlin.time.Duration.Companion.seconds

/**
 * Listen starts from the newest place, not the one this device last held
 * (F007). The book's place was taken from the app's copy, which only a library
 * refresh brought up to date: read on another device, then press Listen here,
 * and the audiobook started from the older place and its writer saved that
 * over the newer one fifteen seconds later.
 *
 * The audiobook is a downloaded one with its kept manifest (two tracks of one
 * second each, played as one two-second file), as `OfflineAudiobookTest` plays
 * it; the server answers the book's own route with whatever place the test
 * gives it.
 */
class ListeningFreshPlaceTest : AppSuite() {
    private val settings = PlaybackSettingsForTests.make()

    /** Two seconds of 8 kHz mono silence: a file the frame walk can measure. */
    private fun wave(): ByteArray {
        val data = ByteArray(16_000)
        val header = ByteBuffer.allocate(44).order(ByteOrder.LITTLE_ENDIAN)
        header.put("RIFF".toByteArray()).putInt(36 + data.size).put("WAVE".toByteArray())
        header.put("fmt ".toByteArray()).putInt(16).putShort(1).putShort(1).putInt(8_000).putInt(8_000).putShort(1).putShort(8)
        header.put("data".toByteArray()).putInt(data.size)
        return header.array() + data
    }

    private fun twoTracks() = AudiobookManifest(
        AudiobookManifest.Metadata(),
        listOf(
            AudiobookManifest.Track(href = "a.mp3", type = "audio/mpeg", duration = 1.0),
            AudiobookManifest.Track(href = "b.mp4", type = "audio/mp4", duration = 1.0),
        ),
    )

    private fun audioPlace(href: String, type: String, progression: Double, total: Double) = ReadiumLocator(
        href = href, type = type,
        locations = ReadiumLocator.Locations(progression = progression, totalProgression = total),
    )

    /** Half-way through the first track: a quarter of the book. Where this device left it. */
    private val localPlace = audioPlace("a.mp3", "audio/mpeg", 0.5, 0.25)

    /** Half-way through the second track: three quarters. Where another device left it, later. */
    private val serverPlace = audioPlace("b.mp4", "audio/mp4", 0.5, 0.75)

    private class Fixture(val scope: CoroutineScope, val uuid: String = UUID.randomUUID().toString()) {
        val server = ScriptedServer()
        val directory: File = temporaryDirectory("fresh-place")
        val file: File = BookContentService.localUrl(
            BookContentService.defaultDirectory().also { it.mkdirs() }, uuid, BookContentService.Format.AUDIOBOOK,
        )
        val bookPath: String get() = Endpoint.book(uuid)

        fun bookRequests(): Int = server.requests().count { it.method == "GET" && it.path == bookPath }

        fun positionWrites() = server.requests().filter { it.method == "POST" && it.path.endsWith("/positions") }

        fun clean() {
            server.close()
            BookContentService.removeDownload(uuid, BookContentService.Format.AUDIOBOOK)
            BookContentService.removeDownload(uuid, BookContentService.Format.READALOUD)
            AudioExtraction.removeExtractedAudio(uuid)
            directory.deleteRecursively()
            scope.close()
        }
    }

    /** The server's answer to the book's own route from now on: the book with this place. */
    private fun serve(fixture: Fixture, locator: ReadiumLocator, timestamp: Double, readaloud: Boolean = false) {
        fixture.server.answer(
            fixture.bookPath,
            json = ScriptedServer.book(fixture.uuid, "Fresh", locator, timestamp, audiobook = !readaloud, readaloud = readaloud),
        )
    }

    /** An app signed in to the fixture's server, the audiobook downloaded, and this device's copy at [localPlace]. */
    private fun app(fixture: Fixture): AppModel {
        fixture.file.writeBytes(wave())
        BookContentService.saveManifest(twoTracks(), fixture.uuid)
        val app = testApp(fixture.scope)
        app.useStore(LibraryStore("fresh-place", fixture.directory))
        app.session = fixture.server.session()
        app.serverAddress = fixture.server.url.toString()
        app.books = listOf(
            SharedFixtures.book("Fresh", uuid = fixture.uuid, audiobook = true)
                .copy(position = StoredPosition(locator = localPlace, timestamp = LOCAL_STAMP)),
        )
        return app
    }

    private fun Fixture.book(app: AppModel): Book = app.books.single { it.uuid == uuid }

    /** Another device's newer place is where listening starts, and the writer may save it. */
    @Test
    fun aNewerPlaceOnTheServerIsWhereListeningStarts() = mainTest {
        val fixture = Fixture(testScope())
        try {
            val app = app(fixture)
            serve(fixture, serverPlace, SERVER_STAMP)

            app.startListening(fixture.book(app), NowPlayingController(fixture.scope), settings)

            assertNull("listening said: ${app.listeningError}", app.listeningError)
            assertEquals("the start read the device's older copy", SERVER_STAMP, app.listeningBook?.position?.timestamp)
            assertEquals("it played from the older place", 0.75, checkNotNull(app.listening).bookProgress, 0.01)

            // The writer's first tick is the newer place, and the guard lets it through.
            app.flushOpenReaders()
            val body = fixture.positionWrites().lastOrNull()?.body
            assertNotNull("nothing was written", body)
            assertTrue(body!!, body.contains("b.mp4") && body.contains("\"totalProgression\":0.75"))
            assertEquals(0.75, app.positionGuards["${fixture.uuid}#audio"]?.highWater ?: -1.0, 0.01)
        } finally {
            fixture.clean()
        }
    }

    /** A server slower than the wait leaves the start where this device left it; the late answer still lands. */
    @Test
    fun anAnswerThatComesTooLateLeavesTheLocalPlace() = mainTest {
        val fixture = Fixture(testScope())
        try {
            val app = app(fixture)
            serve(fixture, serverPlace, SERVER_STAMP)
            fixture.server.hold(fixture.bookPath)
            app.listeningPlaceWait = 200.milliseconds

            withTimeout(10.seconds) { app.startListening(fixture.book(app), NowPlayingController(fixture.scope), settings) }

            assertNull("listening said: ${app.listeningError}", app.listeningError)
            assertEquals(LOCAL_STAMP, app.listeningBook?.position?.timestamp)
            assertEquals(0.25, checkNotNull(app.listening).bookProgress, 0.01)
            assertTrue("the server was never asked", waitUntil { fixture.server.held(fixture.bookPath) == 1 })

            fixture.server.release(fixture.bookPath)
            assertTrue("the late answer was dropped", waitUntil { fixture.book(app).position?.timestamp == SERVER_STAMP })
        } finally {
            fixture.clean()
        }
    }

    /**
     * Play on a headset with the app not running waits for nothing: that start
     * runs under the platform's deadline. The question is still asked.
     */
    @Test
    fun aStartWithNoTimeToSpareWaitsForNothing() = mainTest {
        val fixture = Fixture(testScope())
        try {
            val app = app(fixture)
            serve(fixture, serverPlace, SERVER_STAMP)
            fixture.server.hold(fixture.bookPath)
            // Were it waited for, the start would outlast the timeout below.
            app.listeningPlaceWait = 30.seconds

            withTimeout(10.seconds) {
                app.startListening(fixture.book(app), NowPlayingController(fixture.scope), settings, waitForServer = false)
            }

            assertNull("listening said: ${app.listeningError}", app.listeningError)
            assertEquals(LOCAL_STAMP, app.listeningBook?.position?.timestamp)
            assertTrue("the server was never asked", waitUntil { fixture.server.held(fixture.bookPath) == 1 })
            fixture.server.release(fixture.bookPath)
        } finally {
            fixture.clean()
        }
    }

    /** Listen again after a long pause, with the book read on elsewhere meanwhile: a new engine, from the newer place. */
    @Test
    fun aLongPauseAndANewerPlaceStartAfresh() = mainTest {
        val fixture = Fixture(testScope())
        try {
            val app = app(fixture)
            // The server agrees with the device at first.
            serve(fixture, localPlace, LOCAL_STAMP)
            val nowPlaying = NowPlayingController(fixture.scope)
            app.startListening(fixture.book(app), nowPlaying, settings)
            val first = checkNotNull(app.listening)
            assertEquals(0.25, first.bookProgress, 0.01)
            first.player.pause()

            // Read on elsewhere, and six minutes on.
            serve(fixture, serverPlace, SERVER_STAMP)
            val now = app.elapsedMillis()
            app.elapsedMillis = { now + 6.minutes.inWholeMilliseconds }
            app.startListening(fixture.book(app), nowPlaying, settings)

            val second = checkNotNull(app.listening)
            assertNotSame("the paused engine was resumed at the older place", first, second)
            assertEquals(SERVER_STAMP, app.listeningBook?.position?.timestamp)
            assertEquals(0.75, second.bookProgress, 0.01)
        } finally {
            fixture.clean()
        }
    }

    /** A short pause is resumed as it was, and the server is not asked. */
    @Test
    fun aShortPauseResumesTheSameEngineWithoutAsking() = mainTest {
        val fixture = Fixture(testScope())
        try {
            val app = app(fixture)
            serve(fixture, localPlace, LOCAL_STAMP)
            val nowPlaying = NowPlayingController(fixture.scope)
            app.startListening(fixture.book(app), nowPlaying, settings)
            val first = checkNotNull(app.listening)
            first.player.pause()
            val asked = fixture.bookRequests()
            serve(fixture, serverPlace, SERVER_STAMP)

            app.startListening(fixture.book(app), nowPlaying, settings)

            assertSame(first, app.listening)
            assertTrue(first.player.isPlaying)
            assertEquals("a pause of moments asked the server", asked, fixture.bookRequests())
        } finally {
            fixture.clean()
        }
    }

    /**
     * A newer place read on another device, earlier than where this device
     * last listened, lets go of the audio clock's mark: otherwise every
     * listening write from it would be refused until the listener scrubbed.
     */
    @Test
    fun aNewerReadingPlaceLetsGoOfTheListeningMark() = mainTest {
        val fixture = Fixture(testScope())
        try {
            val app = app(fixture)
            val key = "${fixture.uuid}#audio"
            app.positionGuards[key] = AppModel.seededGuard(fixture.book(app), isAudioScaled = true, highWater = 0.9)
            val read = ReadiumLocator(
                href = "OEBPS/ch05.xhtml", type = "application/xhtml+xml",
                locations = ReadiumLocator.Locations(progression = 0.1, totalProgression = 0.5),
            )
            serve(fixture, read, SERVER_STAMP)

            app.startListening(fixture.book(app), NowPlayingController(fixture.scope), settings)

            assertEquals(SERVER_STAMP, app.listeningBook?.position?.timestamp)
            assertEquals("the mark from this device's listening still stands", 0.0, app.positionGuards[key]?.highWater ?: -1.0, 0.0)
        } finally {
            fixture.clean()
        }
    }

    /** The read-along's own chunks are the other way a start plays, and it asks the server just the same. */
    @Test
    fun aDownloadedReadAlongStartsFromTheNewerPlaceToo() = mainTest {
        val fixture = Fixture(testScope())
        try {
            val readalong = Fixtures.epub("readalong.epub")
            readalong.copyTo(
                BookContentService.localUrl(BookContentService.defaultDirectory().also { it.mkdirs() }, fixture.uuid, BookContentService.Format.READALOUD),
                overwrite = true,
            )
            val timeline = SmilParser.timeline(EpubPackage.open(readalong))
            val chapterTwo = checkNotNull(timeline.firstEntryInDocument("OEBPS/ch02.xhtml"))
            val app = testApp(fixture.scope)
            app.useStore(LibraryStore("fresh-place", fixture.directory))
            app.session = fixture.server.session()
            app.serverAddress = fixture.server.url.toString()
            // This device: the top of the book, where a start that cannot place it begins.
            app.books = listOf(
                SharedFixtures.book(
                    "Fresh", uuid = fixture.uuid, readaloud = true,
                    progress = 0.0, positionTimestamp = LOCAL_STAMP, positionHref = "OEBPS/ch01.xhtml",
                ),
            )
            assertTrue(app.playsOwnChunks(fixture.book(app)))
            // Another device: the first sentence of chapter two, later.
            val read = ReadiumLocator(
                href = "OEBPS/ch02.xhtml", type = "application/xhtml+xml",
                locations = ReadiumLocator.Locations(fragments = listOf(chapterTwo.fragmentId), progression = 0.0, totalProgression = 0.7),
            )
            serve(fixture, read, SERVER_STAMP, readaloud = true)

            app.startListening(fixture.book(app), NowPlayingController(fixture.scope), settings)

            assertNull("listening said: ${app.listeningError}", app.listeningError)
            assertEquals("not the read-along's own chunks", BookContentService.Format.READALOUD, app.listeningFormat)
            assertEquals(SERVER_STAMP, app.listeningBook?.position?.timestamp)
            val anchor = checkNotNull(app.listening?.currentAnchor) { "nothing was loaded" }
            assertTrue("started in ${anchor.audioHref}, not chapter two's audio", anchor.audioHref.endsWith(chapterTwo.audioHref.substringAfterLast('/')))
        } finally {
            fixture.clean()
        }
    }

    private companion object {
        /** Realistic epoch milliseconds, a minute apart. */
        const val LOCAL_STAMP = 1_765_000_000_000.0
        const val SERVER_STAMP = LOCAL_STAMP + 60_000
    }
}
