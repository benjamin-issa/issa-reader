package com.benjaminissa.issareader.epub

import com.benjaminissa.issareader.testing.Fixtures
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * Which links are notes, and what of the book is shown for one. Ported from
 * `NoteFinderTests.swift`, case for case.
 */
class NoteFinderTest {
    private fun links(href: String, book: EpubPackage): List<EpubXmlNode> =
        ChapterMarkup.links(EpubXml.parse(book.archive.read(href), substitutingHtmlEntities = true))

    /** The note a link in the fixture leads to, found by the link's own href. */
    private fun note(href: String, document: String, book: EpubPackage = openNotes()): BookNote? {
        val ordinal = links(document, book).indexOfFirst { it["href"] == href }
        assertTrue("no link to $href", ordinal >= 0)
        return NoteFinder.note(ordinal, document, book)
    }

    /** What a note says, with a `|` between its elements. */
    private fun words(note: BookNote?): String? = note?.elements?.joinToString(" | ") { element ->
        element.allText.swiftSplit { it.isSwiftWhitespace() }.joinToString(" ")
    }

    private fun document(name: String, body: String) = NoteFinder.Document(
        name, EpubXml.parse(utf8("<html><body>$body</body></html>"), substitutingHtmlEntities = true),
    )

    /** Follows a link in a body written here. Other files are given as `name to body`. */
    private fun follow(body: String, link: Int = 0, others: Map<String, String> = emptyMap()): BookNote? {
        val source = document("ch.xhtml", body)
        val search = NoteFinder.Search.of(source.links[link], source) { name -> others[name]?.let { document(name, it) } }
        return search?.note(BookLink.Place(0, null))
    }

    // The rule

    @Test
    fun `a note's number, in every dress it is printed in`() {
        for ((label, marker) in listOf(
            "1" to "1", "42" to "42", "1234" to "1234", "[3]" to "3", "(3)" to "3", "[ 3 ]" to "3",
            "327." to "327", "[3]." to "3", "3)" to "3", " 7 " to "7", "\u00B9\u00B2" to "12",
            "iv" to "iv", "XIV" to "XIV", "[xii]" to "xii", "mdcclxxvi" to "mdcclxxvi",
            "a" to "a", "B" to "B", "*" to "*", "**" to "**", "\u2020" to "\u2020",
            "\u2021" to "\u2021", "\u00A7" to "\u00A7", "[*]" to "*",
        )) {
            assertEquals(label, marker, NoteFinder.marker(label))
        }
    }

    @Test
    fun `words, pages and dates are not a note's number`() {
        for (label in listOf(
            "", " ", "12345", "note 3", "page 3", "ab", "iiii", "vx", "here", "3a", "1, 2", "*\u2020", "****",
            "[]", "()", "[3", "\u21A9", "1.2", "-", "Chapter",
        )) {
            assertNull(label, NoteFinder.marker(label))
        }
    }

    @Test
    fun `a way back the publisher marked is a jump, whatever it leads to`() {
        assertNull(
            follow(
                """<aside epub:type="footnote" xmlns:epub="e" id="r"><p>Text</p></aside><p>x <a role="doc-backlink" href="#r">1</a></p>""",
            ),
        )
    }

    @Test
    fun `a reference the publisher marked is a note, whatever it is printed as`() {
        for (mark in listOf("epub:type=\"noteref\"", "role=\"doc-noteref\"", "epub:type=\"other noteref\"")) {
            val note = follow(
                """<p xmlns:epub="e">The <a $mark href="#n">quay</a> at noon.</p><h2>Notes</h2><p id="n">A stone one.</p>""",
            )
            assertEquals(mark, "A stone one.", words(note))
            assertNull(note?.marker)
        }
    }

    @Test
    fun `a link into something the publisher marked as a note is one`() {
        for (mark in listOf(
            "epub:type=\"footnote\"", "epub:type=\"endnote\"", "epub:type=\"rearnote\"", "epub:type=\"note\"",
            "role=\"doc-footnote\"", "role=\"doc-endnote\"",
        )) {
            val note = follow(
                """
                    <p xmlns:epub="e">The quay<a href="#n">9</a></p>
                    <div xmlns:epub="e" $mark><p>9. <span id="n">A stone</span> one.</p> <p>Long gone.</p></div>
                """,
            )
            assertEquals(mark, "A stone one. Long gone.", words(note))
            assertEquals("9", note?.marker)
            assertEquals(false, note?.isCut)
        }
    }

