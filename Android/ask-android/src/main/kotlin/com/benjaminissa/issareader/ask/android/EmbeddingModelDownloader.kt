package com.benjaminissa.issareader.ask.android

import com.benjaminissa.issareader.core.diagnostics.IssaLog
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.awaitCancellation
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.Json
import okhttp3.Call
import okhttp3.HttpUrl
import okhttp3.HttpUrl.Companion.toHttpUrl
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.Response
import java.io.File
import java.io.FileOutputStream
import java.io.IOException
import java.net.ConnectException
import java.net.NoRouteToHostException
import java.net.UnknownHostException
import java.nio.file.Files
import java.nio.file.StandardCopyOption
import java.security.MessageDigest
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger
import java.util.concurrent.atomic.AtomicReference

/**
 * The one file the search model is, pinned: a size and a SHA-256 that a
 * download has to match before anything is loaded from it.
 *
 * @param revision the release the file is fetched from. A half-finished
 *   download of another release is never continued.
 */
internal data class EmbeddingModelFile(val name: String, val sizeBytes: Long, val sha256: String, val revision: String)

/**
 * Fetches the search model's file, checks it and puts it in place:
 * `CoreMLEmbeddingModel.downloadModel`, for one file where that has eight.
 *
 * The rules:
 *
 * - **Pinned and verified.** The address names a release, and what arrives is
 *   held to [EmbeddingModelFile]'s exact size and then its SHA-256, hashed a
 *   megabyte at a time. Only a file that passed both is ever moved to where
 *   the model loads from, and the move is atomic. A file that arrived another
 *   way — the store's own delivery ([adopt]) — is held to the same two.
 * - **A retry goes on from where the last attempt stopped.** The download is
 *   written to one `.part` file that a failed or cancelled attempt leaves
 *   behind, with a note beside it of what it is part of and the server's
 *   `ETag`. The next attempt asks for the rest (`Range`, `If-Range`). A server
 *   that answers with the whole file, or a different `ETag`, starts it again;
 *   so does a part more than a week old, one of another revision, or one
 *   that failed its checks.
 * - **Room first.** The download does not start without room for what is
 *   still to come and [FREE_SPACE_HEADROOM_BYTES] over.
 * - **Encrypted all the way.** The release answers with a redirect to its
 *   file host, which is followed, but never from `https` to `http`.
 *
 * Nothing here knows about the engine. [LiteRtEmbeddingModel] owns one of
 * these and is what the app talks to.
 */
