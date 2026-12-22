package com.benjaminissa.issareader.epub

import java.text.Normalizer

/**
 * A footnote or endnote, lifted out of the book so it can be read without
 * leaving the page.
 *
 * The elements are copies: the way back to the text and the number the note
 * opens with are taken out of them, and the book is left as it was. Render them
 * with `ChapterParser.parse(elements, document, baseHref)`, which is the
 * chapter's own parser, so the note keeps its italics, its pictures and the
 * face the reader chose.
 *
 * @property marker the mark printed in the text, without its brackets: `3`,
 *   `iv`, `*`. Null when the publisher marked a word or a picture as the
 *   reference instead.
 * @property document the document the note was written in, for the stylesheets
 *   it links.
 * @property href that document's archive path, which its pictures and its own
 *   links are written relative to.
 * @property place where the note is in the book: a [BookLink.Place] to go to,
 *   or [BookLink.OffSpine] when it has no page.
 * @property isCut whether the book says more there than is held here, because
 *   the note is past [NoteFinder.CHARACTER_LIMIT] or because only its first
 *   paragraph could be shown safely.
 */
class BookNote internal constructor(
    val marker: String?,
    val elements: List<EpubXmlNode>,
    val document: EpubXmlNode,
    val href: String,
    val place: BookLink,
    val isCut: Boolean,
)

/**
 * Decides whether a link is the number of a note, and lifts out the note.
 *
 * **A link is a note only when there is good reason to say so.** The other
 * answer, a jump, is what every link did before, and is never wrong; showing a
 * paragraph from later in the story as if it were a note is. So the publisher's
 * own markup is believed, and without it a link has to look like a note number
 * and lead to something that leads back.
 *
 * It runs when a link is tapped, on whatever thread it is called on, and parses
 * the file the link is in and the one it goes to. Nothing here touches the
 * page, and nothing about the note is kept.
 */
object NoteFinder {
    /** The most of one note that is held, in UTF-16 units of its text. */
    const val CHARACTER_LIMIT = 5_000

    /**
     * The note a link leads to, or null when the link is an ordinary jump.
     *
     * @param ordinal which of the document's links it is
     *   (`ChapterLink.ordinal`).
     * @param href archive path of the document the link is in: the chapter's,
     *   or for a link inside a note, [BookNote.href].
     */
    fun note(ordinal: Int, href: String, book: EpubPackage): BookNote? = note(ordinal, href, book) { path ->
        runCatching { EpubXml.parse(book.archive.read(path), substitutingHtmlEntities = true) }
            .getOrNull()?.let { Document(path, it) }
    }

    internal fun note(ordinal: Int, href: String, book: EpubPackage, load: (String) -> Document?): BookNote? {
        val source = load(EpubArchive.normalize(href)) ?: return null
        val reference = source.links.getOrNull(ordinal) ?: return null
        val search = Search.of(reference, source, load) ?: return null
        val written = ChapterMarkup.linkHref(reference) ?: return null
        val place = book.link(written, source.href) ?: return null
        return search.note(place)
    }

    /**
     * The note number a link's words amount to, without what it is dressed in,
     * or null when they are not one.
     *
     * One to four digits, a roman numeral, one letter, or one of `* † ‡ §`,
     * which printers double and treble when they run out. In brackets or not,
     * with a full stop after it or not, and in superscript figures or not.
     */
    internal fun marker(label: String): String? {
        var text = plainFigures(label).swiftSplit { it.isSwiftWhitespace() }.joinToString(" ")
        text = text.removeSuffix(".")
        if (text.length > 2 && isBracketed(text)) {
            text = text.substring(1, text.length - 1).trimmingWhitespace()
        } else {
            text = text.removeSuffix(")")
        }
        val first = text.firstOrNull() ?: return null
        if (first in SYMBOLS) return text.takeIf { it.length <= 3 && it.all { mark -> mark == first } }
        if (isOneLetter(text)) return text
        if (text.length <= 4 && text.all { it in '0'..'9' }) return text
        return text.takeIf { isRomanNumeral(it) }
    }

    private fun isBracketed(text: String): Boolean =
        (text.first() == '[' && text.last() == ']') || (text.first() == '(' && text.last() == ')')

    /** An accented letter is one letter, whether or not it was written as two characters. */
    private fun isOneLetter(text: String): Boolean {
        val composed = Normalizer.normalize(text, Normalizer.Form.NFC)
        return composed.codePointCount(0, composed.length) == 1 && Character.isLetter(composed.codePointAt(0))
    }

    internal const val SYMBOLS = "*†‡§"

    private const val RAISED_FIGURES = "⁰¹²³⁴⁵⁶⁷⁸⁹"

    /**
     * Superscript figures as ordinary ones: a book without `<sup>` may print
     * its note numbers as the characters `¹²³`.
     */
    internal fun plainFigures(text: String): String = buildString(text.length) {
        for (character in text) {
            val figure = RAISED_FIGURES.indexOf(character)
            append(if (figure >= 0) '0' + figure else character)
        }
    }

