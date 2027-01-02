package com.benjaminissa.issareader.render

import com.benjaminissa.issareader.epub.EpubXmlNode

/**
 * Turns an offset into a chapter as this app draws it into one into the
 * chapter's own file, and back. The Swift client's `TextOffsetMap`.
 *
 * The two are not the same number. A chapter's markup is indented and wrapped,
 * and none of that is drawn: in an ordinary book the file is a tenth longer than
 * its words, so the same number names two places that drift apart all the way
 * down the chapter.
 *
 * It matters because Storyteller 3.0 keeps a reading place as an offset into the
 * file. It counts every UTF-16 unit of every text node under `<body>`, in
 * document order, and one for every element with nothing in it
 * (`characterCountFromNode` in its `progress/characterCounts/fromNode.ts`), and
 * so does this.
 *
 * Built by [ChapterParser] as it renders, because nothing else sees both texts
 * at once. `SourceOffsetTest` holds it to the server's own counts.
 */
class TextOffsetMap internal constructor(
    internal val anchors: List<Anchor>,
    private val textLength: Int,
    private val sourceLength: Int,
) {
    /**
     * A place where the two texts stop, or start, moving in step. From it to the
     * next, one character of either is one of the other.
     */
    internal data class Anchor(val text: Int, val source: Int)

    /**
     * Where in the file the drawn character at [offset] is, or null when the
     * chapter has no such character.
     */
    fun source(offset: Int): Int? {
        if (offset < 0 || offset > textLength) return null
        val anchor = anchors[last { it.text <= offset } ?: return null]
        return minOf(anchor.source + (offset - anchor.text), sourceLength)
    }

    /**
     * The drawn character nearest the file's [offset]: that one where it is
     * drawn, and the next that is where it is indentation. Null when there is no
     * text, or the offset is past the end of the file and so is from another.
     */
    fun text(offset: Int): Int? {
        if (offset < 0 || offset > sourceLength || textLength <= 0 || anchors.isEmpty()) return null
        // Before the first character drawn.
        val index = last { it.source <= offset } ?: return 0
        val anchor = anchors[index]
        val next = anchors.getOrNull(index + 1)?.text ?: textLength
        return minOf(anchor.text + (offset - anchor.source), next, textLength - 1)
    }

    /**
     * The last anchor [holds] is true of. Both numbers only ever grow, so it is
     * true of the first ones and false of the rest.
     */
    private inline fun last(holds: (Anchor) -> Boolean): Int? {
        var low = 0
        var high = anchors.size
        while (low < high) {
            val middle = (low + high) ushr 1
            if (holds(anchors[middle])) low = middle + 1 else high = middle
        }
        return if (low > 0) low - 1 else null
    }

    /** Counts through a chapter's file as the parser walks it. */
    internal class Tally {
        /** How much of the file has been walked. */
        var source = 0
            private set
        private val anchors = ArrayList<Anchor>()

        /**
         * Says that the next character drawn, number [text], is the file's
         * character here, [ahead] of what has been walked. Costs nothing while
         * the two are in step.
         */
        fun draw(text: Int, ahead: Int = 0) {
            val here = Anchor(text, source + ahead)
            val last = anchors.lastOrNull()
            if (last != null) {
                if (here.text - last.text == here.source - last.source) return
                if (here.text == last.text) {
                    anchors[anchors.size - 1] = here
                    return
                }
            }
            anchors.add(here)
        }

        /** Walks past so much of the file. */
        fun pass(units: Int) {
            source += units
        }

        /** Walks past an element the chapter does not draw, and all in it. */
        fun pass(node: EpubXmlNode) {
            source += length(node)
        }

        /** The table, once the blank ends of the drawn text have been trimmed. */
        fun finished(lead: Int, length: Int): TextOffsetMap {
            val kept = ArrayList<Anchor>(anchors.size)
            for (anchor in anchors) {
                val text = anchor.text - lead
                if (text > 0 && text >= length) break
                if (text <= 0) {
                    // The last of these is where the first character left is.
                    kept.clear()
                    kept.add(Anchor(0, anchor.source - text))
                } else {
                    kept.add(Anchor(text, anchor.source))
                }
            }
            return TextOffsetMap(kept, length, source)
        }

        companion object {
            /**
             * What the server counts for an element: its text and its
             * children's, or one when it has neither.
             */
            fun length(node: EpubXmlNode): Int {
                if (node.children.isEmpty()) return if (node.text.isEmpty()) 1 else node.text.length
                return node.text.length + node.children.sumOf { length(it) + it.tail.length }
            }
        }
    }

    companion object {
        /**
         * A table that knows nothing, and answers null to everything: for text
         * that did not come from a chapter.
         */
        val none = TextOffsetMap(emptyList(), 0, 0)
    }
}