internal class EmbeddingModelDownloader(
    /** `…/AskModels/<modelId>/`: the model's file, and the download's two beside it. */
    val directory: File,
    baseUrl: String = DEFAULT_BASE_URL,
    val file: EmbeddingModelFile = PINNED_FILE,
    client: OkHttpClient? = null,
    private val freeSpace: (File) -> Long = { it.usableSpace },
    private val now: () -> Long = System::currentTimeMillis,
) {
    /** Where the verified file lives, and the only path the engine is given. */
    val modelFile = File(directory, file.name)

    private val partFile = File(directory, "${file.name}.part")
    private val noteFile = File(directory, "${file.name}.part.json")

    /** A file being adopted ([adopt]), apart from the download's own part so that a refused one costs the download nothing. */
    private val adoptedFile = File(directory, "${file.name}.adopted")
    private val url: HttpUrl = "${baseUrl.trimEnd('/')}/${file.name}".toHttpUrl()

    /**
     * A client of this download's own, made on first use. Not the app's: that
     * one carries what a Storyteller server is owed, and none of it is this
     * host's business. `followSslRedirects(false)` is OkHttp's name for "a
     * redirect may not change scheme".
     */
    private val client: OkHttpClient by lazy {
        (client?.newBuilder() ?: OkHttpClient.Builder())
            .followRedirects(true)
            .followSslRedirects(false)
            .connectTimeout(30, TimeUnit.SECONDS)
            .readTimeout(60, TimeUnit.SECONDS)
            .build()
    }

    /** One download or removal at a time. */
    private val lock = Mutex()

    /** Raised by every [remove], so a download that one lands on knows. */
    private val removals = AtomicInteger(0)
    private val activeCall = AtomicReference<Call?>(null)

    /**
     * Whether the file is there at its exact size. Cheap enough for every
     * launch and every load; the SHA-256 was checked when it was installed,
     * and hashing 164 MB each time would be a second of every launch.
     */
    fun isInstalledOnDisk(): Boolean = modelFile.isFile && modelFile.length() == file.sizeBytes

    /** How much of an interrupted download is waiting to be continued; 0 when none is. */
    fun partialBytes(): Long = if (partFile.isFile && noteFile.isFile) partFile.length() else 0

    /**
     * Downloads, verifies and installs the file. Returns when it is in place,
     * at once if it already is.
     *
     * @param onProgress called on an IO thread with 0 to 1 whenever the whole
     *   percent changes, and with 1 once the file is installed. A download
     *   that is continued starts where it left off, not at 0.
     * @param beforeInstall runs after the checks and before the file is moved
     *   into place: the model unloads there.
     * @throws EmbeddingModelError for everything but the caller's own
     *   cancellation. [EmbeddingModelError.DownloadFailed] and
     *   [EmbeddingModelError.Offline] keep what arrived;
     *   [EmbeddingModelError.ChecksumMismatch] discards it;
     *   [EmbeddingModelError.Withdrawn] is a [remove] landing mid-download.
     */
    suspend fun download(onProgress: (Double) -> Unit = {}, beforeInstall: suspend () -> Unit = {}) {
        lock.withLock {
            withContext(Dispatchers.IO) {
                val removal = removals.get()
                val percent = Percent(file.sizeBytes, onProgress)
                if (isInstalledOnDisk()) {
                    discardStaging()
                    percent.done()
                    return@withContext
                }
                if (!directory.isDirectory && !directory.mkdirs()) throw storageFailure(IOException("the model's directory could not be made"))
                val resumeFrom = resumableBytes()
                if (freeSpace(directory) < file.sizeBytes - resumeFrom + FREE_SPACE_HEADROOM_BYTES) {
                    throw EmbeddingModelError.InsufficientStorage()
                }
                percent.at(resumeFrom)
                if (resumeFrom < file.sizeBytes) fetch(resumeFrom, percent, removal)

                if (!matchesPin(partFile) { ensureActive() }) {
                    // Not the pinned file, however it came to be here: the next
                    // attempt starts from nothing.
                    discardStaging()
                    IssaLog.warning("ask embedding download failed its checks")
                    throw EmbeddingModelError.ChecksumMismatch()
                }
                ensureActive()
                if (removals.get() != removal) throw EmbeddingModelError.Withdrawn()
                beforeInstall()
                try {
                    Files.move(
                        partFile.toPath(), modelFile.toPath(),
                        StandardCopyOption.ATOMIC_MOVE, StandardCopyOption.REPLACE_EXISTING,
                    )
                } catch (error: IOException) {
                    throw storageFailure(error)
                }
                noteFile.delete()
                percent.done()
                IssaLog.info("ask embedding model installed", mapOf("revision" to file.revision.take(12)))
            }
        }
    }

    /**
     * Installs a copy of the file that reached the device another way — the
     * store's own delivery of it — exactly as a download is installed: held
     * to the pinned size and SHA-256 here, in this directory, and only then
     * moved into place. Returns at once when the file is already installed.
     *
     * [source] is moved here where it can be — a rename on the same storage,
     * which costs neither a second copy nor the time to make one — and copied
     * where it cannot. (A hard link would leave it in place, but Android
     * denies apps the making of one.) Either way it is never loaded from
     * where it was, and whatever is left of where it came from is the
     * caller's to delete.
     *
     * @param beforeInstall as [download]'s.
     * @throws EmbeddingModelError [EmbeddingModelError.ChecksumMismatch] for a
     *   file that is not the pinned one, which is deleted if it was moved;
     *   [EmbeddingModelError.InsufficientStorage] when it has to be copied and
     *   there is no room; [EmbeddingModelError.Withdrawn] for a [remove]
     *   landing on it.
     */
    suspend fun adopt(source: File, beforeInstall: suspend () -> Unit = {}) {
        lock.withLock {
            withContext(Dispatchers.IO) {
                val removal = removals.get()
                if (isInstalledOnDisk()) return@withContext
                // The size first: a file of another size is refused before a byte of it is copied.
                if (!source.isFile || source.length() != file.sizeBytes) {
                    IssaLog.warning("ask embedding delivery failed its checks")
                    throw EmbeddingModelError.ChecksumMismatch()
                }
                if (!directory.isDirectory && !directory.mkdirs()) throw storageFailure(IOException("the model's directory could not be made"))
                adoptedFile.delete()
                try {
                    val moved = try {
                        Files.move(source.toPath(), adoptedFile.toPath(), StandardCopyOption.ATOMIC_MOVE)
                        true
                    } catch (_: Exception) {
                        // Another volume, or a file that is not this app's to move.
                        false
                    }
                    if (!moved) {
                        if (freeSpace(directory) < file.sizeBytes + FREE_SPACE_HEADROOM_BYTES) throw EmbeddingModelError.InsufficientStorage()
                        copy(source, adoptedFile, removal)
                    }
                    if (!matchesPin(adoptedFile) { ensureActive() }) {
                        IssaLog.warning("ask embedding delivery failed its checks")
                        throw EmbeddingModelError.ChecksumMismatch()
                    }
                    ensureActive()
                    if (removals.get() != removal) throw EmbeddingModelError.Withdrawn()
                    beforeInstall()
                    try {
                        Files.move(
                            adoptedFile.toPath(), modelFile.toPath(),
                            StandardCopyOption.ATOMIC_MOVE, StandardCopyOption.REPLACE_EXISTING,
                        )
                    } catch (error: IOException) {
                        throw storageFailure(error)
                    }
                } finally {
                    // Moved into place, or not the file: nothing of it stays here.
                    adoptedFile.delete()
                }
                // What a download had fetched of the same file is not needed now.
                discardStaging()
                IssaLog.info("ask embedding model installed", mapOf("revision" to file.revision.take(12), "from" to "delivery"))
            }
        }
    }

    private suspend fun copy(source: File, target: File, removal: Int) {
        try {
            source.inputStream().use { input ->
                FileOutputStream(target).use { output ->
                    val chunk = ByteArray(HASH_CHUNK_BYTES)
                    while (true) {
                        currentCoroutineContext().ensureActive()
                        if (removals.get() != removal) throw EmbeddingModelError.Withdrawn()
                        val read = input.read(chunk)
                        if (read < 0) break
                        output.write(chunk, 0, read)
                    }
                }
            }
        } catch (error: IOException) {
            throw storageFailure(error)
        }
    }

    /**
     * Deletes the file and anything half-downloaded. A download in flight is
     * stopped and fails with [EmbeddingModelError.Withdrawn].
     */
    suspend fun remove() {
        removals.incrementAndGet()
        // On IO, as every exchange is: cancelling a call closes its socket.
        withContext(Dispatchers.IO) {
            activeCall.get()?.cancel()
            lock.withLock {
                modelFile.delete()
                adoptedFile.delete()
                discardStaging()
                // Only when nothing else is in it.
                directory.delete()
            }
        }
    }

    /**
     * Deletes a half-finished download that will never be continued: one more
     * than a week old, or of another revision. For launch, so a download that
     * was abandoned does not keep its megabytes for good. Does nothing while a
     * download is running.
     */
    suspend fun discardStalePart() {
        if (!lock.tryLock()) return
        try {
            withContext(Dispatchers.IO) {
                if (partFile.exists() || noteFile.exists()) resumableBytes()
                // A delivered file a dead process was half-way through installing.
                adoptedFile.delete()
            }
        } finally {
            lock.unlock()
        }
    }

    /**
     * Whether [target] is the pinned file: its exact size, then its SHA-256,
     * read a megabyte at a time. Blocking; [checkpoint] runs between chunks
     * and may throw to stop it.
     */
    fun matchesPin(target: File, checkpoint: () -> Unit = {}): Boolean {
        if (!target.isFile || target.length() != file.sizeBytes) return false
        val digest = MessageDigest.getInstance("SHA-256")
        try {
            target.inputStream().use { input ->
                val chunk = ByteArray(HASH_CHUNK_BYTES)
                while (true) {
                    checkpoint()
                    val read = input.read(chunk)
                    if (read < 0) break
                    digest.update(chunk, 0, read)
                }
            }
        } catch (_: IOException) {
            return false
        }
        return digest.digest().joinToString("") { "%02x".format(it) } == file.sha256.lowercase()
    }

    // The part file

    /** What is written beside a part: what it is part of, and the validator to continue it with. */
    @Serializable
    private data class PartNote(val revision: String, val sha256: String, val sizeBytes: Long, val etag: String? = null)

    private fun readNote(): PartNote? = try {
        if (noteFile.isFile) json.decodeFromString(PartNote.serializer(), noteFile.readText()) else null
    } catch (_: Exception) {
        null
    }

    private fun writeNote(etag: String?) {
        try {
            noteFile.writeText(json.encodeToString(PartNote.serializer(), PartNote(file.revision, file.sha256, file.sizeBytes, etag)))
        } catch (error: IOException) {
            throw storageFailure(error)
        }
    }

    private fun discardStaging() {
        partFile.delete()
        noteFile.delete()
    }

    /**
     * How much of the file an earlier attempt left that this one may build on;
     * anything it may not build on is deleted.
     *
     * Without the server's `ETag` there is nothing to ask "is it still the
     * same file?" with, so such a part is not continued either.
     */
    private fun resumableBytes(): Long {
        val note = readNote()
        val length = if (partFile.isFile) partFile.length() else 0L
        val sameFile = note != null && note.revision == file.revision && note.sha256 == file.sha256 &&
            note.sizeBytes == file.sizeBytes && note.etag != null
        val fresh = now() - partFile.lastModified() <= PART_LIFETIME_MILLIS
        if (!sameFile || !fresh || length !in 1..file.sizeBytes) {
            discardStaging()
            return 0
        }
        return length
    }

    // The exchange

    /**
     * Asks for the file from [from] on and writes what comes to the part.
     *
     * At most two requests: a server that will not continue the part — the
     * whole file again, a range that is not the one asked for, another
     * `ETag`, or 416 — is asked once more, for everything.
     */
    private suspend fun fetch(from: Long, percent: Percent, removal: Int) {
        var offset = from
        repeat(2) {
            val validator = if (offset > 0) readNote()?.etag else null
            val request = Request.Builder().url(url)
                // The bytes as they are: a compressed transfer has another length.
                .header("Accept-Encoding", "identity")
                .apply {
                    if (offset > 0 && validator != null) {
                        header("Range", "bytes=$offset-")
                        header("If-Range", validator)
                    }
                }
                .build()
            val startOver = try {
                exchange(request) { response -> receive(response, offset, validator, percent, removal) }
            } catch (error: IOException) {
                currentCoroutineContext().ensureActive()
                if (removals.get() != removal) throw EmbeddingModelError.Withdrawn()
                IssaLog.warning("ask embedding download interrupted", mapOf("kind" to error.javaClass.simpleName))
                throw when (error) {
                    is UnknownHostException, is ConnectException, is NoRouteToHostException -> EmbeddingModelError.Offline(error)
                    else -> EmbeddingModelError.DownloadFailed(cause = error)
                }
            }
            if (!startOver) return
            discardStaging()
            offset = 0
            percent.at(0)
        }
        throw EmbeddingModelError.DownloadFailed()
    }

    /** @return true when the server would not continue the part, and the file is to be asked for whole. */
    private suspend fun receive(response: Response, offset: Long, validator: String?, percent: Percent, removal: Int): Boolean {
        if (url.isHttps && generateSequence(response) { it.priorResponse }.any { !it.request.url.isHttps }) {
            throw EmbeddingModelError.DownloadFailed()
        }
        val etag = response.header("ETag")?.takeUnless { it.startsWith("W/") }
        return when {
            response.code == 206 && offset > 0 -> {
                // A server that ignores `If-Range` still says which file this
                // range is of.
                val continues = contentRange(response)?.let { (start, total) -> start == offset && total == file.sizeBytes } == true &&
                    (etag == null || etag == validator)
                if (continues) write(response, offset, percent, removal)
                !continues
            }
            response.code == 200 -> {
                // The whole file, asked for or not: whatever was here is replaced.
                discardStaging()
                val length = response.body.contentLength()
                if (length >= 0 && length != file.sizeBytes) throw EmbeddingModelError.ChecksumMismatch()
                percent.at(0)
                writeNote(etag)
                write(response, 0, percent, removal)
                false
            }
            response.code == 416 && offset > 0 -> true
            else -> {
                IssaLog.warning("ask embedding download refused", mapOf("status" to response.code.toString()))
                throw EmbeddingModelError.DownloadFailed(response.code)
            }
        }
    }

    private suspend fun write(response: Response, offset: Long, percent: Percent, removal: Int) {
        val source = response.body.source()
        val output = try {
            FileOutputStream(partFile, offset > 0)
        } catch (error: IOException) {
            throw storageFailure(error)
        }
        output.use {
            val chunk = ByteArray(WRITE_CHUNK_BYTES)
            var written = offset
            while (true) {
                currentCoroutineContext().ensureActive()
                if (removals.get() != removal) throw EmbeddingModelError.Withdrawn()
                val read = source.read(chunk)
                if (read < 0) break
                written += read
                if (written > file.sizeBytes) {
                    // More than the file: not the file.
                    output.close()
                    discardStaging()
                    throw EmbeddingModelError.ChecksumMismatch()
                }
                try {
                    output.write(chunk, 0, read)
                } catch (error: IOException) {
                    throw storageFailure(error)
                }
                percent.at(written)
            }
        }
    }

    /**
     * Sends [request] and hands its response to [read], all of it on the
     * caller's IO thread: the call, every read of the body, and the close.
     * A blocked read cannot see a cancellation, so a coroutine of its own
     * cancels the call when this one is cancelled, and the read fails at once.
     */
    private suspend fun <T> exchange(request: Request, read: suspend (Response) -> T): T = withContext(Dispatchers.IO) {
        val call = client.newCall(request)
        activeCall.set(call)
        val finished = AtomicBoolean(false)
        val canceller = launch(start = CoroutineStart.UNDISPATCHED) {
            try {
                awaitCancellation()
            } finally {
                if (!finished.get()) call.cancel()
            }
        }
        try {
            call.execute().use { response -> read(response) }
        } finally {
            finished.set(true)
            canceller.cancel()
            activeCall.compareAndSet(call, null)
        }
    }

    /** A failure to write: the storage filling up under the download, or anything else the disk did. */
    private fun storageFailure(error: IOException): EmbeddingModelError {
        IssaLog.warning("ask embedding download could not be written", mapOf("kind" to error.javaClass.simpleName))
        return if (freeSpace(directory) < WRITE_CHUNK_BYTES) EmbeddingModelError.InsufficientStorage() else EmbeddingModelError.DownloadFailed(cause = error)
    }

    /** Progress in whole percents: 99 at most until the file is in place. */
    private class Percent(private val total: Long, private val report: (Double) -> Unit) {
        private var last = -1

        fun at(bytes: Long) {
            val percent = (bytes * 100 / total.coerceAtLeast(1)).toInt().coerceIn(0, 99)
            if (percent == last) return
            last = percent
            report(percent / 100.0)
        }

        fun done() {
            last = 100
            report(1.0)
        }
    }

    companion object {
        /**
         * Google's own LiteRT-LM build of EmbeddingGemma (Apache-2.0),
         * republished byte for byte as a release of this project, which is
         * where the file is downloaded from when the store does not deliver
         * it. `Models/embeddinggemma-2-litertlm/` in the repository is the
         * file's record, and `EmbeddingModelPinTest` holds [PINNED_FILE] and
         * this address to it. A different file is a new tag, never a new file
         * under this one: every build that shipped holds this digest.
         */
        const val RELEASE_TAG = "embeddinggemma-2-litertlm-v1"
        const val DEFAULT_BASE_URL = "https://github.com/benjamin-issa/issa-reader/releases/download/$RELEASE_TAG/"

        val PINNED_FILE = EmbeddingModelFile(
            name = "embeddinggemma-2-text-270m.litertlm",
            sizeBytes = 164_626_432,
            sha256 = "2d079ee2f6f066b1f368e8d7c819f55214eaef1d0513b312321901f30ab286fb",
            revision = RELEASE_TAG,
        )

        /** Room asked for beyond the download itself, so installing never runs the device out. */
        const val FREE_SPACE_HEADROOM_BYTES = 128L * 1_024 * 1_024

        /** A part older than this is started again rather than continued. */
        const val PART_LIFETIME_MILLIS = 7L * 24 * 60 * 60 * 1_000

        private const val HASH_CHUNK_BYTES = 1_048_576
        private const val WRITE_CHUNK_BYTES = 64 * 1_024

        private val json = Json { ignoreUnknownKeys = true }

        private val CONTENT_RANGE = Regex("""bytes (\d+)-\d+/(\d+)""")

        /** A 206's `Content-Range` as (first byte, whole length), or null when it says neither. */
        private fun contentRange(response: Response): Pair<Long, Long>? {
            val match = CONTENT_RANGE.find(response.header("Content-Range").orEmpty()) ?: return null
            val start = match.groupValues[1].toLongOrNull() ?: return null
            val total = match.groupValues[2].toLongOrNull() ?: return null
            return start to total
        }
    }
}