    private val ROMAN_PLACES = listOf(
        listOf("mmm", "mm", "m"),
        listOf("cm", "dccc", "dcc", "dc", "cd", "d", "ccc", "cc", "c"),
        listOf("xc", "lxxx", "lxx", "lx", "xl", "l", "xxx", "xx", "x"),
        listOf("ix", "viii", "vii", "vi", "iv", "v", "iii", "ii", "i"),
    )

    internal fun isRomanNumeral(text: String): Boolean {
        if (text.isEmpty()) return false
        var rest = text.lowercase()
        for (place in ROMAN_PLACES) {
            place.firstOrNull { rest.startsWith(it) }?.let { rest = rest.substring(it.length) }
        }
        return rest.isEmpty()
    }

    // A document

    /** One of the book's files, with its links and its ids to hand. */
    internal class Document(val href: String, val root: EpubXmlNode) {
        /** In the order the renderer numbers them. */
        val links: List<EpubXmlNode> = ChapterMarkup.links(root)
        private val elements = HashMap<String, EpubXmlNode>()

        init {
            val named = HashMap<String, EpubXmlNode>()
            fun index(node: EpubXmlNode) {
                node["id"]?.let { elements.putIfAbsent(it, node) }
                ChapterMarkup.anchorName(node)?.let { named.putIfAbsent(it, node) }
                for (child in node.children) index(child)
            }
            index(root)
            // An older book's names after every id, so that neither hides one.
            for ((name, node) in named) elements.putIfAbsent(name, node)
        }

        fun element(fragment: String): EpubXmlNode? =
            BookLink.identifier(fragment) { it in elements }?.let { elements[it] }
    }

    // One link

