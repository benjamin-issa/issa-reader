package com.benjaminissa.issareader.core.sync

import com.benjaminissa.issareader.core.KeyValueStore
import com.benjaminissa.issareader.core.model.BookFormat
import com.benjaminissa.issareader.core.model.ReadiumLocator
import com.benjaminissa.issareader.core.model.StoredPosition
import com.benjaminissa.issareader.core.model.asProgression
import com.benjaminissa.issareader.core.model.removingPercentEncoding
import com.benjaminissa.issareader.core.networking.StorytellerDate
import kotlinx.serialization.Serializable
import java.time.Instant
import java.time.ZoneOffset
import java.time.format.DateTimeFormatter
import java.util.UUID
import kotlin.math.roundToLong

/**
 * A reading or listening place as Storyteller 3 keeps one, and as
 * `/api/v3/books/{uuid}/progress` takes and returns it. The Swift client's
 * `ProgressDocument`.
 *
 * A place here is a list of references into the book's own files:
 *
 * - `OEBPS/text/ch01.xhtml#char=4596`, so many characters into a chapter's file
 *   ([ReadiumLocator.Locations.sourceOffset]);
 * - `OEBPS/text/ch01.xhtml#ch01-s40`, an element in it;
 * - `Audio/01.mp3#t=12.5`, so many seconds into an audio file.
 *
 * The server works out the rest from whichever it is given: where the same words
 * are in the book's other edition, the audio that speaks them, and the older
 * kind of position, which `GET /api/v2/books` goes on carrying.
 *
 * Verified against a running 3.0.1. What the older route does with a place is why
 * this one is used where there is one: it has to guess which edition the place is
 * in, and a place in an audio file without its seconds it drops.
 *
 * @property modified when the reader was there, in ISO 8601, to the millisecond.
 *   A place older than the one the server holds is refused with a 409.
 * @property progression how far through the book, 0...1.
 */