    @Test
    fun `the list that holds the notes is not a note`() {
        assertNull(
            follow(
                """
                    <p>The quay<a href="#all">9</a></p>
                    <section xmlns:epub="e" epub:type="endnotes" id="all"><p>One.</p><p>Two.</p></section>
                """,
            ),
        )
    }

    @Test
    fun `without the publisher's word, a number that is led back to is a note`() {
        val note = follow(
            """<p>The quay<a id="r" href="#n">[9]</a> at noon.</p><p id="n"><a href="#r">[9]</a> A stone one.</p>""",
        )
        assertEquals("A stone one.", words(note))
        assertEquals("9", note?.marker)
    }

    /** Each of these is one thing short of the case above. */
    @Test
    fun `a number that is one thing short of a note is a jump`() {
        for (body in listOf(
            // Nothing leads back.
            """<p>The quay<a id="r" href="#n">9</a></p><p id="n">9 A stone one.</p>""",
            // It leads back to somewhere else.
            """<p>The quay<a id="r" href="#n">9</a></p><p id="q">Another.</p><p id="n"><a href="#q">9</a> A stone one.</p>""",
            // It is a word.
            """<p>The <a id="r" href="#n">quay</a></p><p id="n"><a href="#r">9</a> A stone one.</p>""",
            // It opens its paragraph, as a note's own number does.
            """<p><a id="r" href="#n">9</a> The quay.</p><p id="n">Built in stone.<a href="#r">9</a></p>""",
            // It leads to a heading, or to a whole section, that leads back.
            """<p>See part <a id="r" href="#n">9</a></p><h2 id="n"><a href="#r">Part 9</a></h2>""",
            """<p>See part <a id="r" href="#n">9</a></p><section id="n"><p><a href="#r">Back</a></p></section>""",
            // It leads to the paragraph it is in.
            """<p id="n">The quay <a id="r" href="#n">9</a></p>""",
            // It leads nowhere, or to a file and not a place in it.
            """<p>The quay<a href="#gone">9</a></p>""",
            """<p>The quay<a href="ch.xhtml">9</a></p>""",
            """<p>The quay<a href="https://example.org/#n">9</a></p><p id="n">x</p>""",
        )) {
            assertNull(body, follow(body))
        }
    }

    // Real books

    /**
     * Counted by hand from the book's own markup: 119 notes, each with its
     * reference and its way back, and 43 numbers in the index and the text that
     * lead to a page.
     */
    @Test
    fun `Franklin's Autobiography, every note, no way back, no page number`() {
        val book = EpubPackage.open(Fixtures.ask("franklin.epub"))
        // Each file read once, not once for each of its links.
        val documents = book.spine.map { it.href }.distinct().associateWith {
            NoteFinder.Document(it, EpubXml.parse(book.archive.read(it), substitutingHtmlEntities = true))
        }
        var notes = 0
        var waysBack = 0
        var others = 0
        for ((href, document) in documents) {
            for ((ordinal, link) in document.links.withIndex()) {
                if (NoteFinder.marker(link.allText) == null) continue
                val note = NoteFinder.note(ordinal, href, book) { documents[it] }
                val target = link["href"].orEmpty()
                if ("#Footnote_" in target) {
                    notes += 1
                    assertNotNull("$target is a note and was not found to be", note)
                    // Its own number and its way back are gone, and there is
                    // something left.
                    val words = words(note).orEmpty()
                    assertTrue("$target: ${words.take(20)}", words.isNotEmpty() && !words.startsWith("["))
                } else if ("#FNanchor_" in target) {
                    waysBack += 1
                    assertNull("$target is the way back", note)
                } else {
                    others += 1
                    assertNull("$target is a page", note)
                }
            }
        }
        assertEquals(119, notes)
        assertEquals(119, waysBack)
        assertEquals(43, others)
    }