    /**
     * One link being followed: what it is in, and what it names.
     *
     * @property anchor the element the link names. Often an empty
     *   `<a id="note_3"/>` at the head of the note rather than the note.
     */
    internal class Search private constructor(
        val reference: EpubXmlNode,
        val source: Document,
        val target: Document,
        val anchor: EpubXmlNode,
    ) {
        /** The paragraph the link is in. */
        private val home: EpubXmlNode? = reference.block

        /**
         * What the links that look like note numbers lead to, here and in the
         * document the link is in: where notes begin.
         */
        private val numbered: Set<EpubXmlNode> = buildSet {
            for (document in if (source === target) listOf(source) else listOf(source, target)) {
                for (link in document.links) {
                    if (!ChapterMarkup.isMarkedNoteReference(link) && marker(link.allText) == null) continue
                    val (path, fragment) = destination(ChapterMarkup.linkHref(link), document.href) ?: continue
                    if (path == target.href) target.element(fragment)?.let { add(it) }
                }
            }
        }

        /**
         * The element a link in one of the two documents names, when that is in
         * one of the two as well.
         */
        private fun destination(link: EpubXmlNode, document: Document): EpubXmlNode? {
            val (path, fragment) = destination(ChapterMarkup.linkHref(link), document.href) ?: return null
            return listOf(source, target).firstOrNull { it.href == path }?.element(fragment)
        }

        // The rule

        /**
         * The first of these that applies:
         *
         * 1. The publisher marked the link as a way back: a jump.
         * 2. The publisher marked the link as a note's number, or marked what
         *    it leads to as a note: a note.
         * 3. The link looks like a note's number, does not open its own
         *    paragraph, and leads to a paragraph that leads back to the one it
         *    is in: a note, of which only that paragraph is shown.
         *
         * Both halves of the third are needed. A note's own number is a link
         * too, looks the same and is led back to as well; what tells it apart
         * is that a note opens with it and a sentence does not. And a contents
         * page is full of numbers that lead somewhere, and nothing there leads
         * back.
         *
         * A place in a file with no page is shown when none of them applies.
         * There is nowhere to jump to, and the page marked the link.
         */
        fun note(place: BookLink): BookNote? {
            if (ChapterMarkup.isMarkedBackLink(reference)) return null
            val marker = marker(reference.allText)
            val marked = markedNote
            val start = startOfNote()
            var shown = emptyList<EpubXmlNode>()
            var isCut = false
            if (ChapterMarkup.isMarkedNoteReference(reference) || marked != null) {
                shown = wholeNote(marked, start)
            } else if (marker != null && home != null && start != null && start !== home &&
                canBeOneNote(start) && leadsBack(start, home) && !home.textBefore(reference).isBlankText
            ) {
                val whole = wholeNote(null, start)
                if (whole.isNotEmpty()) shown = listOf(firstParagraph(start))
                isCut = whole.textLength > shown.textLength
            }
            if (shown.isEmpty() && place is BookLink.OffSpine) shown = passage(start)
            val elements = lifted(shown, marker)?.toMutableList() ?: return null
            if (cut(elements, CHARACTER_LIMIT)) isCut = true
            return BookNote(marker, elements, target.root, target.href, place, isCut)
        }

        /**
         * The note the publisher marked around the anchor, unless the link is
         * inside it: a note that mentions its own number is not opening itself.
         */
        private val markedNote: EpubXmlNode?
            get() = generateSequence(anchor) { it.parent }
                .firstOrNull { ChapterMarkup.isMarkedNote(it) }
                ?.takeUnless { it.holds(reference) }

        // Where it begins

        /**
         * The block the note begins with, going by where its anchor stands, or
         * null when that does not say, and the link is then a jump.
         *
         * The anchor is that block, or is inside it, or is an empty
         * `<a id="note_3"/>` printed between two paragraphs. What is round one
         * of those is round every note in the file, or round the whole chapter,
         * and opens with the first of them: the note is what comes next. In the
         * same way a paragraph can hold many notes with a `<br/>` between them,
         * and shown from its start would be the wrong one.
         */
        private fun startOfNote(): EpubXmlNode? {
            // By itself in an empty paragraph, it marks what is after that.
            var mark = anchor
            while (!mark.hasContent) mark = mark.parent?.takeIf { !it.hasContent } ?: break
            if (!mark.hasContent) {
                val around = mark.parent?.block
                val next = (around ?: target.root).blockAfter(mark)
                if (next != null) {
                    if (next.holds(reference)) return null
                    return if (around != null && isWrapper(around, next)) around else next
                }
            }
            val around = anchor.block ?: return anchor.takeIf { it.hasContent }
            val isParagraph = around.blocks.size == 1
            if (around === anchor) {
                return if (isParagraph && around.lines().drop(1).any { opensNote(it) }) null else anchor
            }
            if (around.holds(reference) || holdsSeveralNotes(around)) return null
            // Words before it do not matter in a paragraph: many a note is named
            // by the way back it ends with. In anything larger they are other
            // paragraphs.
            val before = around.textBefore(anchor)
            val isStart = isParagraph || before.isBlankText || marker(before) != null ||
                (anchor.hasContent && isBox(around, anchor))
            return if (isStart) around else null
        }

        /**
         * Whether the paragraph the anchor is inside holds a note besides the
         * one it names, or opens with something else.
         */
        private fun holdsSeveralNotes(around: EpubXmlNode): Boolean {
            if (holdsAnotherNote(around, anchor)) return true
            // Something else in it that a note's number leads to, or that is one.
            val another = around.firstInside {
                !it.holds(anchor) && !anchor.holds(it) && (it in numbered || isAnotherNumber(it))
            }
            if (another != null) return true

            val lines = around.lines()
            val own = lines.indexOfFirst { line -> line.elements.any { it === anchor } }
            if (lines.withIndex().any { (index, line) -> index != own && opensNote(line) }) return true
            if (own <= 0) return false
            // It is not the first line, and a note opens there.
            return opensWithMarker(lines[own].slots) ||
                (!anchor.hasContent && lines[own].head.any { it === anchor })
        }

        /**
         * Whether a link is the number of a note besides the one the anchor
         * names: it leads out of the file to somewhere this link is not, and a
         * link could lead back to it. A page or a chapter that a note mentions
         * is a number that leads out as well, but nothing leads back to one.
         */
        private fun isAnotherNumber(link: EpubXmlNode): Boolean {
            if (marker(link.allText) == null) return false
            val (path, _) = destination(ChapterMarkup.linkHref(link), target.href) ?: return false
            if (path == target.href || (home != null && destination(link, target)?.block === home)) return false
            val marks = link.marksBefore
            return marks.none { it === anchor } && (link.isNamed || marks.any { it.isNamed })
        }

        /**
         * Whether a line inside a paragraph opens another note: with what a
         * number leads to, with a number that leads back to somewhere else, or
         * with a number printed beside a name that a link could know it by.
         */
        private fun opensNote(line: Line): Boolean {
            if (line.head.any { it in numbered }) return true
            val link = line.head.firstOrNull { ChapterMarkup.linkHref(it) != null }
            if (link != null && marker(link.allText) != null) {
                return home == null || destination(link, target)?.block !== home
            }
            return line.elements.any { it.isNamed } && opensWithMarker(line.slots)
        }

        /**
         * Whether a block holds a link to the paragraph the reference is in.
         *
         * Paragraphs are compared and not ids. The way back often names an
         * empty anchor printed beside the reference, and not the reference. A
         * link the publisher marked as a note's number does not count: that one
         * says the block is the text, and this link the note's.
         */
        private fun leadsBack(block: EpubXmlNode, home: EpubXmlNode): Boolean = block.links.any {
            !ChapterMarkup.isMarkedNoteReference(it) && destination(it, target)?.block === home
        }

        // The whole of a note

        /**
         * Every block of a note the publisher vouched for, going on from the
         * one it begins with.
         */
        private fun wholeNote(marked: EpubXmlNode?, start: EpubXmlNode?): List<EpubXmlNode> {
            if (marked != null) {
                if (marked === anchor) return listOf(marked)
                // Inside it is a paragraph of several, so it is not one note.
                val isShared = start == null && anchor.block?.let { marked.holds(it) && holdsSeveralNotes(it) } == true
                if (!isShared && !holdsAnotherNote(marked, start ?: anchor)) return listOf(marked)
            }
            var note = start ?: return emptyList()
            // An item, or a box drawn round one note, is the note: its second
            // paragraph belongs to it as much as its first.
            while (true) {
                val parent = note.parent ?: break
                if (!isWrapper(parent, note)) break
                note = parent
            }
            val name = note.name.lowercase()
            return when {
                name == "p" -> listOf(note) + paragraphs(note)
                name == "dt" -> listOf(note) + definitions(note)
                // A link to the whole list of notes. Which of them it meant is
                // not known, so it goes there like any other link.
                name in LISTS && isListOfNotes(note) -> emptyList()
                // One that was linked itself is taken at its word.
                name == "div" && note !== anchor && isListOfNotes(note) -> emptyList()
                // The words over a note are not the note.
                ChapterMarkup.isHeading(name) -> emptyList()
                else -> listOf(note)
            }
        }

        private fun isListOfNotes(block: EpubXmlNode): Boolean = block.blocks.count { item ->
            beginsNote(item) && item.blocks.drop(1).none { beginsNote(it) }
        } > 1

        /**
         * What a link into a file with no page shows when it is not to a note:
         * a table, or a list too long to print. What the link names, and under a
         * heading everything up to the next one.
         */
        private fun passage(start: EpubXmlNode?): List<EpubXmlNode> {
            if (start == null) return emptyList()
            if (ChapterMarkup.isHeading(start.name)) {
                return listOf(start) + start.siblingsAfter.takeWhile { sibling ->
                    sibling.blocks.none { ChapterMarkup.isHeading(it.name) }
                }
            }
            return wholeNote(null, start).ifEmpty { listOf(start) }
        }

        /**
         * Whether [parent] is there for the sake of this one note: it opens
         * with it, and is a box round it alone.
         */
        private fun isWrapper(parent: EpubXmlNode, note: EpubXmlNode): Boolean {
            val before = parent.textBefore(note)
            return (before.isBlankText || marker(before) != null) && isBox(parent, note)
        }

        /**
         * Whether [parent] holds no other note and no heading, and is not simply
         * the box round everything in the file.
         */
        private fun isBox(parent: EpubXmlNode, note: EpubXmlNode): Boolean {
            val name = parent.name.lowercase()
            if (name !in WRAPPERS || parent.holds(reference)) return false
            if (parent.blocks.any { ChapterMarkup.isHeading(it.name) } || holdsAnotherNote(parent, note)) return false
            val outside = parent.parent
            if (name == "div" && outside != null && outside.name.lowercase() == "body") {
                return outside.children.any { it !== parent && it.hasContent }
            }
            return true
        }

        private fun holdsAnotherNote(container: EpubXmlNode, note: EpubXmlNode): Boolean =
            container.blocks.any { !note.holds(it) && !it.holds(note) && beginsNote(it) }

        /**
         * Whether a block begins a note of its own, going by the number it opens
         * with as well: where one note ends and the next begins.
         *
         * A file of notes for the whole book holds those of chapters the reader
         * has not come to. Nothing in this one refers to them, and with no way
         * back in them either, all that says they are notes is `13.` printed at
         * the head of a block that has a name for a link to know it by. Not
         * asked of a paragraph of the story, which may well open with a number.
         */
        private fun beginsNote(block: EpubXmlNode): Boolean {
            if (startsNote(block)) return true
            val marks = block.marksBefore
            if (marks.any { it in numbered }) return true
            if (marks.none { it.isNamed } && block.firstInside { it.isNamed } == null) return false
            return opensWithMarker(block.lines(first = 1).first().slots)
        }

        /** Whether a block begins a note of its own. */
        private fun startsNote(block: EpubXmlNode): Boolean {
            if (ChapterMarkup.isMarkedNote(block)) return true
            if (block.firstInside { it in numbered } != null) return true
            val links = block.links
            // It opens with its number, which leads back to the text.
            val first = links.firstOrNull()
            if (first != null && marker(first.allText) != null && block.textBefore(first).isBlankText) return true
            // It holds ways back, and none to the text this link is in.
            val waysBack = links.filter { ChapterMarkup.isMarkedBackLink(it) || isArrow(it.allText) }
            return waysBack.isNotEmpty() && waysBack.none { destination(it, target)?.block === home }
        }

        /**
         * The rest of a note set as plain paragraphs one after another: up to
         * the next note, a heading or a rule.
         *
         * Only paragraphs of the same class as the first. And none at all where
         * the note is a paragraph like the one it is a note to, in the same
         * file: nothing then says where the note ends and the story goes on.
         */
        private fun paragraphs(note: EpubXmlNode): List<EpubXmlNode> {
            if (source === target && home != null && home.name == note.name && home["class"] == note["class"]) {
                return emptyList()
            }
            val found = ArrayList<EpubXmlNode>()
            for (sibling in note.siblingsAfter) {
                val name = sibling.name.lowercase()
                if (!ChapterMarkup.isBlock(name) && name != "pre" && !sibling.hasContent) continue
                if (sibling.holds(reference) || sibling.blocks.any { beginsNote(it) }) break
                val belongs = if (name == "p") sibling["class"] == note["class"] else name in SET_WITHIN_A_NOTE
                if (!belongs) break
                found.add(sibling)
            }
            return found
        }

        /**
         * The meanings after a term, for a book that sets its notes as a list
         * of definitions with the number as the term.
         */
        private fun definitions(term: EpubXmlNode): List<EpubXmlNode> =
            term.siblingsAfter.takeWhile { it.name.lowercase() == "dd" }

        // Lifting it out

        /**
         * Copies of the note's elements without the ways back and without the
         * number it opens with, or null when that leaves nothing to read.
         */
        private fun lifted(shown: List<EpubXmlNode>, marker: String?): List<EpubXmlNode>? {
            // From either end, past spaces and brackets: a way back is the first
            // thing in a note or the last. A link in the middle of a sentence is
            // part of the sentence, wherever it goes.
            val dropped = shown.flatMap { it.links }
                .filterTo(HashSet()) { ChapterMarkup.isMarkedBackLink(it) || isArrow(it.allText) }
            val runs = shown.flatMap { runs(it) }
            fun drop(end: List<Run>): Boolean {
                var any = false
                for (run in end) {
                    val link = run.link
                    if (link != null) {
                        if (link !in dropped && !isWayBack(link, shown)) break
                        dropped.add(link)
                        any = true
                    } else if (!run.text.all { it.isSwiftWhitespace() || it in "[]()" }) {
                        break
                    }
                }
                return any
            }
            val opensWithLink = drop(runs)
            val endsWithLink = drop(runs.asReversed())

            val ordinals = target.links.withIndex().associate { (index, link) -> link to index }
            val copies = shown.map { it.copy(dropped, ordinals) }
            trimOpening(copies, marker = if (opensWithLink) null else marker, brackets = opensWithLink)
            if (endsWithLink) trimEnd(copies)
            return copies.filter { it.hasContent }.ifEmpty { null }
        }

        private fun isWayBack(link: EpubXmlNode, shown: List<EpubXmlNode>): Boolean {
            if (ChapterMarkup.isMarkedBackLink(link) || isArrow(link.allText)) return true
            val element = destination(link, target)
            element?.block?.let { return it === home || isOtherReference(it, shown, link) }
            // The number of a note several chapters share leads back to one of
            // the others, which has not been read.
            return element == null && marker(link.allText) != null
        }

        /**
         * Whether a paragraph refers to this note too, and the link is one of
         * several ways back: `3 a b c`. Another note that mentions this one is
         * not such a paragraph, and the link to it is part of what is said.
         */
        private fun isOtherReference(block: EpubXmlNode, shown: List<EpubXmlNode>, link: EpubXmlNode): Boolean {
            if (marker(link.allText) == null || startsNote(block)) return false
            val document = if (block.root === source.root) source else target
            return block.links.any { other ->
                val element = destination(other, document) ?: return@any false
                shown.any { it.holds(element) || element.holds(it) }
            }
        }

        companion object {
            fun of(reference: EpubXmlNode, source: Document, load: (String) -> Document?): Search? {
                val (path, fragment) = destination(ChapterMarkup.linkHref(reference), source.href) ?: return null
                val target = if (path == source.href) source else load(path) ?: return null
                val anchor = target.element(fragment) ?: return null
                // A link inside the thing it names is not a reference to it.
                if (anchor.holds(reference)) return null
                return Search(reference, source, target, anchor)
            }

            /** A link's file and id, when it names a place inside the book. */
            private fun destination(href: String?, base: String): Pair<String, String>? {
                val written = href?.trimmingWhitespaceAndNewlines() ?: return null
                if (BookLink.scheme(written) != null) return null
                val fragment = EpubPackage.fragmentIdentifier(written) ?: return null
                return EpubPackage.resolve(written, base) to fragment
            }

            /**
             * Whether a block could be a note on its own, with nobody's word
             * for it. A heading, a section or a whole list that is linked both
             * ways is a cross-reference, and showing one would show the story.
             */
            private fun canBeOneNote(block: EpubXmlNode): Boolean = block.name.lowercase() in NOTE_BLOCKS

            /**
             * The one paragraph shown when nobody but the rule says this is a
             * note.
             *
             * Two paragraphs of a story can point at each other by number, and
             * the rule cannot tell those from a note. So it never shows more
             * than the block that was linked, and of a `div`, which can hold a
             * chapter, no more than its first paragraph.
             */
            private fun firstParagraph(block: EpubXmlNode): EpubXmlNode {
                var shown = block
                while (shown.name.lowercase() == "div" || shown.name.lowercase() == "blockquote") {
                    val next = shown.children.firstOrNull { ChapterMarkup.isBlock(it.name) && it.hasContent } ?: break
                    if (!shown.textBefore(next).isBlankText) break
                    shown = next
                }
                return shown
            }

            private val NOTE_BLOCKS =
                setOf("p", "div", "li", "dd", "dt", "aside", "blockquote", "figcaption", "tr")
            private val WRAPPERS = setOf("aside", "li", "dd", "div")
            private val LISTS = setOf("section", "article", "main", "ol", "ul", "dl", "table")
            private val SET_WITHIN_A_NOTE = setOf("blockquote", "ul", "ol", "dl", "pre", "figure")

            private const val ARROWS = "↩↑←↵⏎⤴⬆⇑^"

            private fun isArrow(label: String): Boolean {
                val shown = label.filter { !it.isSwiftWhitespace() && it != '\uFE0E' && it != '\uFE0F' }
                return shown.isNotEmpty() && shown.all { it in ARROWS }
            }

            /** One stretch of a note's text, and the link it is in. */
            private class Run(val text: String, val link: EpubXmlNode?)

            private fun runs(element: EpubXmlNode): List<Run> {
                val found = ArrayList<Run>()
                fun walk(node: EpubXmlNode, around: EpubXmlNode?) {
                    val link = if (ChapterMarkup.linkHref(node) == null) around else node
                    if (node.text.isNotEmpty()) found.add(Run(node.text, link))
                    // A picture is something to read, so it stops the search.
                    if (node.isPicture) found.add(Run("\uFFFC", link))
                    for (child in node.children) {
                        walk(child, link)
                        if (child.tail.isNotEmpty()) found.add(Run(child.tail, link))
                    }
                }
                walk(element, null)
                return found
            }
        }
    }

