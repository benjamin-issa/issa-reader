package com.benjaminissa.issareader.core.download

import com.benjaminissa.issareader.core.assertThrowing
import com.benjaminissa.issareader.core.bookJson
import com.benjaminissa.issareader.core.decodeBook
import com.benjaminissa.issareader.core.model.Book
import com.benjaminissa.issareader.core.model.BookFormat
import com.benjaminissa.issareader.core.model.ReadiumLocator
import com.benjaminissa.issareader.core.model.StoredPosition
import com.benjaminissa.issareader.core.networking.ApiClient
import com.benjaminissa.issareader.core.networking.TokenProviding
import com.benjaminissa.issareader.core.temporaryDirectory
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File
import java.io.IOException
import java.net.URI
import java.nio.file.Files
import java.nio.file.attribute.PosixFilePermissions

/**
 * What a book can actually serve: what the app is willing to promise about a
 * book, and which file it opens. Ported from `BookFormatTests.swift`.
 *
 * Both questions used to be answered without consulting `missing`, which is
 * how an audiobook-only book came to offer "Read" and how a book the server
 * had lost still started a download that 404'd.
 */
class BookFormatTest {
    private class Edition(val filepath: String? = null, val aligned: Boolean = false, val missing: Boolean? = null)

    private fun book(ebook: Edition? = null, readaloud: Edition? = null, audiobook: Edition? = null): Book {
        val json = bookJson(uuid = "u", title = "A Book")
        if (ebook != null) {
            val edition = mutableMapOf<String, Any?>("uuid" to "e", "identifiers" to emptyList<Any>())
            ebook.missing?.let { edition["missing"] = it }
            json["ebook"] = edition
        }
        if (readaloud != null) {
            val edition = mutableMapOf<String, Any?>(
                "uuid" to "r", "identifiers" to emptyList<Any>(),
                "status" to if (readaloud.aligned) "ALIGNED" else "PROCESSING",
            )
            readaloud.filepath?.let { edition["filepath"] = it }
            readaloud.missing?.let { edition["missing"] = it }
            json["readaloud"] = edition
        }
        if (audiobook != null) {
            val edition = mutableMapOf<String, Any?>("uuid" to "a", "identifiers" to emptyList<Any>())
            audiobook.filepath?.let { edition["filepath"] = it }
            audiobook.missing?.let { edition["missing"] = it }
            json["audiobook"] = edition
        }
        return decodeBook(json)
    }

    // Which file the reader opens

    /**
     * The server's status is about the copy it is building. A re-alignment
     * keeps `filepath` and reports PROCESSING for as long as it runs, and the
     * finished read-along on this device is no less readable for that. Sent to
     * the ebook, a reader offline with no ebook downloaded could not open a
     * book they had on the device.
     */
    @Test
    fun `a read-along on the device is read while the server redoes its own`() {
        val directory = temporaryDirectory("issa-format")
        try {
            val content = BookContentService(ApiClient(baseUrl = URI("file:///tmp/does-not-matter"), tokens = NoTokens()), directory)
            val subject = book(ebook = Edition(), readaloud = Edition(filepath = "r.epub", aligned = false))

            assertEquals("not on the device yet", BookContentService.Format.EBOOK, content.preferredReadingFormat(subject))

            content.localUrl(subject, BookContentService.Format.READALOUD).writeBytes(ByteArray(1))

            assertEquals(BookContentService.Format.READALOUD, content.preferredReadingFormat(subject))
            assertEquals(
                "what is asked of a book alone still goes by the server's word",
                BookContentService.Format.EBOOK, BookContentService.preferredReadingFormat(subject),
            )
        } finally {
            directory.deleteRecursively()
        }
    }

    /** An audiobook-only book has nothing to read: the reader offered "Read" and failed on the next screen. */
    @Test
    fun audiobookOnlyHasNoReadingFormat() {
        assertNull(BookContentService.preferredReadingFormat(book(audiobook = Edition(filepath = "a.m4b"))))
    }

