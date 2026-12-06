package com.benjaminissa.issareader.ask

import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

/**
 * `AskVoiceAlternative`, and the spoiler-safe names a speech recogniser is
 * given. Swift's `AskVoiceAlternativeTests` (1.11.0, PR #24), every test.
 *
 * The two books of names differ from Swift's by two words each. There every
 * sentence opens with its character's name ("Maren met Corbin… Maren spoke…"),
 * which the system's tagger knows for a name anyway; [HeuristicNameTagger]
 * takes a capital that only ever opens a sentence for grammar, so here the
 * second and third sentences open on "Later" and "Then".
 */
class AskVoiceAlternativeTest {
    private fun segment(text: String, vararg alternatives: String) = AskVoiceAlternative.Segment(text, alternatives.toList())

    private fun inDirectory(block: suspend (File) -> Unit) = runBlocking {
        val dir = AskFixture.temporaryDirectory()
        try {
            block(dir)
        } finally {
            AskFixture.remove(dir)
        }
    }

    /** A recogniser's alternative that holds a name already read is offered, and replaces only the word it lines up with. */
    @Test
    fun matchesFullAndTailOnlyAlternatives() {
        val names = listOf("Maren", "Corbin", "Kestrel")

        // An alternative for the whole sentence.
        val full = AskVoiceAlternative.suggestions(
            "Who is coastal?",
            segments = listOf(segment("Who is coastal?", "Who is Kestrel?")),
            readNames = names,
        )
        assertEquals(1, full.size)
        assertEquals("coastal", full[0].original)
        assertEquals("Kestrel", full[0].replacement)
        assertEquals("Who is Kestrel?", full[0].applied("Who is coastal?"))

        // An alternative for the last words alone, as a recogniser that
        // works a few words at a time gives them.
        val tail = AskVoiceAlternative.suggestions(
            "Who is coastal?",
            segments = listOf(segment("Who is", "Who is"), segment("coastal?", "coastal?", "Kestrel?")),
            readNames = names,
        )
        assertEquals(1, tail.size)
        assertEquals("Who is Kestrel?", tail[0].applied("Who is coastal?"))
    }

    /** Alternatives are lined up with their own segment in a dictation of several sentences. */
    @Test
    fun multiSentenceSegmentAlignment() {
        val chips = AskVoiceAlternative.suggestions(
            "Who is coastal? Where did she go?",
            segments = listOf(
                segment("Who is coastal?", "Who is Kestrel?"),
                segment("Where did she go?", "Where did she go?"),
            ),
            readNames = listOf("Kestrel", "Maren"),
        )
        assertEquals(1, chips.size)
        assertEquals("coastal", chips[0].original)
        assertEquals("Who is Kestrel? Where did she go?", chips[0].applied("Who is coastal? Where did she go?"))
    }

    /** A name not yet read, a name already in the transcript, and a common word or an honorific are never offered. */
    @Test
    fun ignoresUnreadOrAlreadyPresentOrCommonWords() {
        val unread = AskVoiceAlternative.suggestions(
            "Who is quarrel?",
            segments = listOf(segment("Who is quarrel?", "Who is SecretVillain?")),
            readNames = listOf("Maren", "Corbin"),
        )
        assertTrue(unread.isEmpty())

        val already = AskVoiceAlternative.suggestions(
            "Who is Maren?",
            segments = listOf(segment("Who is Maren?", "Who is Maren?")),
            readNames = listOf("Maren"),
        )
        assertTrue(already.isEmpty())

        val common = AskVoiceAlternative.suggestions(
            "Who is a doctor?",
            segments = listOf(segment("Who is a doctor?", "Who is The Professor?")),
            readNames = listOf("The Harbor", "Professor Maren", "Order of the Lantern"),
        )
        assertTrue(common.isEmpty())
    }

    /**
     * Android's own, beside Swift's: a chip is applied to the place it was
     * made for and nowhere else — the second "coastal" of two, and nothing at
     * all once the text under it has changed.
     */
    @Test
    fun aChipIsAppliedToItsOwnPlaceOnly() {
        val transcript = "Is coastal near the coastal road? Who is coastal?"
        val chips = AskVoiceAlternative.suggestions(
            transcript,
            segments = listOf(
                segment("Is coastal near the coastal road?", "Is coastal near the coastal road?"),
                segment("Who is coastal?", "Who is Kestrel?"),
            ),
            readNames = listOf("Kestrel"),
        )
        assertEquals(1, chips.size)
        assertEquals(transcript.lastIndexOf("coastal") until transcript.length - 1, chips[0].matchUtf16Range)
        assertEquals("Is coastal near the coastal road? Who is Kestrel?", chips[0].applied(transcript))
        // Edited since: the word is no longer where the chip was made for.
        assertEquals("Who is the coastal one?", chips[0].applied("Who is the coastal one?"))
        assertEquals("", chips[0].applied(""))
    }