    // Tidying a copy

    /**
     * Takes the number a note opens with off a copy of it, and the space it
     * leaves.
     *
     * @param marker the reference's own number, when it is still there to be
     *   taken off. A number that is only followed by a space is left: `1 May
     *   1790` opens a note as well as `1 See above` does, and a number shown
     *   twice is better than a date with its day gone.
     * @param brackets the number was a link and has been dropped, so what may
     *   be left is what it was dressed in: `[]`, or the full stop after it.
     */
    private fun trimOpening(elements: List<EpubXmlNode>, marker: String?, brackets: Boolean) {
        var wanted = marker
        var dressing = brackets
        for (slot in elements.flatMap { it.textSlots }) {
            var text = slot.text.trimmingStart()
            val number = wanted
            if (dressing && text.isNotEmpty()) {
                if (text[0] in "[(") {
                    val rest = text.substring(1).trimmingStart()
                    if (rest.startsWith(']') || rest.startsWith(')')) {
                        text = rest.substring(1).trimmingStart()
                    } else if (rest.isEmpty()) {
                        text = rest
                    }
                }
                if (text.isNotEmpty() && text[0] in ".:)]") text = text.substring(1).trimmingStart()
            } else if (number != null && text.isNotEmpty()) {
                val rest = withoutMarker(text, number, slot.isWholeElement)
                if (rest == null) {
                    slot.text = text
                    return
                }
                text = rest
                wanted = null
                dressing = true
            }
            slot.text = text
            if (text.isNotEmpty()) return
        }
    }