    /** Only a book with text is readable. */
    @Test
    fun isReadableTracksServableText() {
        assertFalse(book(audiobook = Edition(filepath = "a.m4b")).isReadable)
        assertTrue(book(ebook = Edition()).isReadable)
        assertTrue(book(readaloud = Edition(filepath = "r.epub", aligned = false)).isReadable)
        assertFalse(book(ebook = Edition(missing = true), audiobook = Edition(filepath = "a.m4b")).isReadable)
    }

    /** An ebook the server has lost is not offered. */
    @Test
    fun missingEbookIsNotAReadingFormat() {
        assertNull(BookContentService.preferredReadingFormat(book(ebook = Edition(missing = true))))
    }

    /** A missing readaloud falls back to the healthy ebook. */
    @Test
    fun missingReadaloudFallsBackToEbook() {
        val subject = book(ebook = Edition(), readaloud = Edition(filepath = "r.epub", aligned = true, missing = true))
        assertEquals(BookContentService.Format.EBOOK, BookContentService.preferredReadingFormat(subject))
    }

    /** An aligned readaloud still wins over a plain ebook. */
    @Test
    fun alignedReadaloudIsPreferred() {
        val subject = book(ebook = Edition(), readaloud = Edition(filepath = "r.epub", aligned = true))
        assertEquals(BookContentService.Format.READALOUD, BookContentService.preferredReadingFormat(subject))
    }

    /** An unaligned readaloud is still readable when it is all there is. */
    @Test
    fun unalignedReadaloudIsTheLastResort() {
        val subject = book(readaloud = Edition(filepath = "r.epub", aligned = false))
        assertEquals(BookContentService.Format.READALOUD, BookContentService.preferredReadingFormat(subject))
    }

    /** An absent missing flag means the edition is there. */
    @Test
    fun absentMissingMeansPresent() {
        assertEquals(BookContentService.Format.EBOOK, BookContentService.preferredReadingFormat(book(ebook = Edition())))
    }

    // What is on the device comes first

    private val both get() = book(ebook = Edition(), readaloud = Edition(filepath = "r.epub", aligned = true))

    /**
     * Resume went by the server's word whenever the read-along was not here,
     * so a reader with the ebook downloaded waited out several hundred
     * megabytes they had not asked for, and offline could not open the book.
     */
    @Test
    fun `an ebook on the device is opened rather than fetching the aligned read-along`() {
        assertEquals(
            BookContentService.Format.EBOOK,
            BookContentService.preferredReadingFormat(both, readaloudOnDevice = false, ebookOnDevice = true, placeIsAudioScaled = false),
        )
    }

    @Test
    fun `a read-along on the device is opened ahead of an ebook that is here too`() {
        assertEquals(
            BookContentService.Format.READALOUD,
            BookContentService.preferredReadingFormat(both, readaloudOnDevice = true, ebookOnDevice = true, placeIsAudioScaled = false),
        )
        // Whatever the server is doing to its own copy meanwhile.
        val redone = book(ebook = Edition(), readaloud = Edition(filepath = "r.epub", aligned = false))
        assertEquals(
            BookContentService.Format.READALOUD,
            BookContentService.preferredReadingFormat(redone, readaloudOnDevice = true, ebookOnDevice = true, placeIsAudioScaled = false),
        )
    }

    @Test
    fun `with neither edition on the device the rule is the server's, as it was`() {
        val unaligned = book(ebook = Edition(), readaloud = Edition(filepath = "r.epub", aligned = false))
        val readaloudOnly = book(readaloud = Edition(filepath = "r.epub", aligned = false))
        val audiobookOnly = book(audiobook = Edition(filepath = "a.m4b"))
        for (subject in listOf(both, unaligned, readaloudOnly, audiobookOnly)) {
            assertEquals(
                BookContentService.preferredReadingFormat(subject),
                BookContentService.preferredReadingFormat(subject, readaloudOnDevice = false, ebookOnDevice = false, placeIsAudioScaled = false),
            )
        }
        assertEquals(
            BookContentService.Format.READALOUD,
            BookContentService.preferredReadingFormat(both, readaloudOnDevice = false, ebookOnDevice = false, placeIsAudioScaled = false),
        )
    }

