package com.benjaminissa.issareader.core.opds

import com.benjaminissa.issareader.core.model.HtmlEntities
import java.text.BreakIterator

/**
 * Text from a catalog, made safe to draw.
 *
 * A feed's title, author and summary are whatever its server wrote: plain
 * text, escaped HTML, a megabyte of either. Both parsers put every string
 * through here, so nothing a list draws is markup and nothing is longer than
 * a list can hold.
 */
object OpdsText {
    /** The longest summary kept, in characters. */
    const val SUMMARY_LIMIT = 4000

    /** The longest title, name or identifier kept. */
    const val LINE_LIMIT = 500

    /** One line: no markup, no line breaks, cut to [limit]. */
    fun line(raw: String, limit: Int = LINE_LIMIT): String {
        val text = plain(raw, limit)
        if (text.none { it.isOpdsNewline() }) return text
        return text.splitWhere(Char::isOpdsNewline).filter { it.isNotEmpty() }.joinToString(" ")
    }

    /**
     * Plain text from text or HTML: tags dropped, entities decoded, runs of
     * white space closed up, paragraphs kept as blank lines, cut to [limit].
     *
     * A scanner, not a parser. Summaries are fragments, routinely unclosed
     * and full of bare ampersands; anything that is not recognisably a tag
     * is kept as the text it is.
     */
    fun plain(raw: String, limit: Int = SUMMARY_LIMIT): String {
        // Far more than is ever shown, so the scan below is bounded however
        // long the feed's string is.
        val source = prefix(raw, limit.toLong() * 8)
        val out = StringBuilder()
        var index = 0
        while (index < source.length) {
            val character = source[index]
            if (character == '<') {
                val close = tagEnd(source, index)
                if (close != null) {
                    val name = tagName(source.substring(index + 1, close))
                    if (name in skipped) {
                        val end = closing(name, source, close)
                        if (end != null) {
                            index = end
                            continue
                        }
                    }
                    if (name in breaking) out.append('\n')
                    if (name in paragraph) out.append("\n\n")
                    index = close + 1
                    continue
                }
            }
            if (character == '&') {
                val decoded = entity(source, index)
                if (decoded != null) {
                    out.append(decoded.first)
                    index = decoded.second
                    continue
                }
            }
            out.append(character)
            index += 1
        }
        return cut(tidy(out.toString()), limit)
    }

    /** Elements whose text is not prose. */
    private val skipped = setOf("script", "style")
    private val breaking = setOf("br", "li", "tr")
    private val paragraph = setOf(
        "p", "/p", "div", "/div", "ul", "/ul", "ol", "/ol", "blockquote", "/blockquote",
        "h1", "h2", "h3", "h4", "h5", "h6", "/h1", "/h2", "/h3", "/h4", "/h5", "/h6",
    )

    /**
     * The `>` that ends a tag opened at [start], when what follows `<` reads
     * as a tag at all: a letter, `/`, `!` or `?`. "2 < 3" is text.
     */
    private fun tagEnd(source: String, start: Int): Int? {
        val after = start + 1
        if (after >= source.length) return null
        val first = source[after]
        if (!(Character.isAlphabetic(source.codePointAt(after)) || first == '/' || first == '!' || first == '?')) return null
        return source.indexOf('>', after).takeIf { it >= 0 }
    }

    /** "p", "/p", "br": the tag's name in lower case, with its slash. */
    private fun tagName(inside: String): String {
        val end = inside.indexOfFirst { it.isOpdsWhitespace() || it == '>' }.let { if (it < 0) inside.length else it }
        val name = inside.substring(0, end).lowercase()
        return name.removeSuffix("/")
    }

    /** Just past `</name>`, for an element whose contents are dropped whole. */
    private fun closing(name: String, source: String, open: Int): Int? {
        val tag = source.indexOf("</$name", startIndex = open, ignoreCase = true)
        if (tag < 0) return null
        val end = source.indexOf('>', tag + name.length + 2)
        return if (end < 0) null else end + 1
    }

    /** `&amp;`, `&eacute;`, `&#233;`, `&#xE9;` at [start], and where it ends. */
    private fun entity(source: String, start: Int): Pair<String, Int>? {
        val after = start + 1
        val limit = minOf(after + 12, source.length)
        var semicolon = -1
        for (i in after until limit) {
            if (source[i] == ';') {
                semicolon = i
                break
            }
        }
        if (semicolon < 0) return null
        val name = source.substring(after, semicolon)
        val end = semicolon + 1
        if (name.startsWith("#")) {
            val digits = name.substring(1)
            val isHex = digits.startsWith("x") || digits.startsWith("X")
            val value = if (isHex) number(digits.substring(1), 16) else number(digits, 10)
            // A scalar value: in Unicode's range, and not half of a surrogate pair.
            if (value == null || value > 0x10FFFF || value in 0xD800..0xDFFF) return null
            return String(Character.toChars(value.toInt())) to end
        }
        return HtmlEntities.character(name)?.let { it to end }
    }

    private fun number(digits: String, radix: Int): Long? {
        if (digits.isEmpty() || digits.length > 10 || digits.any { Character.digit(it, radix) < 0 || it.code > 0x7F }) return null
        return digits.toLongOrNull(radix)
    }

    /**
     * Runs of spaces to one space, any run of empty lines to one blank
     * line, nothing at either end.
     */
    private fun tidy(text: String): String {
        val lines = ArrayList<String>()
        var owesBlank = false
        // A carriage return and line feed are one line break, as they are one
        // `Character` to Swift.
        for (raw in text.replace("\r\n", "\n").splitWhere(Char::isOpdsNewline)) {
            val line = raw.splitWhere(Char::isOpdsWhitespace).filter { it.isNotEmpty() }.joinToString(" ")
            if (line.isEmpty()) {
                owesBlank = true
                continue
            }
            if (lines.isNotEmpty() && owesBlank) lines.add("")
            owesBlank = false
            lines.add(line)
        }
        return lines.joinToString("\n")
    }

    private fun cut(text: String, limit: Int): String {
        val end = offset(text, limit.toLong()) ?: return text
        return text.substring(0, end).trimmingOpdsWhitespace() + "…"
    }

    /** The first [count] characters of [text], or all of it. */
    private fun prefix(text: String, count: Long): String = offset(text, count)?.let { text.substring(0, it) } ?: text

    /**
     * Where [text]'s first [count] characters end, or null when it has no
     * more than that: characters as a reader counts them, so a cut never
     * lands inside an accented letter or an emoji.
     */
    private fun offset(text: String, count: Long): Int? {
        // A character is at least one UTF-16 unit, so most strings are
        // settled without walking them.
        if (text.length <= count) return null
        val characters = BreakIterator.getCharacterInstance()
        characters.setText(text)
        var seen = 0L
        var boundary = characters.next()
        while (boundary != BreakIterator.DONE) {
            seen += 1
            if (seen == count) return if (boundary < text.length) boundary else null
            boundary = characters.next()
        }
        return null
    }
}

/** Every piece between separators, empty ones included. */
internal fun String.splitWhere(isSeparator: (Char) -> Boolean): List<String> {
    val pieces = ArrayList<String>()
    var start = 0
    for (index in indices) {
        if (isSeparator(this[index])) {
            pieces.add(substring(start, index))
            start = index + 1
        }
    }
    pieces.add(substring(start))
    return pieces
}