    /**
     * Whether words open with a note's number, whichever it is, set apart from
     * what follows it as [withoutMarker] asks.
     */
    private fun opensWithMarker(slots: List<TextSlot>): Boolean {
        val first = slots.firstOrNull { !it.text.isBlankText } ?: return false
        if (first.isWholeElement && marker(first.text) != null) return true
        val text = slots.joinToString("") { it.text }.trimmingStart()
        val rest = if (text[0] in "[(") text.substring(1).trimmingStart() else text
        val opening = rest.firstOrNull() ?: return false
        val number = rest.takeWhile { if (opening in SYMBOLS) it == opening else it.isLetter() || it.isSwiftNumber() }
        if (marker(number) == null) return false
        return withoutMarker(text, plainFigures(number), isWhole = false) != null
    }

    /**
     * What is left of a note's opening words without its number, or null when
     * they do not open with it.
     */
    private fun withoutMarker(text: String, marker: String, isWhole: Boolean): String? {
        var rest = text
        val bracketed = rest.startsWith('[') || rest.startsWith('(')
        if (bracketed) rest = rest.substring(1).trimmingStart()
        if (plainFigures(rest.take(marker.length)).lowercase() != marker.lowercase()) return null
        rest = rest.drop(marker.length)
        if (bracketed) {
            rest = rest.trimmingStart()
            if (!rest.startsWith(']') && !rest.startsWith(')')) return null
            rest = rest.substring(1)
            if (rest.startsWith('.') || rest.startsWith(':')) rest = rest.substring(1)
        } else if (rest.isNotEmpty()) {
            val next = rest[0]
            if (next in ".:)]") {
                rest = rest.substring(1)
                // `1.5 miles` opens with a measurement.
                if (rest.isNotEmpty() && rest[0].isSwiftNumber()) return null
            } else if (marker[0] !in SYMBOLS && next !in "\u00A0\u2002\u2003") {
                return null
            }
        } else if (!isWhole) {
            return null
        }
        return rest.trimmingStart()
    }