    /** The file here reads whatever the server has since done with its copy, which is the read-along's rule too. */
    @Test
    fun `an ebook on the device is read even after the server has lost its own`() {
        val subject = book(ebook = Edition(missing = true), readaloud = Edition(filepath = "r.epub", aligned = true))
        assertEquals(
            BookContentService.Format.EBOOK,
            BookContentService.preferredReadingFormat(subject, readaloudOnDevice = false, ebookOnDevice = true, placeIsAudioScaled = false),
        )
    }

    /** The flags are about files, and a file under a name the book has no edition for is not a reason to open that edition. */
    @Test
    fun `a file on the device for an edition the book does not have is passed over`() {
        val readaloudOnly = book(readaloud = Edition(filepath = "r.epub", aligned = true))
        assertEquals(
            BookContentService.Format.READALOUD,
            BookContentService.preferredReadingFormat(readaloudOnly, readaloudOnDevice = false, ebookOnDevice = true, placeIsAudioScaled = false),
        )
        val ebookOnly = book(ebook = Edition())
        assertEquals(
            BookContentService.Format.EBOOK,
            BookContentService.preferredReadingFormat(ebookOnly, readaloudOnDevice = true, ebookOnDevice = false, placeIsAudioScaled = false),
        )
    }

    // A place the reader last listened to

    /** The book with a stored place of [type]: `audio/…` as listening writes it, the chapter's own as reading does. */
    private fun placed(book: Book, type: String): Book = book.copy(
        position = StoredPosition(
            locator = ReadiumLocator(
                href = if (type.startsWith("audio/")) "audio/00001.mp4" else "OEBPS/c2.xhtml",
                type = type,
                locations = ReadiumLocator.Locations(progression = 0.4, totalProgression = 0.35),
            ),
            timestamp = 1_790_000_000_000.0,
        ),
    )

    /**
     * Only the read-along's overlay places an audio position exactly. Opened
     * as the ebook, the reader landed on a guess from the whole book's
     * progression, and the first page turn saved it over the real place: so
     * a book last listened to, in the car, goes by the server's rule, which
     * fetched its read-along before the ebook came first.
     */
    @Test
    fun `an ebook on the device with an audio place opens the aligned read-along the server has`() {
        val listened = placed(both, "audio/mp4")
        assertTrue(BookContentService.placeIsAudioScaled(listened))
        assertEquals(
            BookContentService.Format.READALOUD,
            BookContentService.preferredReadingFormat(listened, readaloudOnDevice = false, ebookOnDevice = true, placeIsAudioScaled = true),
        )
    }

    @Test
    fun `an ebook on the device with an audio place and no read-along on the server opens the ebook`() {
        for (subject in listOf(
            book(ebook = Edition()),
            book(ebook = Edition(), readaloud = Edition(filepath = null, aligned = true)),
            book(ebook = Edition(), readaloud = Edition(filepath = "r.epub", aligned = true, missing = true)),
        )) {
            assertEquals(
                BookContentService.Format.EBOOK,
                BookContentService.preferredReadingFormat(placed(subject, "audio/mp4"), readaloudOnDevice = false, ebookOnDevice = true, placeIsAudioScaled = true),
            )
        }
        // A read-along still being aligned has no overlay to place it by either,
        // and the server's rule then answers the ebook.
        val unaligned = book(ebook = Edition(), readaloud = Edition(filepath = "r.epub", aligned = false))
        assertEquals(
            BookContentService.Format.EBOOK,
            BookContentService.preferredReadingFormat(unaligned, readaloudOnDevice = false, ebookOnDevice = true, placeIsAudioScaled = true),
        )
    }