@Serializable
data class ProgressDocument(
    val title: String? = null,
    val modified: String,
    val device: Device,
    val progression: Double,
    val references: List<String>,
) {
    /**
     * What saved the place. The server keeps it and shows it to no one yet; its
     * own app sends the device's name here.
     *
     * @property id a URI. Anything else is refused.
     */
    @Serializable
    data class Device(val id: String, val name: String)

    /**
     * The place as the rest of the app knows one, or null when nothing in it is a
     * place this app can find.
     */
    fun position(format: BookFormat): StoredPosition? {
        val timestamp = milliseconds(modified) ?: return null
        val places = references.mapNotNull(Reference::of)
        val locator = if (format == BookFormat.AUDIOBOOK) {
            val audio = places.firstOrNull { it.seconds != null } ?: return null
            val time = ReadiumLocator.timeFragment(audio.seconds ?: return null) ?: return null
            ReadiumLocator(
                href = audio.path, type = audioType(audio.path), title = title,
                locations = ReadiumLocator.Locations(fragments = listOf(time), totalProgression = progression),
            )
        } else {
            val character = places.firstOrNull { it.character != null }
            val element = places.firstOrNull { it.element != null && (character == null || it.path == character.path) }
            ReadiumLocator(
                href = character?.path ?: element?.path ?: return null, type = "application/xhtml+xml", title = title,
                locations = ReadiumLocator.Locations(
                    // The sentence, in a read-along, is what the audio is found
                    // by. In an ebook it is whatever element came before, a
                    // chapter's heading more often than not, and would be taken
                    // for where the page begins.
                    fragments = element?.element?.takeIf { format == BookFormat.READALOUD || character == null }
                        ?.let { listOf(it) },
                    totalProgression = progression,
                    sourceOffset = character?.character,
                ),
            )
        }
        return StoredPosition(locator = locator, timestamp = timestamp)
    }

    /** One reference, taken apart. */
    private class Reference(
        val path: String, val character: Int? = null, val element: String? = null, val seconds: Double? = null,
    ) {
        companion object {
            fun of(reference: String): Reference? {
                val path = reference.substringBefore('#').let { it.removingPercentEncoding() ?: it }
                val fragment = reference.substringAfter('#', "")
                if (path.isEmpty() || fragment.isEmpty()) return null
                if (fragment.startsWith("char=")) {
                    // A range is allowed, and begins where the place is.
                    val first = fragment.removePrefix("char=").takeWhile { it in '0'..'9' }
                    return first.toIntOrNull()?.let { Reference(path, character = it) }
                }
                ReadiumLocator.seconds(fragment)?.let { return Reference(path, seconds = it) }
                // An `epubcfi(…)` or a `crengine(…)`. The server always sends the
                // others beside them.
                if ('(' in fragment || '=' in fragment) return null
                return Reference(path, element = fragment.removingPercentEncoding() ?: fragment)
            }
        }
    }

    companion object {
        /**
         * The place a locator names, or null when it names none the server could
         * find in the book again: a fraction of a chapter and nothing else.
         */
        fun of(locator: ReadiumLocator, timestamp: Double, device: Device = ProgressDevice.current): ProgressDocument? {
            val path = path(locator.href) ?: return null
            val modified = string(timestamp) ?: return null
            val offset = locator.locations?.sourceOffset
            val element = locator.sentenceId
            val reference = when {
                locator.isAudioScaled ->
                    "$path#${locator.audioOffset?.let(ReadiumLocator::timeFragment) ?: return null}"
                // By itself. The element this app names is the first to *begin* on
                // the page, which is not where the page does, and the server works
                // out the one the character is in.
                offset != null && offset >= 0 -> "$path#char=$offset"
                // Not one the server would read as something else.
                !element.isNullOrEmpty() && '=' !in element && '(' !in element -> "$path#${encode(element, FRAGMENT)}"
                else -> return null
            }
            return ProgressDocument(
                title = locator.title, modified = modified, device = device,
                progression = locator.totalProgression?.asProgression ?: 0.0, references = listOf(reference),
            )
        }

        /**
         * A file's path as a URI reference: percent-encoded once, whether or not
         * it already was, and from the book's root.
         *
         * Encoded as the server encodes its own, by JavaScript's
         * `encodeURIComponent`. It compares the two as they are written, so a comma
         * or an ampersand left bare is a file it does not have, and the place is
         * taken and matched to nothing.
         */
        internal fun path(href: String): String? {
            val bare = href.substringBefore('#')
            val rooted = (bare.removingPercentEncoding() ?: bare).trimStart('/')
            if (rooted.isEmpty() || "://" in rooted) return null
            return encode(rooted, PATH)
        }

        // What the server leaves alone in a path, and Foundation in a fragment.
        private const val PATH = "-_.!~*'()/"
        private const val FRAGMENT = "-._~!\$&'()*+,;=:@/?"

        private fun encode(text: String, allowed: String): String = buildString {
            for (byte in text.encodeToByteArray()) {
                val unit = byte.toInt() and 0xFF
                val character = unit.toChar()
                if (character in 'a'..'z' || character in 'A'..'Z' || character in '0'..'9' || character in allowed) {
                    append(character)
                } else {
                    append('%').append("%02X".format(unit))
                }
            }
        }

        private fun audioType(path: String): String = when (path.substringAfterLast('.', "").lowercase()) {
            "m4a", "m4b", "mp4", "aac" -> "audio/mp4"
            "ogg", "oga", "opus" -> "audio/ogg"
            "flac" -> "audio/flac"
            "wav" -> "audio/wav"
            else -> "audio/mpeg"
        }

        // By whole numbers, because a place is known by its timestamp: this app
        // compares one it wrote with the one the server sends back, to the
        // millisecond.

        private val iso = DateTimeFormatter.ofPattern("yyyy-MM-dd'T'HH:mm:ss.SSS'Z'").withZone(ZoneOffset.UTC)

        internal fun string(timestamp: Double): String? {
            if (!timestamp.isFinite() || timestamp < 0 || timestamp >= 253_402_300_800_000.0) return null
            return iso.format(Instant.ofEpochMilli(timestamp.roundToLong()))
        }

        internal fun milliseconds(string: String): Double? = StorytellerDate.parse(string)?.toEpochMilli()?.toDouble()
    }
}

/**
 * Who this app says it is when it saves a place on a Storyteller 3 server.
 *
 * A name a person would know, and a number made up for the purpose the first time
 * it is asked for, which says nothing about the device. It goes to the reader's
 * own server and nowhere else (`PRIVACY-ANDROID.md`).
 */
object ProgressDevice {
    private const val KEY = "progressDeviceID"
    private const val NAME = "Issa Reader on Android"

    /** Where the number is kept. Set once, at launch; until then it lasts as long as the app runs. */
    @Volatile
    var store: KeyValueStore? = null

    @Volatile
    private var made: String? = null

    val current: ProgressDocument.Device
        @Synchronized get() {
            val kept = store?.getString(KEY)?.takeIf { isNumber(it) }
            val id = kept ?: made ?: UUID.randomUUID().toString()
            made = id
            if (kept == null) store?.putString(KEY, id)
            return ProgressDocument.Device(id = "urn:uuid:$id", name = NAME)
        }

    private fun isNumber(text: String): Boolean = runCatching { UUID.fromString(text) }.isSuccess
}
