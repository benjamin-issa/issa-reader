package com.benjaminissa.issareader.core.download

import com.benjaminissa.issareader.core.IssaJson
import com.benjaminissa.issareader.core.StorageRoot
import com.benjaminissa.issareader.core.diagnostics.IssaLog
import com.benjaminissa.issareader.core.model.AudiobookManifest
import com.benjaminissa.issareader.core.model.Book
import com.benjaminissa.issareader.core.model.hasFinishedReadalong
import com.benjaminissa.issareader.core.model.isBareUuid
import com.benjaminissa.issareader.core.model.safePathComponent
import com.benjaminissa.issareader.core.networking.ApiClient
import com.benjaminissa.issareader.core.networking.Endpoint
import com.benjaminissa.issareader.core.networking.QueryItem
import com.benjaminissa.issareader.core.networking.StorytellerError
import java.io.File
import java.io.IOException
import java.nio.file.Files
import java.nio.file.NoSuchFileException

/**
 * Fetches and caches the actual book files.
 *
 * Storyteller can serve a book two ways: as a whole file, or as a Readium Web
 * Publication whose resources are fetched individually. Whole-file download is
 * what the reader wants — it is the only form that works offline, and the
 * readaloud EPUB carries its own audio inside the archive, so one download
 * yields both the text and the narration.
 *
 * @param cacheDirectory where the files go; null for [defaultDirectory]. An
 *   injected directory is a test's, and a fresh one each time, so it is
 *   prepared on the spot; the default is prepared once per process.
 */
class BookContentService(private val client: ApiClient, cacheDirectory: File? = null) {
    private val cacheDirectory: File = if (cacheDirectory != null) {
        prepare(cacheDirectory)
        cacheDirectory
    } else {
        preparedDefaultDirectory
    }

    /**
     * Which file to ask the server for. [READALOUD] is the aligned EPUB with
     * embedded audio and SMIL overlays; [EBOOK] is the plain text-only EPUB.
     */
    enum class Format(val rawValue: String) {
        EBOOK("ebook"),
        AUDIOBOOK("audiobook"),
        READALOUD("readaloud"),
        ;

        /**
         * The reader-facing name for an edition. "Read-along", never the
         * server's "Readaloud"; the other two already read plainly. Here
         * rather than on a screen because four screens say it, and two of them
         * once printed the raw value, so the app called the same edition two
         * different things.
         */
        val displayName: String
            get() = when (this) {
                EBOOK -> "Ebook"
                AUDIOBOOK -> "Audiobook"
                READALOUD -> "Read-along"
            }

        /**
         * Whether this edition is a source of the book's text. The publisher's
         * face and the question index are derived from text, which the ebook
         * and the read-along carry and an audiobook does not.
         */
        val carriesText: Boolean get() = this != AUDIOBOOK

        /**
         * Whether this edition can be listened to with nothing but itself.
         *
         * A read-along carries its narration inside the EPUB and an audiobook
         * is nothing else; an ebook has none. So a book with only its ebook
         * on the device is downloaded and still cannot be played without a
         * signal, which is the one thing a car asks.
         */
        val carriesAudio: Boolean get() = this != EBOOK

        companion object {
            fun fromRawValue(raw: String): Format? = entries.firstOrNull { it.rawValue == raw }
        }
    }

    fun localUrl(book: Book, format: Format): File = localUrl(cacheDirectory, book.uuid, format)

    fun isDownloaded(book: Book, format: Format): Boolean = localUrl(book, format).exists()

    /**
     * The edition to open on this device.
     *
     * The server's status is about the copy it is building. A re-alignment
     * reports PROCESSING for as long as it runs, which can be hours, and the
     * finished read-along already here is no less readable for that: sent to
     * the ebook, a reader offline with no ebook downloaded could not open a
     * book they had with them.
     */
    fun preferredReadingFormat(book: Book): Format? = Companion.preferredReadingFormat(
        book,
        readaloudOnDevice = isDownloaded(book, Format.READALOUD),
        ebookOnDevice = isDownloaded(book, Format.EBOOK),
        placeIsAudioScaled = placeIsAudioScaled(book),
    )