    @Test
    fun `an ebook on the device with a place in the text opens the ebook`() {
        val read = placed(both, "application/xhtml+xml")
        assertFalse(BookContentService.placeIsAudioScaled(read))
        assertFalse("a book never opened has no place", BookContentService.placeIsAudioScaled(both))
        assertEquals(
            BookContentService.Format.EBOOK,
            BookContentService.preferredReadingFormat(read, readaloudOnDevice = false, ebookOnDevice = true, placeIsAudioScaled = false),
        )
    }

    /** The read-along on the device is opened whatever the place: its overlay is right here. */
    @Test
    fun `a read-along on the device opens with an audio place too`() {
        assertEquals(
            BookContentService.Format.READALOUD,
            BookContentService.preferredReadingFormat(placed(both, "audio/mp4"), readaloudOnDevice = true, ebookOnDevice = true, placeIsAudioScaled = true),
        )
    }

    @Test
    fun `the service asks its own directory about both editions`() {
        val directory = temporaryDirectory("issa-format")
        try {
            val content = BookContentService(ApiClient(baseUrl = URI("https://library.example"), tokens = NoTokens()), directory)
            val subject = both

            assertEquals("nothing here: the server's word", BookContentService.Format.READALOUD, content.preferredReadingFormat(subject))

            content.localUrl(subject, BookContentService.Format.EBOOK).writeBytes(ByteArray(1))
            assertEquals("the ebook is here, so nothing is fetched", BookContentService.Format.EBOOK, content.preferredReadingFormat(subject))
            assertEquals(
                "last listened to: the read-along, whose overlay places it",
                BookContentService.Format.READALOUD, content.preferredReadingFormat(placed(subject, "audio/mp4")),
            )

            content.localUrl(subject, BookContentService.Format.READALOUD).writeBytes(ByteArray(1))
            assertEquals("the read-along is here too", BookContentService.Format.READALOUD, content.preferredReadingFormat(subject))
        } finally {
            directory.deleteRecursively()
        }
    }

    @Test
    fun `a read-along is worth fetching only with a file, not lost, and aligned`() {
        assertTrue(BookContentService.servesAlignedReadaloud(book(readaloud = Edition(filepath = "r.epub", aligned = true))))
        assertTrue(BookContentService.servesAlignedReadaloud(book(readaloud = Edition(filepath = "r.epub", aligned = true, missing = false))))
        assertFalse(BookContentService.servesAlignedReadaloud(book(readaloud = Edition(filepath = "r.epub", aligned = false))))
        assertFalse(BookContentService.servesAlignedReadaloud(book(readaloud = Edition(filepath = null, aligned = true))))
        assertFalse(BookContentService.servesAlignedReadaloud(book(readaloud = Edition(filepath = "r.epub", aligned = true, missing = true))))
        assertFalse(BookContentService.servesAlignedReadaloud(book(ebook = Edition())))
    }

    // What the library grid promises

    /**
     * A readaloud with no file is not servable, however aligned it says it is:
     * the server creates the row when alignment is *requested*.
     */
    @Test
    fun readaloudWithoutFileIsNotServable() {
        val subject = book(readaloud = Edition(filepath = null, aligned = true))
        assertTrue(BookFormat.READALOUD in subject.availableFormats) // the row exists
        assertFalse(BookFormat.READALOUD in subject.servableFormats) // the file does not
    }

    /** An audiobook marked missing is not servable. */
    @Test
    fun missingAudiobookIsNotServable() {
        assertFalse(BookFormat.AUDIOBOOK in book(audiobook = Edition(filepath = "a.m4b", missing = true)).servableFormats)
    }

    /** A plain ebook is servable. */
    @Test
    fun plainEbookIsServable() {
        assertEquals(setOf(BookFormat.EBOOK), book(ebook = Edition()).servableFormats)
    }
}

