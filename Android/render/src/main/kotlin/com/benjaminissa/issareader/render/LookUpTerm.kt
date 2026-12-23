package com.benjaminissa.issareader.render

import java.text.BreakIterator
import java.text.Normalizer

/**
 * What Look Up asks a dictionary for, worked out from the text on the page.
 *
 * A long press selects the whole sentence, because that is what a reader
 * quotes; a dictionary defines words. So the word that was pressed is what is
 * looked up, and a selection the reader has drawn down to three words or fewer
 * is tried as a phrase first: "ice cream" is not "ice". Nothing longer ever
 * leaves here. The answer may go to whichever app the reader picks, and a
 * sentence of the book is not theirs to have.
 *
 * Pure, and a port of `LookUpTerm.swift` with the same tests.
 *
 * @property candidates what to try, in order: the phrase, then the word, each
 *   whole and then without the number of a note or its possessive, and first of
 *   all with the apostrophe before it: "’em" is not "em". Never empty, and
 *   never the same text twice.
 * @property unanswered what to show when no candidate has an entry: the
 *   pressed word, or the phrase where no word was pressed, in its plainest
 *   form. "Pemberley" rather than "Pemberley’s" is what the next dictionary
 *   along may know.
 * @property selected the same for a selection the reader drew: the whole of it
 *   where it is a phrase, in its plainest form. "pomme de terre" is not the
 *   apple that was pressed to begin it.
 */
data class LookUpTerm(val candidates: List<Candidate>, val unanswered: Candidate, val selected: Candidate = unanswered) {
    /**
     * One thing to ask for, and the characters of the chapter it came from.
     *
     * @property text the words as a dictionary spells them: no soft hyphens,
     *   one space between two words, composed accents.
     * @property range where they are in the chapter, for narrowing the
     *   selection to what was looked up. Longer than [text] where a soft
     *   hyphen was dropped.
     */
    data class Candidate(val text: String, val range: TextRange)

    /**
     * The first candidate a dictionary has an entry for. Where none has one,
     * [selected] if the reader drew the selection, and [unanswered] if it is
     * the sentence a press selects by itself.
     */
    inline fun chosen(drawn: Boolean = false, hasEntry: (String) -> Boolean): Candidate =
        candidates.firstOrNull { hasEntry(it.text) } ?: if (drawn) selected else unanswered

    /**
     * A word's characters, counted from the start of the selection.
     *
     * @property apostrophe where the one apostrophe directly before the word
     *   is, which may be the start of it ("’em") or an opening quotation mark.
     */
    private data class Span(val start: Int, val end: Int, val apostrophe: Int? = null)

    private enum class Kind {
        /** Part of a word. */
        LETTER,

        /** Part of a word between two letters, and punctuation at its edge. */
        APOSTROPHE,
        HYPHEN,

        /** Printed as nothing: a soft hyphen, a zero-width space. */
        UNSEEN,

        /** Between two words. */
        SEPARATOR,
    }

    private class Mark(val at: Int, val length: Int, val kind: Kind, val codePoint: Int)

