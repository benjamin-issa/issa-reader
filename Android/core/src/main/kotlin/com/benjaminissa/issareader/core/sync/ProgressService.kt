package com.benjaminissa.issareader.core.sync

import com.benjaminissa.issareader.core.diagnostics.IssaLog
import com.benjaminissa.issareader.core.model.BookFormat
import com.benjaminissa.issareader.core.model.ReadiumLocator
import com.benjaminissa.issareader.core.model.StoredPosition
import com.benjaminissa.issareader.core.model.roundedHalfAwayFromZero
import com.benjaminissa.issareader.core.networking.ApiClient
import com.benjaminissa.issareader.core.networking.Endpoint
import com.benjaminissa.issareader.core.networking.QueryItem
import com.benjaminissa.issareader.core.networking.StorytellerError
import com.benjaminissa.issareader.core.toEpochSecondsDouble
import kotlinx.coroutines.async
import kotlinx.coroutines.coroutineScope
import kotlinx.serialization.Serializable
import java.time.Instant

/**
 * Reads and writes reading position.
 *
 * The server's contract has two sharp edges, both verified against a running
 * instance:
 *
 * - It rejects a write whose timestamp is older than the stored one **and**
 *   one whose timestamp is equal but whose locator differs, so timestamps are
 *   milliseconds. Second resolution causes avoidable conflicts.
 * - Writing a position silently moves the book's reading status: to "Reading"
 *   below 98% and to "Read" at or above it. Callers should not also set status
 *   by hand, and should expect it to change underneath them. The exception is
 *   a 3.x book with no status at all, which the server means to advance but
 *   cannot — its UPDATE finds no status row — so there, and only there, the
 *   client sets it; see [StatusAdvance].
 */
class ProgressService(private val client: ApiClient) {
    @Serializable
    internal data class PositionBody(val locator: ReadiumLocator, val timestamp: Double)

    /**
     * The place the server holds for a book, or null when it holds none.
     *
     * @param format the edition it is wanted in. A Storyteller 3 server is then
     *   asked for the place in that edition, which it works out better than this
     *   app can from a place in the other. And for the older kind as well, because
     *   the two can differ: a place an older app saves, with nothing in it the
     *   server can find in the book again, is kept as that kind alone. The newer
     *   is where the reader is.
     */
    suspend fun current(bookUuid: String, format: BookFormat? = null): StoredPosition? = held(bookUuid, format).place

    /**
     * What a server holds for a book.
     *
     * @property place where the reader is.
     * @property words the words there, where [place] is a second in an audio file
     *   and the server has found what is said in it. An ebook is opened at these:
     *   it has no audio to find the second in.
     */
    data class Held(val place: StoredPosition?, val words: StoredPosition? = null)

    /** The same as [current], with the words there beside it where somebody was listening. */
    suspend fun held(bookUuid: String, format: BookFormat?): Held {
        if (format == null || !client.takesProgressDocuments()) return Held(position(bookUuid))
        return coroutineScope {
            val asked = async { document(bookUuid, format) }
            val position = position(bookUuid)
            val document = asked.await()
            val place = newer(document, position)
            Held(
                place,
                document?.takeIf {
                    place != null && place.locator.isAudioScaled && !it.locator.isAudioScaled &&
                        it.timestamp == place.timestamp
                },
            )
        }
    }

    /**
     * The place the server holds for a book whose older kind of position is
     * already to hand, as a book fetched from it carries one.
     */
    suspend fun newest(bookUuid: String, format: BookFormat, beside: StoredPosition?): StoredPosition? =
        if (client.takesProgressDocuments()) newer(document(bookUuid, format), beside) else beside

    /**
     * The place in one edition, as Storyteller 3 keeps it. Null when it has none,
     * or cannot be asked: the older kind is always asked for beside it, and says
     * whether the server is there at all.
     */
    private suspend fun document(bookUuid: String, format: BookFormat): StoredPosition? = try {
        client.get(
            Endpoint.V3.progress(bookUuid), ProgressDocument.serializer(), listOf(QueryItem("format", format.rawValue)),
        ).position(format)
    } catch (_: StorytellerError) {
        null
    }

    private suspend fun position(bookUuid: String): StoredPosition? = try {
        client.get(Endpoint.positions(bookUuid), StoredPosition.serializer())
    } catch (_: StorytellerError.NotFound) {
        // No position yet simply means the book has not been opened.
        null
    }