    /**
     * Downloads the file if it is not already cached, and returns its location.
     *
     * Streamed to a temporary file rather than held in memory: a readaloud
     * edition is hundreds of megabytes.
     */
    suspend fun ensureDownloaded(book: Book, format: Format): File {
        val destination = localUrl(book, format)
        if (destination.exists()) return destination

        val response = client.download(
            Endpoint.files(book.uuid),
            query = listOf(QueryItem("format", format.rawValue)),
            destination = destination,
        )
        // Judged where it landed, because the client moves it there before
        // returning. Kept, a page would count as this book from now on and be
        // refused by the reader on every open.
        val refusal = validateDownloadedFile(destination, format, response.mimeType)
        if (refusal != null) {
            destination.delete()
            IssaLog.warning(
                "downloaded file refused",
                mapOf("book" to book.uuid, "format" to format.rawValue, "type" to (response.mimeType ?: "none")),
            )
            throw StorytellerError.Download(refusal)
        }
        return destination
    }

    fun removeDownload(book: Book, format: Format) {
        removeDownload(book.uuid, format, cacheDirectory)
    }

    companion object {
        /** Prepared once per process rather than once per construction. */
        private val preparedDefaultDirectory: File by lazy { defaultDirectory().also(::prepare) }

        private fun prepare(directory: File) {
            if (!directory.isDirectory && !directory.mkdirs()) {
                // Not silent: a swallowed failure here is how a device spent
                // every session unable to save a single book while the app
                // said nothing.
                IssaLog.failure(
                    "prepare download directory",
                    IOException("Couldn't create the folder “${directory.name}”."),
                    mapOf("path" to directory.path),
                )
            }
            excludeFromBackup(directory)
        }

        /**
         * Where downloaded books live: `Books/` under [StorageRoot].
         * Re-downloadable, so kept out of backups.
         */
        fun defaultDirectory(): File = StorageRoot.directory("Books")

        /**
         * The Swift client marks the folder excluded from iCloud backup. An
         * Android app excludes paths in its backup rules rather than per
         * file, so there is nothing to do here; the call stays so the two
         * clients prepare the folder at the same points.
         */
        internal fun excludeFromBackup(@Suppress("UNUSED_PARAMETER") directory: File) = Unit

        /**
         * Moves anything left in the old caches location (`Caches/Books`).
         * Early builds wrote there; without this, an existing install silently
         * loses every download it already had.
         *
         * Guarded by [migrate]'s equality check where the caches *are* the
         * root: source and destination would be the same folder, every file
         * would be skipped as already present, and the removal at the end
         * would then delete the whole library on every launch.
         */
        fun migrateFromCachesIfNeeded() {
            migrate(File(StorageRoot.caches, "Books"), defaultDirectory())
        }

        /** The move itself, separated so it can be tested with two real directories — including the same one twice. */
        internal fun migrate(caches: File, destination: File) {
            if (!caches.exists()) return
            if (caches.canonicalFile == destination.canonicalFile) return
            destination.mkdirs()
            for (file in caches.listFiles() ?: emptyArray()) {
                val target = File(destination, file.name)
                if (!target.exists()) {
                    runCatching { Files.move(file.toPath(), target.toPath()) }
                }
            }
            caches.deleteRecursively()
            excludeFromBackup(destination)
        }

        /**
         * The one place a book's file is named.
         *
         * The identifier is checked before it names anything: `File(dir,
         * name)` neither encodes nor collapses `../`, so an unvalidated uuid
         * let a hostile or compromised server choose the path a downloaded
         * file was written to. A malformed one is hashed rather than stripped
         * ([safePathComponent]), so it cannot escape the directory and stays
         * stable, and the file is still found again afterwards.
         */
        fun localUrl(directory: File, bookUuid: String, format: Format): File =
            File(directory, "${bookUuid.safePathComponent}-${format.rawValue}.epub")

        /**
         * Whether any edition of this book that carries text is still on the
         * device: the question a removal has to ask before it releases what a
         * download left behind, since the publisher's face and the question
         * index belong to the book, not the edition. Asks the disk, because
         * the in-memory set is refreshed after the file goes.
         */
        fun hasDownloadedText(bookUuid: String, directory: File? = null): Boolean =
            downloadedFormats(bookUuid, directory).any { it.carriesText }

        /** Which of this book's editions have a file on disk. Three `stat`s at most. */
        fun downloadedFormats(bookUuid: String, directory: File? = null): Set<Format> {
            val base = directory ?: defaultDirectory()
            return Format.entries.filter { localUrl(base, bookUuid, it).exists() }.toSet()
        }

        /**
         * The best format available for reading: the aligned edition when the
         * server has one, otherwise the plain ebook.
         *
         * `missing` is honoured here rather than at each call site: an
         * audiobook-only book used to offer "Read" and dead-end in the reader,
         * and a book whose ebook the server had lost 404'd mid-download.
         */
        fun preferredReadingFormat(book: Book): Format? {
            val readaloudUsable = servesReadaloud(book)
            val ebookUsable = book.ebook != null && book.ebook.missing != true
            if (readaloudUsable && book.hasFinishedReadalong) return Format.READALOUD
            if (ebookUsable) return Format.EBOOK
            if (readaloudUsable) return Format.READALOUD
            return null
        }

        /** Whether the server has a read-along file to hand over: a path, and not one it has lost. */
        private fun servesReadaloud(book: Book): Boolean =
            book.readaloud?.filepath != null && book.readaloud.missing != true

        /**
         * Whether the server has a read-along worth fetching for its
         * narration: a file it can hand over, and aligned.
         *
         * The read-along Read fetches when nothing of the book is on the
         * device, and so the one the reader offers to a book opened as its
         * ebook ([ReadAlongOffer]). One still being aligned is not it: the
         * same megabytes, and no voice at the end of them.
         */
        fun servesAlignedReadaloud(book: Book): Boolean =
            servesReadaloud(book) && book.hasFinishedReadalong

        /**
         * The same, for a caller with its own view of the disk: `AppModel`
         * counts an edition inside its undo window as gone.
         *
         * What is on the device comes first, the read-along ahead of the
         * ebook, and only a book with neither goes by the server's word.
         * Resume used to go by it whenever the read-along was not here, so a
         * reader with the ebook downloaded waited out several hundred
         * megabytes of an edition they had not asked for, or offline could
         * not open the book at all.
         *
         * Except for a place that is an audio position — the book last
         * listened to, in the car — when the server's own rule answers the
         * read-along: then that answer, as before the ebook came first. Only
         * the read-along's overlay places an audio position exactly; the
         * ebook has none, so the reader landed on a guess from the whole
         * book's progression, and the first page turn saved the guess over
         * the real place.
         *
         * @param placeIsAudioScaled whether the place the reader would be
         *   restored to ([placeIsAudioScaled]) is an audio position.
         */
        fun preferredReadingFormat(book: Book, readaloudOnDevice: Boolean, ebookOnDevice: Boolean, placeIsAudioScaled: Boolean): Format? {
            if (book.readaloud != null && readaloudOnDevice) return Format.READALOUD
            val serverOnly = preferredReadingFormat(book)
            if (placeIsAudioScaled && serverOnly == Format.READALOUD) return serverOnly
            // The file here reads whatever the server has since done with its
            // own copy, as the read-along's does.
            if (book.ebook != null && ebookOnDevice) return Format.EBOOK
            return serverOnly
        }

        /**
         * Whether the place a book opens at is an audio position: its stored
         * locator, the one the reader's landing falls back to, is
         * audio-scaled ([ReadiumLocator.isAudioScaled]).
         */
        fun placeIsAudioScaled(book: Book): Boolean = book.position?.locator?.isAudioScaled == true

        /**
         * Every book with at least one file on disk, from a single directory
         * read.
         *
         * **Throws rather than reporting an empty library.** The sweep
         * downstream reads "no books on disk" as "every book departed" and
         * irreversibly deletes each one's derived files. A directory this
         * cannot read is not a directory with nothing in it. A directory that
         * is *absent* really does mean an empty set — a fresh install, or
         * "sign out and delete my downloads" — so it is answered.
         */
        @Throws(IOException::class)
        fun downloadedBookUuids(directory: File? = null): Set<String> = downloadedEditions(directory).keys

        /**
         * Every book with a file on disk and which of its editions they are,
         * from the same single directory read.
         *
         * For a caller that has to tell the editions apart across a whole
         * library: "is this book on the device" and "can this book be played
         * with no signal" have different answers once an ebook can be
         * downloaded on its own, and asking [downloadedFormats] of every book
         * to find out is the per-book `stat`s the single read exists to avoid.
         *
         * Throws, and answers an absent directory with nothing, for the
         * reasons [downloadedBookUuids] gives.
         */
        @Throws(IOException::class)
        fun downloadedEditions(directory: File? = null): Map<String, Set<Format>> {
            val base = directory ?: preparedDefaultDirectory
            val names = try {
                Files.newDirectoryStream(base.toPath()).use { stream -> stream.map { it.fileName.toString() } }
            } catch (_: NoSuchFileException) {
                return emptyMap()
            }
            val editions = HashMap<String, MutableSet<Format>>()
            for (name in names) {
                val (bookUuid, format) = decodeFilename(name) ?: continue
                editions.getOrPut(bookUuid) { mutableSetOf() }.add(format)
            }
            return editions
        }

        /** The uuid a download's filename encodes, or null if it is not one of ours. */
        internal fun bookUuid(fromFilename: String): String? = decodeFilename(fromFilename)?.first

        /**
         * The book *and* the edition a download's filename encodes: the
         * inverse of [localUrl], and the only other place allowed to know the
         * shape.
         *
         * **Bare uuids only.** This is where a name found on disk becomes a
         * book id that everything downstream trusts — the orphan sweep builds
         * `Fonts/<id>/` and `Audio/<id>/` from it and deletes them whole — so
         * `..-ebook.epub`, which anybody can create, must decode to nothing.
         * It also keeps the inverse honest: [localUrl] writes `unsafe-<hash>`
         * for a malformed id, and reading that back as an id would name a
         * third file.
         */
        internal fun decodeFilename(name: String): Pair<String, Format>? {
            if (!name.endsWith(".epub")) return null
            val stem = name.removeSuffix(".epub")
            for (format in Format.entries) {
                if (!stem.endsWith("-${format.rawValue}")) continue
                val uuid = stem.dropLast(format.rawValue.length + 1)
                return if (uuid.isBareUuid) uuid to format else null
            }
            return null
        }

        /**
         * Whether a finished transfer is this edition's file, or something
         * that arrived with a 2xx in its place.
         *
         * A proxy whose session lapsed, or a captive portal, answers the file
         * route with a page of its own and a 200. Only what holds for every
         * server is checked: an EPUB is a zip and begins with `PK\u0003\u0004`;
         * nothing is assumed about an audiobook's container, only what no
         * audio ever is — a web page, an API's JSON — is refused, by the
         * declared type.
         *
         * @return null to keep the file; otherwise why it was refused, as the
         *   reader will see it.
         */
        fun validateDownloadedFile(file: File, format: Format, mimeType: String?): String? {
            when (format) {
                Format.EBOOK, Format.READALOUD -> if (beginsAsZip(file)) return null
                Format.AUDIOBOOK -> {
                    val type = mimeType?.lowercase()
                    if (type != "text/html" && type != "application/json") return null
                }
            }
            return "The server sent something other than this book. Tap to try again."
        }

        /** Whether the file starts with a zip's local file header. */
        private fun beginsAsZip(file: File): Boolean = runCatching {
            file.inputStream().use { input ->
                val header = ByteArray(4)
                var read = 0
                while (read < 4) {
                    val count = input.read(header, read, 4 - read)
                    if (count < 0) break
                    read += count
                }
                read == 4 && header.contentEquals(byteArrayOf(0x50, 0x4B, 0x03, 0x04))
            }
        }.getOrDefault(false)

        /**
         * Deletes one edition's file without needing a client — so a reader
         * signed out keeping their downloads can still remove one, and a file
         * whose book has left the catalogue can be deleted at all.
         *
         * An ebook's series marker goes with it ([seriesHiddenMarker]): the
         * pair is removed together, whichever way the copy goes.
         */
        fun removeDownload(bookUuid: String, format: Format, directory: File? = null) {
            val base = directory ?: defaultDirectory()
            localUrl(base, bookUuid, format).delete()
            if (format == Format.AUDIOBOOK) {
                manifestFile(base, bookUuid).delete()
                lengthFile(base, bookUuid).delete()
            }
            if (format == Format.EBOOK) seriesHiddenMarker(base, bookUuid).delete()
        }

        // Hidden copies for Ask across a series (1.12.1)

        /**
         * The side file that makes a book's ebook a hidden copy: fetched,
         * unseen, so a question across its series can read it, and kept out
         * of every list a reader reads from (`SeriesEbookPlan`).
         *
         * Not named like an edition's file, so nothing that reads the folder
         * for downloads ([decodeFilename], the inventory, the orphan sweep)
         * takes it for one. Written before the fetch starts, so a copy that
         * lands while the app is not running is hidden all the same; deleted
         * when the copy is wanted for itself ("promoted") or goes.
         */
        fun seriesHiddenMarker(directory: File, bookUuid: String): File =
            File(directory, "${bookUuid.safePathComponent}-${Format.EBOOK.rawValue}$SERIES_HIDDEN_SUFFIX")

        /** Whether [bookUuid]'s ebook is a hidden copy, or on its way to being one. One `stat`. */
        fun isSeriesHidden(bookUuid: String, directory: File? = null): Boolean =
            seriesHiddenMarker(directory ?: defaultDirectory(), bookUuid).exists()

        /** Marks [bookUuid]'s ebook as a hidden copy. */
        fun markSeriesHidden(bookUuid: String, directory: File? = null): Boolean {
            val base = directory ?: defaultDirectory()
            return runCatching {
                base.mkdirs()
                val marker = seriesHiddenMarker(base, bookUuid)
                marker.exists() || marker.createNewFile()
            }.getOrDefault(false)
        }

        /** Makes [bookUuid]'s ebook an ordinary download: its marker goes, its file stays. */
        fun unmarkSeriesHidden(bookUuid: String, directory: File? = null) {
            seriesHiddenMarker(directory ?: defaultDirectory(), bookUuid).delete()
        }

        /**
         * The books with a series marker in the folder, from one directory
         * read: every hidden copy, and every one on its way. Bare uuids only,
         * as [decodeFilename] reads an edition's name. An absent folder has
         * none; one that cannot be read throws, as [downloadedEditions] does.
         */
        @Throws(IOException::class)
        fun seriesHiddenUuids(directory: File? = null): Set<String> {
            val base = directory ?: preparedDefaultDirectory
            val names = try {
                Files.newDirectoryStream(base.toPath()).use { stream -> stream.map { it.fileName.toString() } }
            } catch (_: NoSuchFileException) {
                return emptySet()
            }
            return names.mapNotNull(::seriesHiddenUuid).toSet()
        }

        /** The uuid a series marker's name encodes, or null for any other name. */
        fun seriesHiddenUuid(name: String): String? {
            if (!name.endsWith(SERIES_HIDDEN_SUFFIX)) return null
            val stem = name.removeSuffix(SERIES_HIDDEN_SUFFIX)
            val edition = "-${Format.EBOOK.rawValue}"
            if (!stem.endsWith(edition)) return null
            return stem.dropLast(edition.length).takeIf { it.isBareUuid }
        }

        private const val SERIES_HIDDEN_SUFFIX = ".series-hidden"

        /**
         * Where an audiobook's manifest is kept, beside its file. Not named
         * like an edition's file, so the downloads inventory never reads it as
         * one; [removeDownload] takes it with the file.
         */
        fun manifestFile(directory: File, bookUuid: String): File =
            File(directory, "${bookUuid.safePathComponent}-${Format.AUDIOBOOK.rawValue}.manifest.json")

        /**
         * Keeps the manifest the server gave for a downloaded audiobook, so the
         * book can play with no server to ask. Only beside a file that is
         * there: a manifest alone would outlive the removal it should not.
         */
        fun saveManifest(manifest: AudiobookManifest, bookUuid: String, directory: File? = null) {
            val base = directory ?: defaultDirectory()
            if (!localUrl(base, bookUuid, Format.AUDIOBOOK).exists()) return
            val destination = manifestFile(base, bookUuid)
            val partial = File(base, destination.name + ".partial")
            try {
                partial.writeText(IssaJson.encodeToString(AudiobookManifest.serializer(), manifest))
                Files.move(partial.toPath(), destination.toPath(), java.nio.file.StandardCopyOption.REPLACE_EXISTING)
            } catch (e: IOException) {
                partial.delete()
                IssaLog.failure("save audiobook manifest", e, emptyMap())
            }
        }

        /** Where an audiobook's measured length is kept, beside its file and named so the inventory never reads it as one. */
        fun lengthFile(directory: File, bookUuid: String): File =
            File(directory, "${bookUuid.safePathComponent}-${Format.AUDIOBOOK.rawValue}.length")

        /**
         * Keeps the length measured from a downloaded audiobook's file, with the
         * file's size and modification time it was measured from, so the whole
         * file is read once and not on every offline Listen.
         */
        fun saveMeasuredLength(seconds: Double, bookUuid: String, directory: File? = null) {
            val base = directory ?: defaultDirectory()
            val file = localUrl(base, bookUuid, Format.AUDIOBOOK)
            if (!file.exists() || !seconds.isFinite() || seconds <= 0) return
            try {
                lengthFile(base, bookUuid).writeText("${file.length()} ${file.lastModified()} $seconds")
            } catch (e: IOException) {
                IssaLog.failure("save audiobook length", e, emptyMap())
            }
        }

        /** The length kept for a download, or null when none was kept or the file is no longer the one it was measured from. */
        fun savedMeasuredLength(bookUuid: String, directory: File? = null): Double? = runCatching {
            val base = directory ?: defaultDirectory()
            val file = localUrl(base, bookUuid, Format.AUDIOBOOK)
            val parts = lengthFile(base, bookUuid).readText().trim().split(' ')
            val seconds = parts[2].toDouble()
            seconds.takeIf {
                parts[0].toLong() == file.length() && parts[1].toLong() == file.lastModified() && it.isFinite() && it > 0
            }
        }.getOrNull()

        /** The manifest saved beside a download, or null: none was saved (a download from before they were), or it will not read. */
        fun savedManifest(bookUuid: String, directory: File? = null): AudiobookManifest? = runCatching {
            IssaJson.decodeFromString(
                AudiobookManifest.serializer(),
                manifestFile(directory ?: defaultDirectory(), bookUuid).readText(),
            )
        }.getOrNull()
    }
}
