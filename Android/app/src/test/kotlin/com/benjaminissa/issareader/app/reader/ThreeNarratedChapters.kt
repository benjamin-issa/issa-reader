package com.benjaminissa.issareader.app.reader

import com.benjaminissa.issareader.app.ReaderOpening
import com.benjaminissa.issareader.app.SilentAudio
import com.benjaminissa.issareader.app.TestEpub
import com.benjaminissa.issareader.app.close
import com.benjaminissa.issareader.app.mainTest
import com.benjaminissa.issareader.app.testScope
import com.benjaminissa.issareader.core.model.ReadiumLocator
import com.benjaminissa.issareader.core.model.StoredPosition
import com.benjaminissa.issareader.core.sync.PositionOrigin
import kotlinx.coroutines.CoroutineScope
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue

/**
 * Three narrated chapters of several pages each, a sentence to a paragraph and
 * every sentence with an id of its own: what the suites about the page and the
 * voice moving separately stand on.
 */
internal object ThreeNarratedChapters {
    val pageSize = PageSize(340.0, 420.0)
    const val SENTENCES = 30

    /** When the place the book opens at was written, in epoch milliseconds. */
    const val STORED_AT = 1_766_000_000_000.0

    fun href(chapter: Int) = "OEBPS/ch$chapter.xhtml"

    fun words(sentence: Int, chapter: Int) = "Sentence $sentence of chapter $chapter,"

    fun epub(): ByteArray = TestEpub.data(
        chapters = (1..3).map { chapter ->
            TestEpub.Chapter(
                id = "ch$chapter",
                title = "Chapter $chapter",
                body = (0 until SENTENCES).joinToString("") {
                    "<p><span id=\"c${chapter}s$it\">${words(it, chapter)} set down at length so that a chapter of them runs to several pages here.</span></p>"
                },
                narrated = (0 until SENTENCES).map { "c${chapter}s$it" },
            )
        },
        audio = SilentAudio.wav(3 * SENTENCES),
    )

    fun place(chapter: Int, fragment: String, at: Double) = StoredPosition(
        locator = ReadiumLocator(
            href = href(chapter),
            type = "application/xhtml+xml",
            locations = ReadiumLocator.Locations(fragments = listOf(fragment), totalProgression = chapter / 4.0),
        ),
        timestamp = at,
    )

    /** A write the reader made, as it left for the server. */
    data class Written(val locator: ReadiumLocator, val origin: PositionOrigin)

    class Reading(val model: ReaderModel, val opening: ReaderOpening) {
        val written = ArrayList<Written>()

        /** Where a sentence begins in the chapter on screen. */
        fun start(fragment: String): Int = checkNotNull(model.layout?.fragmentRange(fragment)) { "$fragment is not in this chapter" }.location

        fun pageOf(fragment: String): Int? = model.layout?.pageContainingFragment(fragment)?.index

        /**
         * The voice on a sentence, not playing. What the reader hears of it is
         * what it hears of a voice that got there by itself.
         */
        suspend fun putVoice(on: String, chapter: Int) {
            val entry = checkNotNull(model.timeline?.exactEntryForFragment(on, href(chapter)))
            assertTrue(checkNotNull(model.readalong).prepare(entry))
        }

        /** Makes the save the debounce would have made, and gives back what it wrote, or null when it wrote nothing. */
        suspend fun save(): Written? {
            model.cancelPendingSave()
            written.clear()
            model.saveProgress()
            return written.lastOrNull()
        }
    }

    /** The book open on [fragment], part way through a chapter, with its narration ready. */
    suspend fun opened(scope: CoroutineScope, chapter: Int = 1, fragment: String = "c1s12"): Reading =
        opened(scope, place(chapter, fragment, STORED_AT))

    suspend fun opened(scope: CoroutineScope, stored: StoredPosition): Reading {
        val opening = ReaderOpening(epub(), position = stored)
        val model = opening.model(scope)
        val reading = Reading(model, opening)
        model.enqueuePosition = { locator, _, origin ->
            reading.written.add(Written(locator, origin))
            true
        }
        model.open(pageSize)
        assertEquals(ReaderModel.Phase.Ready, model.phase)
        assertTrue("a chapter has to run to several pages", model.pageCount >= 5)
        model.cancelPendingSave()
        return reading
    }

    /** Runs a test's body, and takes down every book it opened. */
    fun run(body: suspend (open: suspend (StoredPosition?) -> Reading) -> Unit) = mainTest {
        val scope = testScope()
        val readings = ArrayList<Reading>()
        try {
            body { stored -> (if (stored == null) opened(scope) else opened(scope, stored)).also { readings += it } }
        } finally {
            readings.forEach {
                it.model.readalong?.player?.pause()
                it.opening.tearDown()
            }
            scope.close()
        }
    }
}
