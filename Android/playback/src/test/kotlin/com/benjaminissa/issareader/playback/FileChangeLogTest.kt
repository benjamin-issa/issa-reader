package com.benjaminissa.issareader.playback

import com.benjaminissa.issareader.core.diagnostics.IssaLog
import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

// The log's half of `FileChangeTests.swift`, over the scripted engine.

/**
 * The narration running off the end of one audio file and into the next, as
 * the log tells it.
 *
 * On an iPhone a read-along went silent at exactly this moment, with the
 * player's clock running on and nothing in the log (17 Dec 2026). What the
 * iPhone changed about the moment itself does not carry over — this engine
 * waits for its item by itself, asks for audio focus once, and has one gain
 * stage for its whole life. The lines do: each file change, the next file's
 * start, and where the sound was going, written the same on both clients so
 * that a silence on either can be read.
 */
class FileChangeLogTest {
    private val chapterThree = "OEBPS/ch03.xhtml"
    private val track3 = "OEBPS/Audio/track3.mp3"

    /** One sentence and one chapter to a file, each begun at its first second. */
    private val threeFiles = narration(
        Clip("ch01-s0", Shapes.chapterOne, Shapes.track1, 0.0, 5.0),
        Clip("ch02-s0", Shapes.chapterTwo, Shapes.track2, 0.0, 5.0),
        Clip("ch03-s0", chapterThree, track3, 0.0, 4.0),
    )

    private fun written(): List<String> = IssaLog.export().split("\n").filter { it.isNotEmpty() }

    /** How many lines the log holds now: a place to read on from. */
    private fun mark(): Int = written().size

    /** Lines of the log written since [mark] that say [message]. */
    private fun lines(message: String, mark: Int): List<String> = written().drop(mark).filter { it.contains(message) }

    /** One field of a line, as it was written. */
    private fun field(key: String, line: String): String? =
        line.split(" ").firstOrNull { it.startsWith("$key=") }?.removePrefix("$key=")

    @Test
    fun aFileChangeIsWritten() = runTest {
        val readalong = makeReadalong(backgroundScope, threeFiles)
        val subject = readalong.subject
        try {
            val entries = threeFiles.entries
            readalong.backend.output = mapOf("route" to "speaker", "deviceVolume" to "0.40")
            subject.player.gain = VolumeTrim.gain(-6)
            assertTrue(subject.play(entries[0]))
            assertTrue(settle { subject.player.isPlaying })
            var seen = mark()
            for ((index, href) in listOf(Shapes.track2, track3).withIndex()) {
                readalong.backend.finishItem()
                assertTrue(settle { subject.player.currentAudioHref == href && subject.movesInFlight == 0 })

                val written = lines("audio file change", seen).filter { field("to", it) == AudioPlayer.fileTag(href) }
                assertEquals("file ${index + 1}: $written", 1, written.size)
                val line = written.single()
                val before = if (index == 0) Shapes.track1 else Shapes.track2
                assertEquals(line, AudioPlayer.fileTag(before), field("from", line))
                assertEquals(line, "loaded", field("outcome", line))
                assertEquals(line, "playing", field("intent", line))
                assertEquals(line, "%.1f".format(java.util.Locale.ROOT, Silence.DURATION), field("duration", line))
                // The gain stage carries the level here, at any setting, so
                // the engine's own volume is left to the sleep timer's fade.
                assertEquals(line, "1.00", field("volume", line))
                assertEquals(line, "0.50", field("gain", line))
                assertEquals("the route the engine named: $line", "speaker", field("route", line))
                assertEquals(line, "0.40", field("deviceVolume", line))
                assertTrue(line, field("loadMs", line)?.toLongOrNull() != null)
                assertFalse("the line names the file: $line", line.contains(File(href).name))

                // And the next file's start is said, though the book was
                // already playing.
                val started = lines("audio playing", seen).filter { field("tag", it) == AudioPlayer.fileTag(href) }
                assertTrue("$started", started.any { field("why", it) == "nextFile" && field("route", it) == "speaker" })
                assertTrue(subject.player.isPlaying)
                seen = mark()
            }
        } finally {
            readalong.delete()
        }
    }

    /** A start that is not a file change writes no file-change line. */
    @Test
    fun aStartIsNotAFileChange() = runTest {
        val readalong = makeReadalong(backgroundScope, threeFiles)
        val subject = readalong.subject
        try {
            val start = mark()
            assertTrue(subject.play(threeFiles.entries[1]))
            assertTrue(settle { subject.player.isPlaying })

            assertTrue(lines("audio file change", start).none { field("to", it) == AudioPlayer.fileTag(Shapes.track2) })
            val started = lines("audio playing", start).filter { field("tag", it) == AudioPlayer.fileTag(Shapes.track2) }
            assertTrue("$started", started.any { field("why", it) == "reader" })
        } finally {
            readalong.delete()
        }
    }

    /** A file change whose file will not open is written with what became of it. */
    @Test
    fun aFailedFileChangeIsWritten() = runTest {
        val player = scriptedPlayer()
        val directory = scratchDirectory("issa-file-change")
        try {
            assertEquals(AudioPlayer.LoadOutcome.LOADED, player.load(AudioLocation.LocalFile(Silence.file), "one.wav"))
            player.play()
            val start = mark()
            val missing = File(directory, "gone.m4a")

            val outcome = player.load(AudioLocation.LocalFile(missing), "Audio/gone.m4a", fileChange = true)

            assertEquals(AudioPlayer.LoadOutcome.FAILED, outcome)
            val written = lines("audio file change", start).filter { field("to", it) == AudioPlayer.fileTag("Audio/gone.m4a") }
            assertEquals("$written", 1, written.size)
            assertEquals("failed", field("outcome", written.single()))
            assertEquals(AudioPlayer.fileTag("one.wav"), field("from", written.single()))
        } finally {
            directory.deleteRecursively()
        }
    }

    /**
     * The tag is the one the iPhone writes for the same file, so a line from
     * either client names it the same way: these are the values
     * `FileChangeTests.swift` holds Swift's `fileTag` to.
     */
    @Test
    fun aFileIsTaggedAsTheIPhoneTagsIt() {
        assertEquals("58e64cdf", AudioPlayer.fileTag("OEBPS/Audio/track1.mp3"))
        assertEquals("58e64cdf", AudioPlayer.fileTag("track1.mp3"))
        assertEquals("64e99f10", AudioPlayer.fileTag("a.wav"))
        assertEquals("", AudioPlayer.fileTag(null))
        assertEquals("", AudioPlayer.fileTag(""))
    }
}
