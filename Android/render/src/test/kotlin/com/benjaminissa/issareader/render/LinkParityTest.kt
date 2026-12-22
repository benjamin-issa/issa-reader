package com.benjaminissa.issareader.render

import com.benjaminissa.issareader.core.IssaJson
import com.benjaminissa.issareader.epub.BookLink
import com.benjaminissa.issareader.epub.EpubPackage
import com.benjaminissa.issareader.epub.EpubStyleSheet
import com.benjaminissa.issareader.epub.NoteFinder
import com.benjaminissa.issareader.epub.link
import com.benjaminissa.issareader.testing.Fixtures
import kotlinx.serialization.Serializable
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test
import java.io.File

/**
 * The Android half of the links' parity: the same links in every fixture book,
 * over the same characters, leading to the same places and showing the same
 * notes, and the same marks raised.
 *
 * `LinkGoldenTests` in `ParityGoldenTests.swift` writes
 * `Packages/IssaRender/Tests/Fixtures/parity-links/<package>-<book>.json`. In
 * files of their own, because the ones [ParserParityTest] reads say what the
 * text is, and links are not text.
 *
 * A book with links and no golden fails here, rather than being passed over.
 */
class LinkParityTest {
    @Serializable
    data class Note(val marker: String? = null, val text: String, val isCut: Boolean)

    @Serializable
    data class Link(
        val ordinal: Int,
        val href: String,
        val range: List<Int>,
        val isMarkedNote: Boolean,
        val to: String,
        val note: Note? = null,
    )

    @Serializable
    data class Chapter(
        val spineIndex: Int,
        val href: String,
        val links: List<Link> = emptyList(),
        val raised: List<List<Int>> = emptyList(),
        val lowered: List<List<Int>> = emptyList(),
    )

    @Serializable
    data class Book(val epub: String, val chapters: List<Chapter> = emptyList())

    private val goldenDirectory get() = File(Fixtures.repoRoot, "Packages/IssaRender/Tests/Fixtures/parity-links")

    private fun describe(link: BookLink?): String = when (link) {
        is BookLink.Web -> "web ${link.url}"
        is BookLink.Mail -> "mail ${link.address}"
        is BookLink.Place -> "place ${link.spineIndex} ${link.fragment.orEmpty()}"
        is BookLink.OffSpine -> "offSpine ${link.href} ${link.fragment}"
        null -> "refused"
    }

    private fun render(path: String): Book? {
        val book = runCatching { EpubPackage.open(File(Fixtures.repoRoot, path)) }.getOrNull() ?: return null
        val images = ArchiveImageSource(book.archive)
        val parser = ChapterParser(
            ReaderStyle(),
            loadImage = { images.image(it) },
            loadStyleSheet = { href ->
                runCatching { EpubStyleSheet().adding(book.archive.read(href).decodeToString()) }.getOrNull()
            },
            // Every link marked, so that the ones that lead nowhere are here too.
            isLiveLink = { true },
        )
        val chapters = book.spine.mapIndexedNotNull { index, item ->
            val parsed = runCatching { parser.parse(book.archive.read(item.href), item.href) }.getOrNull()
                ?: return@mapIndexedNotNull null
            val links = parsed.links.map { link ->
                Link(
                    ordinal = link.ordinal,
                    href = link.href,
                    range = listOf(link.range.location, link.range.length),
                    isMarkedNote = link.isMarkedNote,
                    to = describe(book.link(link.href, base = item.href)),
                    note = NoteFinder.note(link.ordinal, item.href, book)?.let { note ->
                        Note(note.marker, parser.parse(note.elements, note.document, note.href).text, note.isCut)
                    },
                )
            }
            Chapter(index, item.href, links, marks(parsed, isRaised = true), marks(parsed, isRaised = false))
        }.filter { it.links.isNotEmpty() || it.raised.isNotEmpty() || it.lowered.isNotEmpty() }
        return if (chapters.isEmpty()) null else Book(path, chapters)
    }

    /** One entry to a mark, though an italic letter in it is a run of its own. */
    private fun marks(chapter: StyledChapter, isRaised: Boolean): List<List<Int>> {
        val found = ArrayList<List<Int>>()
        for (run in chapter.runs) {
            if (run.style.script?.isRaised != isRaised) continue
            val last = found.lastOrNull()
            if (last != null && last[0] + last[1] == run.start) {
                found[found.size - 1] = listOf(last[0], last[1] + run.length)
            } else {
                found.add(listOf(run.start, run.length))
            }
        }
        return found
    }

    @Test
    fun `every fixture book's links lead where the Swift client says they do`() {
        val mismatches = ArrayList<String>()
        var checked = 0
        for ((key, path) in ParserParityTest.books()) {
            val file = File(goldenDirectory, "$key.json")
            val fresh = render(path)
            if (fresh == null) {
                if (file.exists()) mismatches += "$key: has links on the Mac and none here"
                continue
            }
            if (!file.isFile) {
                mismatches += "$key: has links and no golden; write it on a Mac with " +
                    "ISSA_WRITE_PARITY_GOLDENS=1 swift test --filter LinkGoldenTests"
                continue
            }
            checked += 1
            val golden = IssaJson.decodeFromString(Book.serializer(), file.readText())
            if (golden.chapters.map { it.href } != fresh.chapters.map { it.href }) {
                mismatches += "$key: links in ${fresh.chapters.map { it.href }}, golden ${golden.chapters.map { it.href }}"
                continue
            }
            for ((old, new) in golden.chapters.zip(fresh.chapters)) {
                val where = "$key spine ${old.spineIndex}"
                if (old.links.size != new.links.size) {
                    mismatches += "$where: ${new.links.size} links, golden ${old.links.size}"
                }
                old.links.zip(new.links).firstOrNull { (a, b) -> a != b }
                    ?.let { (a, b) -> mismatches += "$where:\n  golden $a\n  here   $b" }
                if (old.raised != new.raised) mismatches += "$where: raised ${new.raised.take(5)}, golden ${old.raised.take(5)}"
                if (old.lowered != new.lowered) mismatches += "$where: lowered ${new.lowered.take(5)}, golden ${old.lowered.take(5)}"
            }
        }
        if (mismatches.isNotEmpty()) fail(mismatches.joinToString("\n"))
        assertTrue(checked > 2)
    }

    /** The other way round. A golden whose book has gone would stop being checked without a word. */
    @Test
    fun `every links golden still has its book`() {
        val books = ParserParityTest.books().map { it.first }.toSet()
        val alone = goldenDirectory.listFiles { file -> file.extension == "json" }.orEmpty()
            .map { it.nameWithoutExtension }.filter { it !in books }
        assertEquals("no such book; make-notes-epub.py writes the notes one", emptyList<String>(), alone)
    }
}
