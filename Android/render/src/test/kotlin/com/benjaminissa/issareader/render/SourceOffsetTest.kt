package com.benjaminissa.issareader.render

import com.benjaminissa.issareader.core.IssaJson
import com.benjaminissa.issareader.core.model.ReadiumLocator
import com.benjaminissa.issareader.testing.Fixtures
import kotlinx.serialization.Serializable
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

/**
 * Where the app says a character is in a chapter's file, against where
 * Storyteller 3.0 says it is.
 *
 * The numbers in `Packages/IssaRender/Tests/Fixtures/parity-source` are the
 * server's: `Tools/scripts/make-source-offset-fixtures.mjs` writes them with its
 * counting rule and its XML library. `SourceOffsetTests` reads the same files on
 * the Apple side.
 */
class SourceOffsetTest {
    @Serializable
    data class Word(val at: Int, val word: String)

    @Serializable
    data class Chapter(
        val spineIndex: Int,
        val href: String,
        val length: Int,
        val places: Map<String, Int>,
        val words: List<Word>,
    )

    @Serializable
    data class Book(val epub: String, val chapters: List<Chapter>)

    private val folder = File(Fixtures.repoRoot, "Packages/IssaRender/Tests/Fixtures/parity-source")

    private fun parse(path: String, chapter: Chapter): StyledChapter {
        val pkg = openBook(path)
        val images = ArchiveImageSource(pkg.archive)
        return ChapterParser(style = ReaderStyle(), loadImage = { images.image(it) })
            .parse(pkg.archive.read(chapter.href), baseHref = chapter.href)
    }

    @Test
    fun `every fixture chapter agrees with the server on where its words are`() {
        val wrong = ArrayList<String>()
        var words = 0
        for (file in folder.listFiles().orEmpty().sorted()) {
            val book = IssaJson.decodeFromString(Book.serializer(), file.readText())
            for (chapter in book.chapters) {
                val drawn = parse(book.epub, chapter)
                val where = "${file.nameWithoutExtension} ${chapter.href}"
                if (drawn.text.isNotEmpty() && drawn.offsets.source(drawn.text.length)?.let { it <= chapter.length } != true) {
                    wrong += "$where: runs past the file's ${chapter.length}"
                }
                for ((at, word) in chapter.words) {
                    words += 1
                    val here = drawn.offsets.text(at)
                    if (here == null || !drawn.text.startsWith(word, here)) {
                        wrong += "$where: «$word» at $at drawn at $here, «${here?.let { drawn.text.drop(it).take(20) }}»"
                    } else if (drawn.offsets.source(here) != at) {
                        wrong += "$where: «$word» drawn at $here is at ${drawn.offsets.source(here)}, and the server says $at"
                    }
                }
                for ((id, at) in chapter.places) {
                    val range = drawn.fragmentRanges[id] ?: continue
                    if (range.length == 0) continue
                    if (drawn.offsets.source(range.location) != at) {
                        wrong += "$where #$id: ${drawn.offsets.source(range.location)}, and the server says $at"
                    }
                }
            }
        }
        assertTrue("only $words words were checked", words > 500)
        assertEquals("", wrong.take(20).joinToString("\n"))
    }

    private fun chapter(body: String): StyledChapter = ChapterParser(ReaderStyle()).parse(
        "<html xmlns=\"http://www.w3.org/1999/xhtml\"><head><title>T</title></head><body>$body</body></html>"
            .encodeToByteArray(),
        "ch.xhtml",
    )

    @Test
    fun `every drawn character goes to the file and comes back`() {
        val drawn = chapter(
            "\n  <h1 id=\"a\">One</h1>\n  <p>Two  <b> three</b><br/>four<img src=\"x\"/> &nbsp;five</p>\n" +
                "  <script>var x = 1</script>\n  <p/>\n  <pre>six\n  seven</pre>\n  <p>\uD83D\uDE00 eight</p>\n",
        )
        for (index in drawn.text.indices) {
            if (drawn.text[index] == '\n') continue
            val at = requireNotNull(drawn.offsets.source(index)) { "$index" }
            assertEquals("«${drawn.text.substring(index)}»", index, drawn.offsets.text(at))
        }
        val seven = drawn.text.indexOf("seven")
        assertEquals(seven, drawn.offsets.text(requireNotNull(drawn.offsets.source(seven))))
    }

    @Test
    fun `indentation goes to the next word, and a place past the end nowhere`() {
        val drawn = chapter("\n      <p>One</p>\n      <p>Two</p>\n")
        assertEquals("One\nTwo", drawn.text)
        assertEquals(0, drawn.offsets.text(0))
        assertEquals(0, drawn.offsets.text(7))
        assertEquals(7, drawn.offsets.source(0))
        // Between the two, in the file's indentation.
        assertEquals(4, drawn.offsets.text(13))
        assertEquals(17, drawn.offsets.source(4))
        assertNull(drawn.offsets.text(999))
        assertNull(drawn.offsets.text(-1))
        assertNull(TextOffsetMap.none.text(0))
        assertNull(TextOffsetMap.none.source(0))
    }

    /** A place Storyteller worked out lands on its own word, and this app's own where it always did. */
    @Test
    fun `a place from the server and a place from here are told apart`() {
        val drawn = chapter((1..40).joinToString("") { "\n        <p>Paragraph $it says what it has to say.</p>" })
        val wanted = drawn.text.indexOf("Paragraph 31 ")
        val inFile = requireNotNull(drawn.offsets.source(wanted))
        assertTrue("the two counts are the same, so this proves nothing", inFile > wanted + 200)

        fun land(json: String) = LocatorAnchoring.characterOffset(
            IssaJson.decodeFromString(ReadiumLocator.serializer(), json), drawn.text, drawn.fragmentRanges, drawn.offsets,
        )
        val from3 = """{"href":"ch.xhtml","type":"application/xhtml+xml","locations":""" +
            """{"progression":0.1,"charOffset":$inFile,"cssSelector":":nth-child(2)"}}"""
        assertEquals(wanted, land(from3))
        // 1.14.0's own, which said where it was on the page under that name.
        val ours = """{"href":"ch.xhtml","type":"application/xhtml+xml","locations":{"progression":0.1,"charOffset":$wanted},""" +
            """"text":{"highlight":"gone"}}"""
        assertEquals(wanted, land(ours))
        val now = """{"href":"ch.xhtml","type":"application/xhtml+xml","locations":""" +
            """{"progression":0.1,"charOffset":$inFile,"textOffset":$wanted},"text":{"highlight":"gone"}}"""
        assertEquals(wanted, land(now))
    }
}