    /**
     * Takes the space, and the empty brackets, a dropped way back leaves at the
     * end of a note.
     */
    private fun trimEnd(elements: List<EpubXmlNode>) {
        for (slot in elements.flatMap { it.textSlots }.asReversed()) {
            var text = slot.text.trimmingEnd()
            if (text.endsWith(']') || text.endsWith(')')) {
                val opening = if (text.endsWith(']')) '[' else '('
                val inner = text.dropLast(1).trimmingEnd()
                if (inner.endsWith(opening)) text = inner.dropLast(1).trimmingEnd()
            }
            slot.text = text
            if (text.isNotEmpty()) return
        }
    }

    /** Cuts a note at a length, between two words, and says whether it did. */
    private fun cut(elements: MutableList<EpubXmlNode>, limit: Int): Boolean {
        val room = Room(limit)
        for ((index, element) in elements.withIndex()) {
            if (!cut(element, room)) continue
            while (elements.size > index + 1) elements.removeAt(elements.size - 1)
            return true
        }
        return false
    }

    private class Room(var left: Int)

    private fun cut(node: EpubXmlNode, room: Room): Boolean {
        cut(node.text, room)?.let {
            node.text = it
            node.removeChildren(0)
            return true
        }
        for ((index, child) in node.children.withIndex()) {
            val inside = cut(child, room)
            val after = if (inside) "" else cut(child.tail, room)
            if (after != null) {
                child.tail = after
                node.removeChildren(index + 1)
                return true
            }
        }
        return false
    }