    companion object {
        /** The longest selection that is tried as a phrase. */
        const val LONGEST_PHRASE = 3

        /**
         * @param chapter the chapter's text, which [selection] and [pressed]
         *   are offsets into. The chapter and not `ReaderModel.selectedText`:
         *   that is trimmed, and no longer lines up with its own range.
         * @param selection the characters selected.
         * @param pressed the character under the finger. Null for a selection
         *   nobody pressed, a Find hit or a passage Ask cited.
         * @return null where there is no one thing to look up: more than three
         *   words with none of them pressed, or no words at all.
         */
        fun of(chapter: String, selection: TextRange, pressed: Int?): LookUpTerm? {
            if (selection.location < 0 || selection.length <= 0 || selection.length > chapter.length - selection.location) return null
            val text = chapter.substring(selection.location, selection.end)
            val words = words(text)
            val phrase = phrase(words, text)
            val word = pressed?.let { word(it - selection.location, words, text.length) }
            val found = listOfNotNull(phrase, word).map { candidates(it, text, selection.location) }
            if (found.isEmpty()) return null
            return LookUpTerm(found.flatten().distinctBy { it.text }, unanswered = found.last().last(), selected = found.first().last())
        }

        // Words

        private fun kind(codePoint: Int): Kind = when (codePoint) {
            0x27, 0x2019 -> Kind.APOSTROPHE
            // The hyphen, and Unicode's own hyphen and non-breaking hyphen.
            0x2D, 0x2010, 0x2011 -> Kind.HYPHEN
            0xAD, 0x200B, 0x2060, 0xFEFF -> Kind.UNSEEN
            else -> if (isSwiftWhitespace(codePoint)) {
                Kind.SEPARATOR
            } else {
                when (Character.getType(codePoint).toByte()) {
                    // Symbols with the punctuation: a grave accent standing
                    // alone is a typewriter's quotation mark, and U+FFFC is a
                    // picture in the text.
                    Character.CONNECTOR_PUNCTUATION, Character.DASH_PUNCTUATION, Character.START_PUNCTUATION,
                    Character.END_PUNCTUATION, Character.INITIAL_QUOTE_PUNCTUATION, Character.FINAL_QUOTE_PUNCTUATION,
                    Character.OTHER_PUNCTUATION, Character.MATH_SYMBOL, Character.CURRENCY_SYMBOL,
                    Character.MODIFIER_SYMBOL, Character.OTHER_SYMBOL, Character.CONTROL,
                    -> Kind.SEPARATOR
                    else -> Kind.LETTER
                }
            }
        }

        private fun words(text: String): List<Span> {
            val found = mutableListOf<Span>()
            val run = ArrayDeque<Mark>()

            fun close() {
                // Quotation marks and dashes round the word go. One apostrophe
                // after it stays for now: it may be the end of the word
                // ("goin’") or a closing quotation mark, and which is settled
                // by trying both. One directly before it is remembered for the
                // same reason.
                val lead = run.takeWhile { it.kind != Kind.LETTER }.filter { it.kind != Kind.UNSEEN }
                val apostrophe = lead.lastOrNull()?.takeIf { it.kind == Kind.APOSTROPHE && lead.getOrNull(lead.size - 2)?.kind != Kind.APOSTROPHE }
                while (run.isNotEmpty() && run.first().kind != Kind.LETTER) run.removeFirst()
                val closing = run.indexOfLast { it.kind == Kind.LETTER }
                if (run.any { isWordlike(it.codePoint) }) {
                    val tail = run.drop(closing + 1).filter { it.kind != Kind.UNSEEN }
                    val last = tail.singleOrNull()?.takeIf { it.kind == Kind.APOSTROPHE } ?: run[closing]
                    found += Span(run.first().at, last.at + last.length, apostrophe?.at)
                }
                run.clear()
            }

            var at = 0
            while (at < text.length) {
                val codePoint = text.codePointAt(at)
                val length = Character.charCount(codePoint)
                val kind = kind(codePoint)
                when {
                    kind == Kind.SEPARATOR -> close()
                    // Two hyphens are a typewriter's dash, and it joins nothing.
                    kind == Kind.HYPHEN && run.lastOrNull()?.kind == Kind.HYPHEN -> close()
                    else -> run += Mark(at, length, kind, codePoint)
                }
                at += length
            }
            close()
            return found.flatMap { divided(it, text) }
        }

        /** Whether a character can be a word by itself, which an accent cannot. */
        private fun isWordlike(codePoint: Int): Boolean = when (Character.getType(codePoint).toByte()) {
            Character.UPPERCASE_LETTER, Character.LOWERCASE_LETTER, Character.TITLECASE_LETTER, Character.MODIFIER_LETTER,
            Character.OTHER_LETTER, Character.DECIMAL_DIGIT_NUMBER, Character.LETTER_NUMBER, Character.OTHER_NUMBER,
            -> true
            else -> false
        }

        /**
         * The words inside a run of a script that writes none of the spaces
         * between them, as the system divides it: a Japanese sentence is one
         * run, and would otherwise be looked up whole.
         */
        private fun divided(span: Span, text: String): List<Span> {
            val run = text.substring(span.start, span.end)
            if (run.codePoints().noneMatch(::writesNoSpaces)) return listOf(span)
            val breaks = BreakIterator.getWordInstance()
            breaks.setText(run)
            val found = mutableListOf<Span>()
            var start = breaks.first()
            var end = breaks.next()
            while (end != BreakIterator.DONE) {
                if (run.substring(start, end).codePoints().anyMatch(::isWordlike)) found += Span(span.start + start, span.start + end)
                start = end
                end = breaks.next()
            }
            return found
        }

        /** Thai, Lao, Myanmar, Khmer, and the scripts of Chinese and Japanese. */
        private fun writesNoSpaces(codePoint: Int): Boolean = when (codePoint) {
            in 0x0E00..0x0EFF, in 0x1000..0x109F, in 0x1780..0x17FF, in 0x3040..0x30FF,
            in 0x3400..0x4DBF, in 0x4E00..0x9FFF, in 0xF900..0xFAFF, in 0x20000..0x3FFFF,
            -> true
            else -> false
        }

        /**
         * The pressed word, or the nearest to where the finger came down: a
         * press lands on the space or the comma after a word as easily as on
         * it.
         */
        private fun word(index: Int, words: List<Span>, length: Int): Span? {
            if (index !in 0 until length) return null
            // The first of two as near, which is the word before the space.
            return words.minByOrNull { if (index < it.start) it.start - index else maxOf(0, index - (it.end - 1)) }
        }

        /**
         * The whole selection, where it is a phrase: three words or fewer with
         * nothing but spaces between them. A comma, a full stop or a new
         * paragraph means the words were only next to each other.
         */
        private fun phrase(words: List<Span>, text: String): Span? {
            if (words.isEmpty() || words.size > LONGEST_PHRASE) return null
            val apart = words.zipWithNext().any { (word, next) ->
                text.substring(word.end, next.apostrophe ?: next.start).codePoints().anyMatch { !isSpace(it) && kind(it) != Kind.UNSEEN }
            }
            return if (apart) null else Span(words.first().start, words.last().end, words.first().apostrophe)
        }

        /** A space that does not end a line or a paragraph. */
        private fun isSpace(codePoint: Int): Boolean =
            codePoint == 0x09 || Character.getType(codePoint).toByte() == Character.SPACE_SEPARATOR

        // Candidates

        /**
         * A span as it stands, then without the number of a note, and then
         * without ’s, 's or a trailing apostrophe. "n’t" is no possessive:
         * "don’t" is asked for as it is written.
         *
         * Where an apostrophe stands before it, all of those with the
         * apostrophe come first: "’em" is short for "them", and "em" is a
         * printer's measure. No dictionary has "'jam", so an opening quotation
         * mark costs a question and the word is found all the same.
         */
        private fun candidates(span: Span, text: String, origin: Int): List<Candidate> {
            val raw = text.substring(span.start, span.end)
            fun forms(lengths: List<Int>, start: Int) = lengths.map { kept ->
                val end = span.start + kept
                Candidate(clean(text.substring(start, end)), TextRange(origin + start, end - start))
            }
            val lengths = lengths(raw)
            val apostrophe = span.apostrophe ?: return forms(lengths, span.start)
            // A straight mark at both ends is a word in quotation marks, and
            // "cause" in them is not short for "because".
            val isQuoted = text[apostrophe] == '\'' && raw.endsWith('\'')
            return forms(if (isQuoted) lengths.take(1) else lengths, apostrophe) + forms(lengths, span.start)
        }

        /**
         * How many UTF-16 units there are in a word as it stands, and in each
         * plainer form of it, plainest last.
         */
        private fun lengths(raw: String): List<Int> {
            val found = mutableListOf(raw.length)
            val endings = mutableListOf(::lengthWithoutNoteNumber, ::lengthWithoutPossessive)
            // Whichever ending is outermost goes first, and each goes once:
            // "lamp’s1" is "lamp’s" and then "lamp".
            while (true) {
                val word = raw.substring(0, found.last())
                val (ending, kept) = endings.firstNotNullOfOrNull { ending -> ending(word)?.let { ending to it } } ?: return found
                found += kept
                endings -= ending
            }
        }

        /**
         * How many UTF-16 units of a word are left without the number of a
         * note, or null where it has none. A note's number is raised on the
         * page and not in its text, where "lamps" and note 1 are "lamps1".
         *
         * Two letters at least before the digits, so that "F16" is left alone.
         * "mp3" is not, but is asked for whole before it is asked for without.
         */
        private fun lengthWithoutNoteNumber(raw: String): Int? {
            var end = raw.length
            fun dropUnseen() {
                while (end > 0 && kind(raw[end - 1].code) == Kind.UNSEEN) end -= 1
            }
            dropUnseen()
            val whole = end
            while (end > 0 && isNoteDigit(raw[end - 1])) end -= 1
            if (end == whole) return null
            dropUnseen()
            val rest = raw.substring(0, end).codePoints().toArray()
            if (rest.isEmpty() || kind(rest.last()).let { it != Kind.LETTER && it != Kind.APOSTROPHE }) return null
            val word = rest.takeLastWhile { kind(it) == Kind.LETTER || kind(it) == Kind.APOSTROPHE || kind(it) == Kind.UNSEEN }
            return end.takeIf { word.none(::isDigit) && word.count(::isWordlike) >= 2 }
        }

        /** The figures a note is numbered with: plain, or raised in the text itself. */
        private fun isNoteDigit(char: Char): Boolean = when (char.code) {
            in 0x30..0x39, 0xB2, 0xB3, 0xB9, 0x2070, in 0x2074..0x2079 -> true
            else -> false
        }

        private fun isDigit(codePoint: Int): Boolean = when (Character.getType(codePoint).toByte()) {
            Character.DECIMAL_DIGIT_NUMBER, Character.LETTER_NUMBER, Character.OTHER_NUMBER -> true
            else -> false
        }

        /**
         * How many UTF-16 units of a word are left without its possessive, or
         * null where it has none. Soft hyphens are stepped over: a book may
         * have one anywhere in the ending.
         */
        private fun lengthWithoutPossessive(raw: String): Int? {
            var end = raw.length
            fun dropUnseen() {
                while (end > 0 && kind(raw[end - 1].code) == Kind.UNSEEN) end -= 1
            }
            dropUnseen()
            if (end > 0 && (raw[end - 1] == 's' || raw[end - 1] == 'S')) {
                end -= 1
                dropUnseen()
            }
            if (end == 0 || kind(raw[end - 1].code) != Kind.APOSTROPHE) return null
            end -= 1
            dropUnseen()
            return end.takeIf { raw.substring(0, end).codePoints().anyMatch(::isWordlike) }
        }

        private fun clean(raw: String): String {
            val out = StringBuilder()
            raw.codePoints().forEach { codePoint ->
                when (kind(codePoint)) {
                    Kind.UNSEEN -> Unit
                    Kind.HYPHEN -> out.append('-')
                    Kind.SEPARATOR -> if (!out.endsWith(' ')) out.append(' ')
                    Kind.LETTER, Kind.APOSTROPHE -> out.appendCodePoint(codePoint)
                }
            }
            return Normalizer.normalize(out, Normalizer.Form.NFC)
        }
    }
}
