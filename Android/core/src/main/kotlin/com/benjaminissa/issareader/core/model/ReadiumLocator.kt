package com.benjaminissa.issareader.core.model

import kotlinx.serialization.KSerializer
import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import kotlinx.serialization.descriptors.SerialDescriptor
import kotlinx.serialization.encoding.Decoder
import kotlinx.serialization.encoding.Encoder
import kotlin.math.roundToLong

/**
 * A position inside a publication, in the shape Storyteller stores and returns.
 *
 * Verified against `applications/web/src/database/positions.ts` at tag
 * `web-v2.14.21`: the server persists this verbatim as JSON and compares stored
 * vs incoming locators with a deep equality check. That comparison is why this
 * client always authors its own locators rather than echoing one the server
 * returned: an equal timestamp paired with a structurally different locator is
 * rejected with a 409. (So do 2.14.27 and 3.0.1, which keep `textOffset`, a key
 * neither knows.)
 */
@Serializable(with = ReadiumLocator.Serializer::class)
data class ReadiumLocator(
    /**
     * Href of the resource this locator points into, as it appears in the
     * publication manifest (e.g. `OEBPS/text/ch01.xhtml`).
     */
    val href: String,
    /** Media type of the resource, e.g. `application/xhtml+xml`. */
    val type: String,
    val title: String? = null,
    val locations: Locations? = null,
    val text: Text? = null,
) {
    @Serializable
    data class Locations(
        /**
         * Fragment identifiers within the resource. For a Storyteller
         * readaloud this carries the media-overlay sentence id
         * (`{chapterId}-s{n}`).
         */
        val fragments: List<String>? = null,
        /** Progress within the resource, 0...1. */
        val progression: Double? = null,
        /** 1-based index into the publication's synthetic page list. */
        val position: Int? = null,
        /**
         * Progress through the whole publication, 0...1. This is what a UI
         * should show as "percent complete".
         */
        val totalProgression: Double? = null,
        val cssSelector: String? = null,
        val partialCfi: String? = null,
        val domRange: DomRange? = null,
        /**
         * Character index (UTF-16) into the rendered text of the resource: the
         * words as this app draws them, with the markup's indentation gone.
         *
         * An Issa extension. It is the tie-breaker when the same sentence
         * appears twice in a chapter, and it survives a font change, which a
         * page number does not. The Android renderer builds the same string as
         * the Swift one precisely so that this number means the same thing on
         * both.
         *
         * **Written as `textOffset`.** It used to go out as `charOffset`, a
         * name no one else read until Storyteller 3.0 gave it a meaning of its
         * own ([sourceOffset]) and began to open books there.
         */
        @SerialName("textOffset")
        val charOffset: Int? = null,
        /**
         * Character index into the resource's own text, counted as Storyteller
         * 3.0 counts it: every UTF-16 unit of every text node under `<body>`,
         * indentation and all, and one for each element with nothing in it. See
         * `TextOffsetMap`, which turns one into the other.
         *
         * **Written as `charOffset`**, which is the server's name for it.
         */
        @SerialName("charOffset")
        val sourceOffset: Int? = null,
    ) {
        /**
         * Puts right an offset this app wrote before 1.15.0, when it sent the
         * rendered one under the name the server now uses for the other.
         *
         * Told apart by what came with it. This app has always quoted the words
         * at its place, and never named a node; a place Storyteller works out
         * names the node and quotes nothing.
         */
        internal fun settled(quoted: Boolean): Locations =
            if (charOffset == null && sourceOffset != null && quoted &&
                cssSelector == null && partialCfi == null && domRange == null
            ) {
                copy(charOffset = sourceOffset, sourceOffset = null)
            } else {
                this
            }
    }

    /** As it is stored and sent; see [Locations.settled] for what reading one back puts right. */
    @Serializable
    @SerialName("ReadiumLocator")
    private data class Written(
        val href: String,
        val type: String,
        val title: String? = null,
        val locations: Locations? = null,
        val text: Text? = null,
    )

    internal object Serializer : KSerializer<ReadiumLocator> {
        private val written = Written.serializer()
        override val descriptor: SerialDescriptor get() = written.descriptor

        override fun serialize(encoder: Encoder, value: ReadiumLocator) =
            encoder.encodeSerializableValue(
                written, Written(value.href, value.type, value.title, value.locations, value.text),
            )

        override fun deserialize(decoder: Decoder): ReadiumLocator {
            val read = decoder.decodeSerializableValue(written)
            return ReadiumLocator(
                href = read.href, type = read.type, title = read.title,
                locations = read.locations?.settled(quoted = read.text?.highlight != null), text = read.text,
            )
        }
    }

    @Serializable
    data class DomRange(
        val start: Point,
        val end: Point? = null,
    ) {
        @Serializable
        data class Point(
            val cssSelector: String,
            val textNodeIndex: Int,
            val charOffset: Int? = null,
        )
    }

    /** Surrounding text, used to re-anchor a position if the resource changes. */
    @Serializable
    data class Text(
        val before: String? = null,
        val highlight: String? = null,
        val after: String? = null,
    )

    /** Book-level completion, 0...1, or `null` when the server has not computed it. */
    val totalProgression: Double? get() = locations?.totalProgression

    /**
     * The media-overlay sentence id this locator points at, when there is one.
     * Not a time: in a place inside an audio file the fragment says when.
     */
    val sentenceId: String? get() = locations?.fragments?.firstOrNull()?.takeIf { seconds(it) == null }

    /**
     * How far into its audio file this locator is, in seconds, when it says: the
     * `t=` of a media fragment, which is how Readium and Storyteller both write
     * it.
     */
    val audioOffset: Double?
        get() = if (isAudioScaled) locations?.fragments?.firstNotNullOfOrNull { seconds(it) } else null

    /**
     * Whether `totalProgression` is a fraction of the **audio** rather than of
     * the text.
     *
     * One field, two clocks. The reader writes a text progression with
     * `type: "application/xhtml+xml"`; the listening side writes an audio
     * progression with the track's own type. Interpreting one as the other is
     * how a reading position once resumed an audiobook tens of minutes early,
     * and how an audiobook position dropped the reader into the wrong chapter.
     */
    val isAudioScaled: Boolean get() = type.lowercase().startsWith("audio/")

    /**
     * Matches this locator's href against a publication's spine hrefs.
     *
     * The href a locator carries is not reliably the one the OPF spine uses.
     * Storyteller's Readium manifest serves absolute, percent-encoded paths,
     * the official client writes those back, and an EPUB's own spine hrefs are
     * relative to the package document. Comparing the strings directly means a
     * position written by any other client silently resolves to nothing and the
     * reader opens at chapter one.
     */
    fun matchesHref(candidate: String): Boolean = normalizeHref(href) == normalizeHref(candidate)

    /**
     * Which of [hrefs] this locator names, best first.
     *
     * [matchesHref] compares the last two components, which cannot tell
     * `vol1/text/ch01.xhtml` from `vol2/text/ch01.xhtml` in an omnibus. So every
     * href that matches is ranked by how many trailing components it shares
     * with the locator's, and equal ranks keep the book's order.
     */
    fun rankedMatches(hrefs: List<String>): List<Int> {
        val wanted = pathComponents(href).asReversed()
        fun shared(candidate: String): Int =
            wanted.zip(pathComponents(candidate).asReversed()).takeWhile { (a, b) -> a == b }.size
        return hrefs.indices
            .filter { matchesHref(hrefs[it]) }
            .map { it to shared(hrefs[it]) }
            .sortedWith(compareByDescending<Pair<Int, Int>> { it.second }.thenBy { it.first })
            .map { it.first }
    }

    /** The index in [hrefs] this locator names; see [rankedMatches]. */
    fun bestMatch(hrefs: List<String>): Int? = rankedMatches(hrefs).firstOrNull()

    companion object {
        /**
         * A time as the fragment an audio locator carries. Storyteller 3.0 reads
         * a listening place by this and nothing else: without it a place in an
         * audiobook reached none of its other apps.
         *
         * To the millisecond, and never in exponent form or with a comma.
         */
        fun timeFragment(seconds: Double): String? {
            if (!seconds.isFinite() || seconds < 0 || seconds >= 1e9) return null
            val thousandths = (seconds * 1000).roundToLong()
            val part = (thousandths % 1000).toString().padStart(3, '0').trimEnd('0')
            return "t=${thousandths / 1000}" + if (part.isEmpty()) "" else ".$part"
        }

        /** The seconds a `t=` fragment begins at, or null for any other fragment. */
        fun seconds(fragment: String): Double? {
            if (!fragment.startsWith("t=")) return null
            val value = fragment.substring(2).substringBefore(',').removePrefix("npt:")
            // `toDouble` takes a trailing `d` or `f`, which a time never has.
            if (value.isEmpty() || value.any { it !in '0'..'9' && it != '.' }) return null
            return value.toDoubleOrNull()?.takeIf { it.isFinite() && it >= 0 }
        }

        fun normalizeHref(href: String): String =
            // Compare on the last two components: enough to tell `text/ch01.xhtml`
            // from `images/ch01.xhtml`, tolerant of differing package roots.
            pathComponents(href).takeLast(2).joinToString("/")

        /**
         * The path of [href] as lowercase components, without the addressing
         * within the resource (query and fragment), `.` segments or empty ones.
         */
        private fun pathComponents(href: String): List<String> {
            var value = href.substringBefore('#').substringBefore('?')
            value = value.removingPercentEncoding() ?: value
            return value.split('/').filter { it != "." && it.isNotEmpty() }.map { it.lowercase() }
        }
    }
}