private class NoTokens : TokenProviding {
    override suspend fun currentToken(): String? = null
    override suspend fun invalidate() {}
}

/**
 * Naming downloaded files: reading the download directory instead of asking
 * about each book in turn. Ported from `DownloadFilenameTests` in
 * `BookFormatTests.swift`.
 */
class DownloadFilenameTest {
    companion object {
        /** A canonical uuid — the only shape the catalogue admits. */
        const val UUID = "0198ab12-cd34-4e56-8f90-123456789abc"
    }

    private fun service(): BookContentService {
        val directory = File("/tmp/does-not-matter")
        return BookContentService(ApiClient(baseUrl = URI("file:///tmp/does-not-matter"), tokens = NoTokens()), cacheDirectory = directory)
    }

    private fun book(uuid: String): Book = decodeBook(bookJson(uuid = uuid, title = "T"))

    /** A filename round-trips to its book for every format. */
    @Test
    fun roundTripsEveryFormat() {
        val subject = book(UUID)
        for (format in BookContentService.Format.entries) {
            val name = service().localUrl(subject, format).name
            assertEquals(UUID, BookContentService.bookUuid(fromFilename = name))
        }
    }

    /**
     * A uuid that could escape the directory is contained, not round-tripped:
     * one redundant download in a case the catalogue already refuses, against
     * letting the server choose the path.
     */
    @Test
    fun hostileIdentifiersAreContained() {
        val hostile = book("../../Library/Preferences/x")
        val file = service().localUrl(hostile, BookContentService.Format.EBOOK)
        assertTrue(file.name.startsWith("unsafe-"))
        assertFalse("the written path must stay inside Books", file.path.contains(".."))
        assertNotEquals("../../Library/Preferences/x", BookContentService.bookUuid(fromFilename = file.name))
    }

    /** Anything that is not one of ours is ignored. */
    @Test
    fun rejectsStrays() {
        assertNull(BookContentService.bookUuid(fromFilename = "garbage"))
        assertNull(BookContentService.bookUuid(fromFilename = "uuid.epub"))
        assertNull(BookContentService.bookUuid(fromFilename = "uuid-nonsense.epub"))
        assertNull(BookContentService.bookUuid(fromFilename = "-ebook.epub"))
        // A stem that is not a bare uuid is not one of ours either: a decoded
        // id is handed straight to the deleters, and `..` names the root.
        assertNull(BookContentService.bookUuid(fromFilename = "one-ebook.epub"))
        assertNull(BookContentService.bookUuid(fromFilename = "..-ebook.epub"))
    }

    /** One book with several formats on disk counts once. */
    @Test
    fun oneEntryPerBookRegardlessOfFormats() {
        val directory = temporaryDirectory("issa-downloads")
        directory.mkdirs()
        try {
            val one = "11111111-1111-4111-8111-111111111111"
            val two = "22222222-2222-4222-8222-222222222222"
            for (name in listOf("$one-ebook.epub", "$one-readaloud.epub", "$two-audiobook.epub", "notes.txt")) {
                File(directory, name).writeBytes(ByteArray(0))
            }
            assertEquals(setOf(one, two), BookContentService.downloadedBookUuids(directory))
        } finally {
            directory.deleteRecursively()
        }
    }