    @Test
    fun `books with no notes have none`() {
        for (name in listOf("alice", "time-machine")) {
            val book = openFixture(name)
            var followed = 0
            for (href in book.spine.map { it.href }.distinct()) {
                for (ordinal in links(href, book).indices) {
                    followed += 1
                    assertNull("$name $href $ordinal", NoteFinder.note(ordinal, href, book))
                }
            }
            assertTrue(followed > 10)
        }
    }

    // What is shown

    @Test
    fun `a marked note loses its number and keeps its italics`() {
        val note = note("#n1", "OEBPS/ch1.xhtml")!!
        assertEquals("1", note.marker)
        assertEquals("Forty by her own count. The board counted thirty-eight.", words(note))
        assertEquals("board", note.elements.first().firstDescendant("i")?.allText)
        assertEquals(BookLink.Place(0, "n1"), note.place)
        assertEquals("OEBPS/ch1.xhtml", note.href)
        assertFalse(note.isCut)
    }

    @Test
    fun `a note of several paragraphs is shown whole, with its picture`() {
        val note = note("#n2", "OEBPS/ch1.xhtml")!!
        val words = words(note)!!
        assertTrue(words, words.startsWith("The board met on the first Tuesday"))
        assertTrue(words, words.endsWith("Nobody else would sit in it."))
        assertEquals("images/plan.png", note.elements.first().firstDescendant("img")?.get("src"))
        assertFalse(note.isCut)
    }

    @Test
    fun `an endnote in the next file is that one and not the list it is in`() {
        val note = note("notes.xhtml#en1", "OEBPS/ch1.xhtml")!!
        assertEquals("The inspector's report calls it \"a decorative border\".", words(note))
        assertEquals(BookLink.Place(2, "en1"), note.place)
        assertEquals("OEBPS/notes.xhtml", note.href)
    }

    @Test
    fun `an unmarked note is found in the same file, the next one, and at the end of a line`() {
        val book = openNotes()
        assertEquals(
            "Forty-one feet and a hand, by the builder's own stick.",
            words(note("ch2.xhtml#Footnote_1", "OEBPS/ch2.xhtml", book)),
        )
        assertEquals(
            "Foul was anything the ferryman's knee said it was.",
            words(note("notes.xhtml#Footnote_2", "OEBPS/ch2.xhtml", book)),
        )
        val last = note("notes.xhtml#Footnote_3", "OEBPS/ch2.xhtml", book)
        assertEquals("At eleven minutes past four, in December.", words(last))
        assertEquals("*", last?.marker)
    }

    @Test
    fun `two passages that point at each other are not a note, nor is a chapter's number`() {
        val book = openNotes()
        for (href in listOf("#rule", "#rule-from", "notes.xhtml#h3")) {
            assertNull(href, note(href, "OEBPS/ch2.xhtml", book))
        }
        assertNull(note("ch2.xhtml#to-3", "OEBPS/notes.xhtml", book))
    }

    @Test
    fun `a note in a file with no page can be read, and has no page to go to`() {
        val note = note("loose.xhtml#x1", "OEBPS/ch2.xhtml")!!
        assertEquals("They were found in the bucket.", words(note))
        assertEquals(BookLink.OffSpine("OEBPS/loose.xhtml", "x1"), note.place)
    }

    /** The danger of the rule: two scenes that refer to each other by number. */
    @Test
    fun `a note known only by its number never shows more than its own paragraph`() {
        val note = follow(
            """
                <p class="a">As told before<a id="r" href="#n">2</a>.</p>
                <div id="n"><p><a href="#r">2</a> The boat was late.</p><p>And the captain was dead.</p></div>
            """,
        )!!
        assertEquals("The boat was late.", words(note))
        assertTrue("there is more, and the panel has to be able to say so", note.isCut)
    }

    @Test
    fun `an item's second paragraph belongs to a marked reference's note, and the next item does not`() {
        val note = follow(
            """
                <p>One<a role="doc-noteref" href="#n">1</a></p>
                <ol><li><p id="n">First.</p> <p>Second.</p></li><li><p id="m">Other.</p></li></ol>
                <p>Two<a role="doc-noteref" href="#m">2</a></p>
            """,
        )
        assertEquals("First. Second.", words(note))
    }