    /**
     * The words that fit, or null when all of them do. A run of spaces counts
     * as one, which is what it is drawn as.
     */
    private fun cut(text: String, room: Room): String? {
        var wasSpace = false
        var lastSpace = -1
        var index = 0
        while (index < text.length) {
            val length = Character.charCount(text.codePointAt(index))
            val isSpace = text[index].isSwiftWhitespace()
            if (isSpace && !wasSpace) lastSpace = index
            room.left -= if (!isSpace) length else if (wasSpace) 0 else 1
            wasSpace = isSpace
            if (room.left < 0) return text.substring(0, if (lastSpace >= 0) lastSpace else index) + "\u2026"
            index += length
        }
        return null
    }
}

// Reading the tree

private val String.isBlankText: Boolean get() = all { it.isSwiftWhitespace() }

private fun String.trimmingStart(): String = trimStart { it.isSwiftWhitespace() }

private fun String.trimmingEnd(): String = trimEnd { it.isSwiftWhitespace() }

/** How much there is to read, with runs of spaces counted once. */
private val List<EpubXmlNode>.textLength: Int
    get() = sumOf { node -> node.allText.swiftSplit { it.isSwiftWhitespace() }.sumOf { it.length + 1 } }

/**
 * One place in a tree that holds text, which is either an element's own words
 * or the words after it.
 */
private class TextSlot(val node: EpubXmlNode, val isTail: Boolean) {
    var text: String
        get() = if (isTail) node.tail else node.text
        set(value) {
            if (isTail) node.tail = value else node.text = value
        }

    /**
     * Whether these words are the whole of an element: `<sup>3</sup>`, or the
     * `<dt>3</dt>` of notes set as a list of definitions.
     */
    val isWholeElement: Boolean get() = !isTail && node.children.isEmpty()
}

/**
 * What is read between one break and the next.
 *
 * @property elements what begins on it, but for the element it is a line of.
 * @property head those of them with no words before them on the line.
 */
private class Line {
    val elements = ArrayList<EpubXmlNode>()
    val head = ArrayList<EpubXmlNode>()
    val slots = ArrayList<TextSlot>()
    var hasContent = false
        private set

    fun add(slot: TextSlot) {
        slots.add(slot)
        if (!slot.text.isBlankText) hasContent = true
    }

    fun add(element: EpubXmlNode) {
        elements.add(element)
        if (!hasContent) head.add(element)
        if (element.isPicture) hasContent = true
    }
}

/** Whether [node] is this element or inside it. */
private fun EpubXmlNode.holds(node: EpubXmlNode): Boolean = generateSequence(node) { it.parent }.any { it === this }

private val EpubXmlNode.root: EpubXmlNode get() = generateSequence(this) { it.parent }.last()

/** This element, or the nearest one round it, that makes a paragraph. */
private val EpubXmlNode.block: EpubXmlNode?
    get() = generateSequence(this) { it.parent }.firstOrNull { ChapterMarkup.isBlock(it.name) }

private fun EpubXmlNode.firstInside(matches: (EpubXmlNode) -> Boolean): EpubXmlNode? {
    if (matches(this)) return this
    for (child in children) child.firstInside(matches)?.let { return it }
    return null
}