    /**
     * The same read, with the editions kept: the car needs to know which
     * books have their audio here, and one `stat` per book per format to find
     * out is what the single read exists to avoid.
     */
    @Test
    fun editionsByBookFromOneRead() {
        val directory = temporaryDirectory("issa-editions")
        directory.mkdirs()
        try {
            val one = "11111111-1111-4111-8111-111111111111"
            val two = "22222222-2222-4222-8222-222222222222"
            val three = "33333333-3333-4333-8333-333333333333"
            val names = listOf(
                "$one-ebook.epub", "$one-readaloud.epub",
                "$two-audiobook.epub", "$two-audiobook-manifest.json",
                "$three-ebook.epub", "notes.txt", "..-ebook.epub",
            )
            for (name in names) File(directory, name).writeBytes(ByteArray(0))
            val editions = BookContentService.downloadedEditions(directory)
            assertEquals(
                mapOf(
                    one to setOf(BookContentService.Format.EBOOK, BookContentService.Format.READALOUD),
                    two to setOf(BookContentService.Format.AUDIOBOOK),
                    three to setOf(BookContentService.Format.EBOOK),
                ),
                editions,
            )
            // The by-book set is the same read with the editions dropped.
            assertEquals(editions.keys, BookContentService.downloadedBookUuids(directory))
        } finally {
            directory.deleteRecursively()
        }
    }

    /**
     * A directory that is not there has no editions, and one that cannot be
     * read throws: the read's failures are [BookContentService.downloadedBookUuids]'
     * own, and so is what stands for "unreadable" under a privileged user.
     */
    @Test
    fun editionsShareTheReadsFailures() {
        assertTrue(BookContentService.downloadedEditions(temporaryDirectory("issa-absent")).isEmpty())

        val directory = temporaryDirectory("issa-unreadable")
        directory.mkdirs()
        try {
            File(directory, "$UUID-readaloud.epub").writeBytes(ByteArray(0))
            Files.setPosixFilePermissions(directory.toPath(), PosixFilePermissions.fromString("---------"))
            if (Files.isReadable(directory.toPath())) {
                Files.setPosixFilePermissions(directory.toPath(), PosixFilePermissions.fromString("rwxr-xr-x"))
                val notADirectory = File(directory, "Books")
                notADirectory.writeText("a file where the directory should be")
                assertThrowing<IOException> { BookContentService.downloadedEditions(notADirectory) }
            } else {
                assertThrowing<IOException> { BookContentService.downloadedEditions(directory) }
            }
        } finally {
            Files.setPosixFilePermissions(directory.toPath(), PosixFilePermissions.fromString("rwxr-xr-x"))
            directory.deleteRecursively()
        }
    }

    /**
     * A directory that cannot be read is an error, not an empty library: the
     * sweep downstream reads "no books on disk" as "every book departed" and
     * deletes what none of them can get back.
     *
     * A privileged process (the container this suite runs in, as root) reads
     * through any permission, so there the unreadable directory is one that
     * exists but cannot be listed at all — the same distinction, from a
     * different cause.
     */
    @Test
    fun unreadableDirectoryThrows() {
        val directory = temporaryDirectory("issa-unreadable")
        directory.mkdirs()
        try {
            File(directory, "$UUID-ebook.epub").writeBytes(ByteArray(0))
            // Unreadable, but emphatically not empty.
            Files.setPosixFilePermissions(directory.toPath(), PosixFilePermissions.fromString("---------"))
            if (Files.isReadable(directory.toPath())) {
                Files.setPosixFilePermissions(directory.toPath(), PosixFilePermissions.fromString("rwxr-xr-x"))
                val notADirectory = File(directory, "Books")
                notADirectory.writeText("a file where the directory should be")
                assertThrowing<IOException> { BookContentService.downloadedBookUuids(notADirectory) }
            } else {
                assertThrowing<IOException> { BookContentService.downloadedBookUuids(directory) }
            }
        } finally {
            Files.setPosixFilePermissions(directory.toPath(), PosixFilePermissions.fromString("rwxr-xr-x"))
            directory.deleteRecursively()
        }
    }

    /**
     * A directory that is not there is genuinely empty: a fresh install, and
     * "sign out and delete my downloads", both leave no directory at all.
     */
    @Test
    fun absentDirectoryIsEmpty() {
        assertTrue(BookContentService.downloadedBookUuids(temporaryDirectory("issa-absent")).isEmpty())
    }
}