    @Test
    fun `a note set as plain paragraphs runs to the next one`() {
        val others = mapOf(
            "n.xhtml" to """
                <p class="n"><a id="n1"/>1. First.</p><p class="n">More of it.</p><blockquote>Quoted.</blockquote>
                <p class="n"><a id="n2"/>2. Second.</p><p class="end">The End.</p>
            """,
        )
        val body = """
            <p>One<a role="doc-noteref" href="n.xhtml#n1">1</a>
            and two<a role="doc-noteref" href="n.xhtml#n2">2</a></p>
        """
        assertEquals("First. | More of it. | Quoted.", words(follow(body, others = others)))
        assertEquals("Second.", words(follow(body, link = 1, others = others)))
    }

    // Where a note begins and ends

    /**
     * Files of notes with their ids on empty anchors between the paragraphs, and
     * the chapter's own box with the same notes at the end of it.
     */
    private class Layout(val name: String, val isInChapter: Boolean = false, val notes: (String) -> String)

    private val idsBetween = listOf(
        Layout("under a heading") { """<div class="notes"><h2>Notes</h2>$it</div>""" },
        Layout("first in their box") { """<div class="notes">$it</div>""" },
        Layout("in no box") { "<h2>Notes</h2>$it" },
        Layout("in a section") { "<section>$it</section>" },
        Layout("in the chapter's box", isInChapter = true) { it },
    )

    private val marks = listOf("", "role=\"doc-noteref\"")

    @Test
    fun `an id printed between two paragraphs names the one after it`() {
        val said = listOf("One.", "Two.", "A penny.")
        for (mark in marks) {
            for (layout in idsBetween) {
                val file = if (layout.isInChapter) "ch.xhtml" else "notes.xhtml"
                val story = (1..3).joinToString("") {
                    """<p class="s">Said<a $mark id="r$it" href="$file#n$it">[$it]</a>.</p>"""
                }
                fun follow(index: Int, written: List<String>, separator: String): String? {
                    val notes = layout.notes(
                        written.withIndex().joinToString("\n") { (place, note) ->
                            separator.replace("#", "${place + 1}") + note
                        },
                    )
                    val inChapter = if (layout.isInChapter) notes else ""
                    val body = """<div class="chapter"><h1>The Quay</h1>$story$inChapter</div>"""
                    return words(follow(body, link = index, others = mapOf("notes.xhtml" to notes)))
                }
                val linked = said.withIndex().map { (index, words) ->
                    """<p><a href="ch.xhtml#r${index + 1}">[${index + 1}]</a> $words</p>"""
                }
                // With no way back in them, only the publisher's word makes them notes.
                val plain = said.withIndex().map { (index, words) -> "<p>${index + 1}. $words</p>" }
                for ((index, words) in said.withIndex()) {
                    val name = "$mark ${layout.name}, $index"
                    assertEquals(name, words, follow(index, linked, """<a id="n#"/>"""))
                    // The anchor in a paragraph by itself is the same thing.
                    assertEquals(name, words, follow(index, linked, """<p><a id="n#"/></p>"""))
                    assertEquals(name, words.takeIf { mark.isNotEmpty() }, follow(index, plain, """<a id="n#"/>"""))
                }
            }
        }
    }

    @Test
    fun `an id with nothing after it, or with words before the next paragraph, is a jump`() {
        for (notes in listOf(
            """<div><p>1. One.</p><a id="n"/></div>""",
            """<div><p>1. One.</p><a id="n"/>Loose. <p>2. Two.</p></div>""",
        )) {
            val body = """<p>Said<a role="doc-noteref" href="n.xhtml#n">2</a>.</p>"""
            assertNull(notes, follow(body, others = mapOf("n.xhtml" to notes)))
        }
    }

    @Test
    fun `an anchor that opens the box round one note still shows all of it`() {
        for (box in listOf("div", "li", "aside")) {
            val note = follow(
                """<p>Said<a role="doc-noteref" id="r" href="n.xhtml#n2">2</a>.</p>""",
                others = mapOf(
                    "n.xhtml" to """
                        <h2>Notes</h2><$box><a id="n1"/><p>1. One.</p></$box>
                        <$box><a id="n2"/><p>2. Two.</p><p>More. <a href="ch.xhtml#r">back</a></p></$box>
                        <$box><a id="n3"/><p>3. Three.</p></$box>
                    """,
                ),
            )
            assertEquals(box, "Two.More.", words(note))
        }
    }