    /** The recogniser's names stay strictly before the reading boundary: nothing from an unread chapter. */
    @Test
    fun speechHintNamesRespectsBoundary() = inDirectory { dir ->
        val file = File(dir, "book.epub")
        TestEpub.write(
            file,
            title = "Harbor Watch",
            authors = listOf("Elena Vance"),
            chapters = listOf(
                TestEpub.Chapter("ch1.xhtml", "Chapter 1", "Maren met Corbin at the harbor. Later Maren spoke to Corbin again. Then Maren trusted Corbin."),
                TestEpub.Chapter("ch2.xhtml", "Chapter 2", "Zephira arrived in secret. Zephira met Zephira's twin. Zephira hid."),
            ),
        )
        val source = BookSource("voice-book-1", file)
        val store = AskIndexStore(dir)
        store.prepare(source)

        val chapter1End = ReadingBoundary(
            spineIndex = 0, charOffset = 99_999, chapterTitle = "Chapter 1", pageNumber = 1, kind = ReadingBoundary.Kind.PAGE_END,
        )
        val scope = AskScope(current = AskScope.Volume(source, chapter1End))
        val result = store.speechHintNames(scope)
        assertTrue("${result.hints}", "Maren" in result.hints)
        assertTrue("${result.hints}", "Corbin" in result.hints)
        assertFalse("Zephira" in result.hints)
        assertFalse("Zephira" in result.allReadNames)
    }

    /** The recogniser's names take in a guarded earlier book behind the open one, and never its preview of the next. */
    @Test
    fun speechHintNamesAcrossASeries() = inDirectory { dir ->
        val filler = "The northern sea carried cold spray across the timber deck while the lanterns swung in the wind. ".repeat(35)
        val earlierFile = File(dir, "book1.epub")
        TestEpub.write(
            earlierFile,
            title = "The First Tide",
            authors = listOf("Elena Vance"),
            chapters = listOf(
                TestEpub.Chapter(
                    "ch1.xhtml", "Chapter 1",
                    "Thomas met Eleanor at the harbor. Later Thomas spoke to Eleanor again. Then Thomas trusted Eleanor. $filler",
                ),
                TestEpub.Chapter("ch2.xhtml", "Chapter 2", "Waves broke over the prow as the fleet rounded the headland. $filler"),
                TestEpub.Chapter("ch3.xhtml", "Chapter 3", "Watchfires flickered along the high ridge above the harbor mouth. $filler"),
                TestEpub.Chapter("ch4.xhtml", "Chapter 4", "The fleet escaped through the ice channel toward the southern coast. $filler"),
                TestEpub.Chapter(
                    "preview.xhtml", "Excerpt from The Second Tide",
                    "Read on for an excerpt from the next book in the series, The Second Tide, " +
                        "available now! Margaret arrived in secret. Margaret met Margaret's twin. Margaret hid.",
                ),
            ),
        )
        val currentFile = File(dir, "book2.epub")
        TestEpub.write(
            currentFile,
            title = "The Second Tide",
            authors = listOf("Elena Vance"),
            chapters = listOf(
                TestEpub.Chapter("ch1.xhtml", "Chapter 1", "Maren met Corbin at the harbor. Later Maren spoke to Corbin again. Then Maren trusted Corbin."),
                TestEpub.Chapter("ch2.xhtml", "Chapter 2", "Zephira arrived in secret. Zephira met Zephira's twin. Zephira hid."),
            ),
        )
        val earlier = BookSource("voice-series-1", earlierFile)
        val current = BookSource("voice-series-2", currentFile)
        val store = AskIndexStore(dir)
        store.prepare(earlier)
        store.prepare(current)

        // As the sheet hands it over before anything has been asked: the
        // earlier book not yet guarded, which the read does for itself.
        val chapter1End = ReadingBoundary(
            spineIndex = 0, charOffset = 99_999, chapterTitle = "Chapter 1", pageNumber = 1, kind = ReadingBoundary.Kind.PAGE_END,
        )
        val scope = AskScope(
            current = AskScope.Volume(current, chapter1End, bookNumber = 2),
            earlier = listOf(AskScope.Volume.earlier(earlier, bookNumber = 1)),
        )
        val result = store.speechHintNames(scope)
        assertTrue("${result.allReadNames}", "Thomas" in result.allReadNames)
        assertTrue("${result.allReadNames}", "Eleanor" in result.allReadNames)
        assertFalse("Margaret" in result.allReadNames)
        assertFalse("Zephira" in result.allReadNames)
        val maren = result.hints.indexOf("Maren")
        val thomas = result.hints.indexOf("Thomas")
        assertTrue("${result.hints}", maren >= 0 && thomas >= 0)
        assertTrue("${result.hints}", maren < thomas)

        // Short of room, the open book keeps half and the earlier book the rest.
        val tight = store.speechHintNames(scope, hintLimit = 2)
        assertEquals(2, tight.hints.size)
        assertEquals(1, tight.hints.toSet().intersect(setOf("Maren", "Corbin")).size)
        assertEquals(1, tight.hints.toSet().intersect(setOf("Thomas", "Eleanor")).size)
        assertEquals(result.allReadNames, tight.allReadNames)
    }
}
