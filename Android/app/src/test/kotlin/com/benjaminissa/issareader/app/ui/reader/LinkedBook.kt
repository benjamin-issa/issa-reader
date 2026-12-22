package com.benjaminissa.issareader.app.ui.reader

import com.benjaminissa.issareader.app.SilentAudio
import com.benjaminissa.issareader.app.TestEpub

/**
 * An invented book with every kind of link in it, for the suites about what a
 * tap on one does.
 *
 * Chapter one is narrated, and every paragraph of it ends in a note's number,
 * with nothing after it on the line. Chapter two has one link of each other
 * kind. Chapter three is somewhere to be sent. Then the notes, each beginning
 * with its number, which leads back, and an index, which is nearly all links.
 */
internal object LinkedBook {
    const val ONE = 0
    const val TWO = 1
    const val THREE = 2
    const val NOTES = 3
    const val INDEX = 4
    const val PARAGRAPHS = 24

    private const val EPUB = "xmlns:epub=\"http://www.idpf.org/2007/ops\""

    fun note(number: Int) = "The note for paragraph $number, which says a little more about the harbour."

    /** The note that mentions another, and the one that mentions a chapter. */
    const val TO_ANOTHER_NOTE = 7
    const val TO_A_CHAPTER = 9

    private val one = TestEpub.Chapter(
        "one", "The Harbour",
        (1..PARAGRAPHS).joinToString("") {
            "<p id=\"p$it\"><span id=\"s$it\">Paragraph $it of the harbour book, long enough to run to a line or two of the page.</span>" +
                "<a id=\"r$it\" href=\"notes.xhtml#n$it\">$it</a></p>"
        },
        narrated = (1..PARAGRAPHS).map { "s$it" },
    )

    private val two = TestEpub.Chapter(
        "two", "The Lighthouse",
        "<p>The keeper went to <a href=\"three.xhtml#t20\">the third chapter</a> for his lamp.</p>" +
            "<p>There is more on <a href=\"https://example.org/harbour?lamp=1\">a page of the web</a> about it.</p>" +
            "<p>Write to <a href=\"mailto:keeper@example.org\">the keeper</a> if the light is out.</p>" +
            "<p>He was asleep by ten.</p>" +
            "<p>Nothing comes of <a href=\"javascript:alert(1)\">a script</a>, nor of <a href=\"issareader:book\">the app's own address</a>.</p>" +
            "<p>One note is kept apart<a $EPUB epub:type=\"noteref\" href=\"apart.xhtml#x1\">*</a></p>",
    )

    private val three = TestEpub.Chapter(
        "three", "The Storm",
        (1..30).joinToString("") { "<p id=\"t$it\">Paragraph $it of the storm, long enough to run to a line or two of the page before it stops.</p>" },
    )

    private val notes = TestEpub.Chapter(
        "notes", "Notes",
        (1..PARAGRAPHS).joinToString("") {
            val more = when (it) {
                TO_ANOTHER_NOTE -> " So does <a $EPUB epub:type=\"noteref\" href=\"#n8\">8</a>."
                TO_A_CHAPTER -> " The end of it is in <a href=\"three.xhtml#t20\">the storm</a>."
                else -> ""
            }
            "<p id=\"n$it\"><a href=\"one.xhtml#r$it\">$it</a> ${note(it)}$more</p>"
        },
    )

    private val index = TestEpub.Chapter(
        "index", "Index",
        "<p>Lamp, " + (1..30).flatMap { listOf(it, it + 100) }
            .joinToString(", ") { "<a href=\"three.xhtml#t${it % 100}\">$it</a>" } + ".</p>",
    )

    fun data(): ByteArray = TestEpub.data(
        title = "The Harbour Book",
        chapters = listOf(one, two, three, notes, index),
        audio = SilentAudio.wav(PARAGRAPHS + 6),
        extras = listOf(
            "OEBPS/apart.xhtml" to (
                "<html xmlns=\"http://www.w3.org/1999/xhtml\" $EPUB><head><title>Apart</title></head><body>" +
                    "<aside id=\"x1\" epub:type=\"footnote\"><p>A note with no page of its own.</p></aside></body></html>"
                ).toByteArray(),
        ),
    )
}