    /**
     * Shown from its start, the paragraph would be the first note, and cut
     * before the one that was tapped.
     */
    @Test
    fun `one paragraph that holds many notes is none of them`() {
        for (mark in marks) {
            for (written in listOf(
                """<a id="n#" href="ch.xhtml~r#">#</a> Note #.<br/>""",
                """<a id="n#"/><a href="ch.xhtml~r#">[#]</a> Note #.<br/>""",
                """<span id="n#">#. Note #. <a href="ch.xhtml~r#">#</a></span><br/>""",
                """#. Note #. <a id="n#" href="ch.xhtml~r#">back</a><br/>""",
                """<a id="n#"/>#. Note #.<br/>""",
                // One after another on the same line.
                """<a id="n#" href="ch.xhtml~r#">#</a> Note #.""",
                """<a id="n#"/><a href="ch.xhtml~r#">[#]</a> Note #.""",
            )) {
                val story = (1..5).map { """<p>Said<a $mark id="r$it" href="n.xhtml#n$it">$it</a>.</p>""" }
                val notes = (1..5).joinToString("\n") { written.replace("#", "$it").replace("~", "#") }
                for (body in listOf(story, listOf(story[0]), listOf(story[2]), listOf(story[4]))) {
                    // Whether or not this chapter refers to the others.
                    for (link in body.indices) {
                        val others = mapOf("n.xhtml" to "<h2>Notes</h2><p>$notes</p>")
                        assertNull("$written $link", follow(body.joinToString(""), link, others))
                    }
                }
            }
        }
    }

    @Test
    fun `a note of two lines, or named by the way back it ends with, is still one note`() {
        for ((written, shown) in listOf(
            """1. Text of it. <a id="n" href="ch.xhtml#r">back</a>""" to "Text of it.",
            """<a id="n"/><a href="ch.xhtml#r">1</a> He wrote:<br/>two lines,<br/>1. and a list.""" to
                "He wrote:two lines,1. and a list.",
            """<a href="ch.xhtml#r">1</a> He wrote:<br/>two lines. <a id="n" href="ch.xhtml#r">back</a>""" to
                "He wrote:two lines.",
            """<a id="n"/><a href="ch.xhtml#r">1</a> See <a href="#m">2</a> and page <a href="ch9.xhtml#p">30</a>.""" to
                "See 2 and page 30.",
        )) {
            val note = follow(
                """<p>Said<a role="doc-noteref" id="r" href="n.xhtml#n">1</a>.</p>""",
                others = mapOf("n.xhtml" to """<h2>Notes</h2><p class="n">$written</p><p id="m">2. Other.</p>"""),
            )
            assertEquals(written, shown, words(note))
        }
    }

    /**
     * A file of notes for the whole book, tapped in a chapter that refers to one
     * of them. The ones after it are to chapters not yet read.
     */
    @Test
    fun `a chapter's last note does not run on into the next chapter's`() {
        for (number in listOf("#. ", "[#] ", "(#) ", "#) ", "#: ", "#\u00A0", "<sup>#</sup> ", "<b>#</b>. ")) {
            fun note(index: Int, words: String) =
                """<p class="n" id="n$index">${number.replace("#", "$index")}$words</p>"""
            val notes = note(11, "Eleven.") + note(12, "Twelve.") + """<p class="n">More of twelve.</p>""" +
                note(13, "Thirteen.") + note(14, "Fourteen.")
            fun body(id: String) = """<p>Said<a role="doc-noteref" href="n.xhtml#$id">12</a>.</p>"""
            for ((index, words) in listOf(11 to "Eleven.", 12 to "Twelve. | More of twelve.", 14 to "Fourteen.")) {
                for (file in listOf(notes, """<h2>Notes</h2><div class="notes">$notes</div>""")) {
                    val said = body("n$index").replace(">12<", ">$index<")
                    assertEquals("$number $index", words, words(follow(said, others = mapOf("n.xhtml" to file))))
                }
            }
            // The first in the box, where the box opens with it.
            val box = "<h2>Notes</h2><div>${note(12, "Twelve.")}${note(13, "Thirteen.")}</div>"
            assertEquals(number, "Twelve.", words(follow(body("n12"), others = mapOf("n.xhtml" to box))))
            // The list of them is not a note, though this chapter refers to none.
            val list = """<section id="all">$notes</section>"""
            assertNull(number, follow(body("all"), others = mapOf("n.xhtml" to list)))
        }
    }