private fun EpubXmlNode.all(matches: (EpubXmlNode) -> Boolean): List<EpubXmlNode> =
    (if (matches(this)) listOf(this) else emptyList()) + children.flatMap { it.all(matches) }

/** The paragraph-making elements in this one, itself included. */
private val EpubXmlNode.blocks: List<EpubXmlNode> get() = all { ChapterMarkup.isBlock(it.name) }

private val EpubXmlNode.links: List<EpubXmlNode> get() = all { ChapterMarkup.linkHref(it) != null }

/** Whether a link could lead to this element. */
private val EpubXmlNode.isNamed: Boolean get() = this["id"] != null || ChapterMarkup.anchorName(this) != null

/**
 * This element divided wherever a line of it has to end: at a `<br/>`, and round
 * each paragraph in it. What has nothing to read in it is part of the line
 * after, so an anchor by itself is with the words it was put before.
 *
 * @param first how many are wanted.
 */
private fun EpubXmlNode.lines(first: Int = Int.MAX_VALUE): List<Line> {
    val lines = arrayListOf(Line())

    /** False once there are enough. */
    fun divide(): Boolean {
        if (!lines.last().hasContent) return true
        if (lines.size >= first) return false
        lines.add(Line())
        return true
    }

    fun walk(node: EpubXmlNode): Boolean {
        val isDivided = node !== this && ChapterMarkup.isBlock(node.name)
        if ((isDivided || node.name.lowercase() == "br") && !divide()) return false
        if (node !== this) lines.last().add(node)
        lines.last().add(TextSlot(node, isTail = false))
        for (child in node.children) {
            if (!walk(child)) return false
            lines.last().add(TextSlot(child, isTail = true))
        }
        return !isDivided || divide()
    }
    walk(this)
    return lines
}

/**
 * The first thing in this element that makes a paragraph and has something in
 * it, after an empty [mark]. Null when there are words before it.
 */
private fun EpubXmlNode.blockAfter(mark: EpubXmlNode): EpubXmlNode? {
    var isPast = false
    var found: EpubXmlNode? = null

    /** False once there is an answer. */
    fun walk(node: EpubXmlNode): Boolean {
        if (node === mark) {
            isPast = true
            return true
        }
        if (isPast) {
            if (ChapterMarkup.isBlock(node.name) && node.hasContent) {
                found = node
                return false
            }
            if (!node.text.isBlankText || node.isPicture) return false
        }
        return node.children.all { child -> walk(child) && (!isPast || child.tail.isBlankText) }
    }
    walk(this)
    return found
}

/**
 * Everything empty that is printed between this element and what was last there
 * to read before it, among the elements beside it.
 */
private val EpubXmlNode.marksBefore: List<EpubXmlNode>
    get() {
        val siblings = parent?.children ?: return emptyList()
        return siblings.subList(0, siblings.indexOfFirst { it === this }.coerceAtLeast(0)).asReversed()
            .takeWhile { it.tail.isBlankText && !it.hasContent }
            .flatMap { mark -> mark.all { true } }
    }

private val EpubXmlNode.isPicture: Boolean get() = name.lowercase().let { it == "img" || it == "image" || it == "svg" }

private val EpubXmlNode.hasContent: Boolean get() = !allText.isBlankText || firstInside { it.isPicture } != null

private val EpubXmlNode.siblingsAfter: List<EpubXmlNode>
    get() {
        val siblings = parent?.children ?: return emptyList()
        val index = siblings.indexOfFirst { it === this }
        return if (index < 0) emptyList() else siblings.subList(index + 1, siblings.size)
    }

/**
 * The words in this element before [node], which is somewhere inside it. A
 * picture counts as one.
 */
private fun EpubXmlNode.textBefore(node: EpubXmlNode): String {
    val words = StringBuilder()
    fun walk(current: EpubXmlNode): Boolean {
        if (current === node) return true
        words.append(current.text)
        if (current.isPicture) words.append('\uFFFC')
        for (child in current.children) {
            if (walk(child)) return true
            words.append(child.tail)
        }
        return false
    }
    walk(this)
    return words.toString()
}

/**
 * Every place in this element that holds text, in reading order. Its own tail
 * is not one: that belongs to what it was in.
 */
private val EpubXmlNode.textSlots: List<TextSlot>
    get() = listOf(TextSlot(this, isTail = false)) +
        children.flatMap { it.textSlots + TextSlot(it, isTail = true) }

/** A copy that stands on its own, with the words after it left behind. */
private fun EpubXmlNode.copy(dropped: Set<EpubXmlNode>, ordinals: Map<EpubXmlNode, Int>): EpubXmlNode {
    val copy = EpubXmlNode(name, attributes)
    copy.text = text
    copy.linkOrdinal = ordinals[this]
    for (child in children) {
        val inside = child.copy(dropped, ordinals)
        inside.tail = child.tail
        copy.add(inside)
        if (child in dropped) copy.remove(inside)
    }
    return copy
}