    /**
     * Writes a position, reconciling if the server already has a newer one.
     *
     * Returns the position that ended up winning, so the caller can jump to it
     * rather than silently continuing from a place the user has already moved
     * past on another device.
     */
    suspend fun save(
        locator: ReadiumLocator, bookUuid: String, timestamp: Double = now(), format: BookFormat? = null,
    ): StoredPosition? = try {
        send(client, locator, bookUuid, timestamp, format)
        StoredPosition(uuid = null, locator = locator, timestamp = timestamp)
    } catch (_: StorytellerError.PositionConflict) {
        // Another device is further along, or wrote a different locator at
        // the same instant. The server's copy wins; report it back.
        current(bookUuid, format)
    }

    companion object {
        /**
         * Which of the two kinds says where the reader is: the newer, and the
         * document when they are one place, as they are after every save the
         * server understood.
         *
         * The fraction is taken from the other then. The document's is whatever
         * the app that saved it was counting in, audio or text, for every edition;
         * the server works the position's out for the text it is in.
         *
         * A place somebody was listening at is one place said two ways: the
         * position has the file and the second, and the document the words found
         * there. The second is kept, because without the read-along to hand nothing
         * finds it again from the words.
         */
        internal fun newer(document: StoredPosition?, position: StoredPosition?): StoredPosition? {
            if (document == null) return position
            if (position == null || position.timestamp < document.timestamp) return document
            // This app's own, which says more: the words at the place, and where
            // they are on the page.
            if (position.timestamp > document.timestamp || position.locator.locations?.charOffset != null) return position
            if (position.locator.isAudioScaled && !document.locator.isAudioScaled) return position
            val fraction = position.locator.totalProgression
                ?.takeIf { position.locator.isAudioScaled == document.locator.isAudioScaled }
            return position.copy(
                locator = if (fraction == null) {
                    document.locator
                } else {
                    document.locator.copy(locations = document.locator.locations?.copy(totalProgression = fraction))
                },
            )
        }

        /**
         * Sends a place, as the server at the other end takes one.
         *
         * A Storyteller 3 server is given a [ProgressDocument], where the place can
         * be said in one. What it will not take goes the older way instead, so that
         * no place is lost to it: an edition it cannot open, a chapter it cannot
         * find (3.0.1 answers that one with a 500), or a server put back to an
         * older version. Anything else, a newer place above all, is its answer.
         *
         * What it does take is sent the older way as well, at the same time of
         * writing. The library and every other device go by the older kind, and the
         * server makes one from a document only where the place is among words it
         * has matched to the audio: a foreword nobody reads aloud left it where it
         * was. Where it did make one, it says so with a conflict, and that one stands.
         *
         * A place in the audiobook's own files goes the older way alone. It is kept
         * there to the second, and 3.0.1 works the documents out from it wherever it
         * can. Sent as a document it came back as the words near it, which a device
         * without the read-along cannot play from, and for a book with no
         * read-along, or an audiobook in one file, it reached no other device at all.
         */
        internal suspend fun send(
            client: ApiClient, locator: ReadiumLocator, bookUuid: String, timestamp: Double, format: BookFormat?,
        ) {
            val document = format?.takeUnless { locator.isAudioScaled && it == BookFormat.AUDIOBOOK }
                ?.let { ProgressDocument.of(locator, timestamp) }
            var isKept = false
            if (format != null && document != null && client.takesProgressDocuments()) {
                try {
                    client.post(
                        Endpoint.V3.progress(bookUuid), document, ProgressDocument.serializer(),
                        listOf(QueryItem("format", format.rawValue)),
                    )
                    isKept = true
                } catch (_: StorytellerError.NotFound) {
                    client.lostProgressDocuments()
                } catch (e: StorytellerError.Server) {
                    if (e.status != 400 && e.status != 500) throw e
                    IssaLog.warning(
                        "progress document refused; sent as a position",
                        mapOf(
                            "book" to bookUuid, "format" to format.rawValue, "status" to e.status.toString(),
                            "reference" to document.references.first(), "message" to (e.serverMessage ?: "none"),
                        ),
                    )
                }
            }
            try {
                client.post(Endpoint.positions(bookUuid), PositionBody(locator, timestamp), PositionBody.serializer())
            } catch (e: StorytellerError.PositionConflict) {
                // The server made its own from the document.
                if (!isKept) throw e
            } catch (e: StorytellerError.NotFound) {
                // A server that has given the older route up.
                if (!isKept) throw e
            }
        }

        /** Epoch milliseconds, matching what the server stores and compares. */
        fun now(): Double = (Instant.now().toEpochSecondsDouble() * 1000).roundedHalfAwayFromZero()
    }
}