    @Test
    fun `a note's own paragraph may open with a number, when nothing names it`() {
        val note = follow(
            """<p>Said<a role="doc-noteref" href="n.xhtml#n4">4</a>.</p>""",
            others = mapOf(
                "n.xhtml" to """
                    <p class="n" id="n4">4. The rules:</p><p class="n">1. Pay.</p><p class="n" id="x">2 May was a Tuesday.</p>
                    <p class="n" id="n5">5. Other.</p>
                """,
            ),
        )
        assertEquals("The rules: | 1. Pay. | 2 May was a Tuesday.", words(note))
    }

    @Test
    fun `a place an older book gave a name and no id is found, and an id of the same name first`() {
        val body = """
            <p>The quay<a href="#_ftn1" name="_ftnref1">[1]</a> at noon<a href="#_ftn2" name="_ftnref2">[2]</a>.</p>
            <p><a href="#_ftnref1" name="_ftn1">[1]</a> A stone one.</p>
            <p><a href="#_ftnref2" name="_ftn2">[2]</a> By the clock.</p>
        """
        assertEquals("A stone one.", words(follow(body)))
        assertEquals("By the clock.", words(follow(body, link = 1)))
        for (link in 2..3) assertNull("the way back is a jump", follow(body, link))

        val both = """
            <p>Said<a role="doc-noteref" href="#n">1</a>.</p><h2>Notes</h2>
            <p><a name="n"/>Named.</p><h2>More</h2><p id="n">Known by its id.</p>
        """
        assertEquals("Known by its id.", words(follow(both)))
    }

    // A file with no page

    /** There is nowhere to jump to, so whatever is marked has to open. */
    @Test
    fun `a link to a table in a loose file shows the table, and one to a picture is not a link`() {
        val book = openNotes(
            mapOf(
                "OEBPS/ch1.xhtml" to """
                    <html><body><p><a href="tables.xhtml#t1">Table 1</a> <a href="tables.xhtml#t2">Table 2</a>
                    <a href="tables.xhtml#t3">Table 3</a> <a href="tables.xhtml#t4">4</a> <a href="images/plan.png#x">the plan</a>
                    <a role="doc-backlink" href="tables.xhtml#t1">back</a></p></body></html>
                """,
                "OEBPS/tables.xhtml" to """
                    <html><body><table id="t1"><tr><td>Lamps</td><td>40</td></tr></table>
                    <h2 id="t2">Table 2</h2><table><tr id="a"><td>1.</td><td>Wicks</td></tr><tr id="b"><td>2.</td><td>Oil</td></tr></table>
                    <h2>Another</h2>
                    <a id="t3"/><table><tr id="c"><td>1.</td><td>Boats</td></tr><tr id="d"><td>2.</td><td>Oars</td></tr></table>
                    <p id="t4">${"lamp ".repeat(1_100)}</p></body></html>
                """,
            ),
        )
        fun shown(href: String) = note(href, "OEBPS/ch1.xhtml", book)
        assertEquals("Lamps40", words(shown("tables.xhtml#t1")))
        assertEquals("Table 2 | 1.Wicks2.Oil", words(shown("tables.xhtml#t2")))
        val last = shown("tables.xhtml#t3")!!
        assertEquals("1.Boats2.Oars", words(last))
        assertEquals(BookLink.OffSpine("OEBPS/tables.xhtml", "t3"), last.place)
        assertFalse(last.isCut)
        assertEquals(true, shown("tables.xhtml#t4")?.isCut)

        assertNull(book.link("images/plan.png#x", "OEBPS/ch1.xhtml"))
        assertNull(book.link("book.css#x", "OEBPS/ch1.xhtml"))
        assertNull(shown("images/plan.png#x"))
        // The way back the publisher marked is the one thing still not shown.
        assertNull(NoteFinder.note(5, "OEBPS/ch1.xhtml", book))
    }

    @Test
    fun `a note set as a term and its meaning shows the meaning`() {
        val note = follow(
            """
                <p>One<a role="doc-noteref" href="#n">1</a> two<a role="doc-noteref" href="#m">2</a></p>
                <dl><dt id="n">1</dt><dd>First.</dd><dt id="m">2</dt><dd>Second.</dd></dl>
            """,
        )
        assertEquals("First.", words(note))
    }

    @Test
    fun `a number that opens a note is taken off only when it is the note's number`() {
        for ((written, shown) in listOf(
            "<sup>1</sup> Quayside." to "Quayside.", "[1] Quayside." to "Quayside.", "1. Quayside." to "Quayside.",
            "1\u00A0Quayside." to "Quayside.", "<b>1</b>. Quayside." to "Quayside.", "(1) Quayside." to "Quayside.",
            "1 May 1790." to "1 May 1790.", "1.5 miles." to "1.5 miles.", "12 men." to "12 men.",
            "Quayside 1." to "Quayside 1.",
        )) {
            val note = follow("""<p>One<a role="doc-noteref" href="#n">1</a></p><h2>Notes</h2><p id="n">$written</p>""")
            assertEquals(written, shown, words(note))
        }
    }

    @Test
    fun `every way back is taken off, and a link in the middle is kept`() {
        val note = follow(
            """
                <p id="p">One<a role="doc-noteref" id="r" href="#n">1</a></p><h2>Notes</h2>
                <p id="n"><a href="#r">1</a>. See <a href="#m">note 2</a>, and wait. [<a href="#r">back</a>] <a href="#p">↩</a></p>
                <p id="m">2. Other.</p>
            """,
        )!!
        assertEquals("See note 2, and wait.", words(note))
        // The kept link can still be followed from the file it was written in.
        assertEquals(listOf(2), note.elements.flatMap { ChapterMarkup.links(it) }.map { it.linkOrdinal })
    }

    @Test
    fun `a note that says nothing is a jump`() {
        assertNull(
            follow(
                """<p>One<a role="doc-noteref" id="r" href="#n">1</a></p><h2>Notes</h2><p id="n"><a href="#r">1</a>.</p>""",
            ),
        )
    }

    @Test
    fun `a very long note is cut between two words, and says so`() {
        fun note(words: Int): BookNote = follow(
            """
                <p>One<a role="doc-noteref" href="#n">1</a></p>
                <aside xmlns:epub="e" epub:type="footnote" id="n"><p>${"lamp ".repeat(words)}</p><p>The end.</p></aside>
            """,
        )!!
        val short = note(500)
        assertFalse(short.isCut)
        assertTrue(words(short)!!.endsWith("The end."))

        val long = note(1_100)
        assertTrue(long.isCut)
        val words = words(long)!!
        assertTrue("${words.length}", words.length in NoteFinder.CHARACTER_LIMIT - 9..NoteFinder.CHARACTER_LIMIT + 1)
        assertTrue(words.endsWith("lamp\u2026"))
    }

    @Test
    fun `the book is as it was after a note is lifted out of it`() {
        val document = document(
            "a",
            """<p>One<a role="doc-noteref" id="r" href="#n">1</a></p> <p id="n"><a href="#r">1</a> Quayside.</p>""",
        )
        val before = document.root.allText
        val search = NoteFinder.Search.of(document.links[0], document) { null }
        assertEquals("Quayside.", words(search?.note(BookLink.Place(0, null))))
        assertEquals(before, document.root.allText)
        assertTrue(document.links.size == 2 && document.links.all { it.linkOrdinal == null })
    }

    @Test
    fun `a link that is not there is nothing`() {
        val book = openNotes()
        assertNull(NoteFinder.note(999, "OEBPS/ch1.xhtml", book))
        assertNull(NoteFinder.note(-1, "OEBPS/ch1.xhtml", book))
        assertNull(NoteFinder.note(0, "OEBPS/none.xhtml", book))
    }
}
