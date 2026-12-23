package com.benjaminissa.issareader.app.lookup

import android.content.Context
import com.benjaminissa.issareader.core.diagnostics.IssaLog
import com.benjaminissa.issareader.render.LookUpTerm
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import java.io.IOException
import java.text.Normalizer
import java.util.Locale
import java.util.zip.DataFormatException

/** One word the dictionary has, and what it means as each part of speech, the likeliest first. */
data class DictionaryEntry(val word: String, val meanings: List<Meaning>) {
    data class Meaning(val part: PartOfSpeech, val definitions: List<String>)
}

/**
 * What a look-up found.
 *
 * @property candidate the word or phrase it is about: the one that has an
 *   entry, or the one to say has none.
 * @property entries the word's own entries and its base form's, the likeliest
 *   first, or empty.
 */
data class DictionaryAnswer(val candidate: LookUpTerm.Candidate, val entries: List<DictionaryEntry>)

/**
 * The English dictionary the app carries: Open English WordNet 2026, in one
 * file (`Tools/scripts/make-english-dictionary.py`).
 *
 * Android has no dictionary of its own that an app can show, which is what the
 * iPhone and the Mac have and use. This one is read on the phone and sends
 * nothing.
 *
 * The file is opened for each look-up and closed after it; only its index is
 * kept. A file that cannot be read, or is damaged, has no entry for anything:
 * a missing definition is a disappointment and a crash is a lost page.
 */
class EnglishDictionary internal constructor(
    private val dispatcher: CoroutineDispatcher = Dispatchers.IO,
    private val open: () -> DictionaryBytes,
) {
    @Volatile private var index: WordNetIndex? = null

    /**
     * The first of a term's candidates that has an entry, with that entry.
     *
     * @param drawn whether the reader drew the selection, so that a phrase
     *   with no entry is answered for as they drew it.
     */
    suspend fun lookUp(term: LookUpTerm, drawn: Boolean = false): DictionaryAnswer = withContext(dispatcher) {
        read { file ->
            term.candidates.firstNotNullOfOrNull { candidate ->
                val entries = entries(candidate.text, file)
                when {
                    entries.isNotEmpty() -> DictionaryAnswer(candidate, entries)
                    // "’em" is not to be looked up again as "em".
                    spelling(candidate.text) in shortenedWords ->
                        DictionaryAnswer(if (drawn && term.selected != term.unanswered) term.selected else candidate, emptyList())
                    else -> null
                }
            }
        } ?: DictionaryAnswer(if (drawn) term.selected else term.unanswered, emptyList())
    }

    private fun <T> read(body: (WordNetFile) -> T?): T? = try {
        open().use { bytes -> body(WordNetFile(bytes, index ?: WordNetIndex.read(bytes).also { index = it })) }
    } catch (failure: IOException) {
        unreadable(failure)
    } catch (failure: DataFormatException) {
        unreadable(failure)
    } catch (failure: RuntimeException) {
        // A number read from damaged bytes: an index past an end, a buffer
        // asked for more than it has.
        unreadable(failure)
    }

    /** Never the word: what a reader looks up is theirs. */
    private fun unreadable(failure: Exception): Nothing? {
        IssaLog.warning("the dictionary could not be read", mapOf("error" to failure.javaClass.simpleName))
        return null
    }

    companion object {
        /** The dictionary in the app's assets. */
        fun bundled(context: Context): EnglishDictionary {
            val application = context.applicationContext
            return EnglishDictionary { DictionaryBytes.bundled(application) }
        }

        /**
         * Whether a book's words are ones an English dictionary can answer
         * for: the book says it is in English, or does not say. "chair" in a
         * French book is not something to sit on.
         *
         * A book should give the code, and some a hand has made give the name.
         */
        fun covers(language: String?): Boolean {
            val primary = language.orEmpty().trim().lowercase(Locale.ROOT).split('-', '_').first()
            return primary in setOf("", "en", "eng", "und") || primary.startsWith("english")
        }

        /** What the dictionary has for a word or a phrase as a book writes it. */
        private fun entries(text: String, file: WordNetFile): List<DictionaryEntry> {
            val page = letters(text)
            if (page.lowercase(Locale.ROOT).let { it in functionWords || it in shortenedWords }) return emptyList()
            // As it is written, then as two words, then as one: "tea-party" is
            // in the dictionary as "tea party" and "to-day" as "today". Last
            // as an old book writes a past tense: "call’d". "he’d" is not
            // "heed", nor "we’d" "weed".
            val past = page.takeIf { it.endsWith("'d", ignoreCase = true) }?.dropLast(2)?.takeIf { it.lowercase(Locale.ROOT) !in setOf("he", "i", "we") }
            for (spelling in listOfNotNull(page, page.replace('-', ' '), page.replace("-", ""), past?.plus("ed")).distinct()) {
                val found = spellings(spelling, file)
                if (found.isEmpty()) continue
                // One entry is headed as the page has the word, accents and
                // all: the one with its capitals, or with none.
                val written = found.map { it.written }
                val printed = when {
                    page in written -> page
                    page.lowercase(Locale.ROOT) in written -> page.lowercase(Locale.ROOT)
                    // "señor", which the file has only as "Senor".
                    page != text -> written.first().takeIf { it.equals(page, ignoreCase = true) }
                    else -> null
                }
                return found.map { entry(if (it.written == printed) text else it.written, it, file) }
            }
            return emptyList()
        }

        /**
         * What a word means and what its base form does, the likeliest first.
         *
         * WordNet has "CAT" for a way of taking X-rays beside "cat", and "Sat"
         * for Saturday where a page has "sat". The page says which it is: one
         * with capitals the page has not got comes last, and an abbreviation
         * not at all where the page is in lower case and there is something
         * else. Where the page has the capitals of one and there is one
         * without, WordNet's own order stands, or [plainFirst]: "March" is the
         * month first and "Father" is a parent.
         *
         * @param page the word in plain letters, with the page's capitals.
         */
        private fun spellings(page: String, file: WordNetFile): List<WordNetFile.Spelling> {
            val word = page.lowercase(Locale.ROOT)
            val record = file.record(word)
            val own = plainFirst(record, page)
            val bases = Inflection.bases(word, file)
                // One entry for "leave", though "leaves" is both its plural
                // and its present tense.
                .groupBy({ it.second }, { it.first })
                .flatMap { (base, parts) ->
                    val written = plainFirst(file.record(base), page)
                        .map { it.copy(senses = it.senses.filterKeys(parts::contains)) }.filter { it.senses.isNotEmpty() }
                    // A name keeps its capitals in every form: "axes" are not
                    // two of the Axis, while "londoners" can be nothing else.
                    written.filterNot(::hasCapitals).takeIf { page == word && it.isNotEmpty() } ?: written
                }
            val isForm = own.isNotEmpty() && when {
                // "shopping" is the noun as much as the verb.
                word.endsWith("ing") -> false
                record?.bases.orEmpty().isNotEmpty() -> isRareNoun(own.first(), bases)
                else -> isRarePlural(own.first(), bases)
            }
            val all = if (isForm) bases + own else own + bases
            val (meant, others) = all.partition { !hasCapitals(it) || hasCapitalsOf(page, it.written) }
            return if (meant.isEmpty() || page != word) meant + others else meant + others.filterNot(::isAbbreviation)
        }

        /**
         * The ways a word is written, in WordNet's order, or with the one that
         * has no capitals first where the page's are likelier to be something
         * else's. A word all in capitals says nothing about its own: "THE CAT
         * SAT". And one that is above all an adjective begins a sentence, or
         * stands in a name, oftener than it is a noun with a capital: "Same"
         * is seldom the Sami, nor "White" a person.
         */
        private fun plainFirst(record: WordNetFile.Record?, page: String): List<WordNetFile.Spelling> {
            val spellings = record?.spellings.orEmpty()
            val plain = spellings.firstOrNull { !hasCapitals(it) } ?: return spellings
            val part = inOrder(plain).first()
            val isDescribing = (part == PartOfSpeech.ADJECTIVE || part == PartOfSpeech.ADVERB) &&
                plain.senses.getValue(part).size > 2 && part !in spellings.first().senses
            return if (isDescribing || page.none(Char::isLowerCase)) spellings.sortedBy(::hasCapitals) else spellings
        }

        /**
         * Whether an irregular form is also a noun few readers will meet, which
         * comes after the word it is a form of: "sent" is a coin in Estonia,
         * "sang" a herb and "men" a workforce. "saw" and "rose" mean enough
         * of their own to come first.
         */
        private fun isRareNoun(own: WordNetFile.Spelling, bases: List<WordNetFile.Spelling>): Boolean {
            if (hasCapitals(own) || inOrder(own).first() != PartOfSpeech.NOUN || own.senses.values.sumOf { it.size } > 3) return false
            val nouns = own.senses.getValue(PartOfSpeech.NOUN).size
            return bases.any { base ->
                base.senses[PartOfSpeech.VERB].orEmpty().size > nouns || base.senses[PartOfSpeech.NOUN].orEmpty().size > 2 * nouns
            }
        }

        /**
         * The same for a plural with a meaning of its own beside a word of
         * many: "eyes" are an opinion, "hands" guardianship and "legs" staying
         * power, but on a page they are mostly two of each.
         */
        private fun isRarePlural(own: WordNetFile.Spelling, bases: List<WordNetFile.Spelling>): Boolean {
            if (hasCapitals(own) || own.senses.keys != setOf(PartOfSpeech.NOUN)) return false
            val nouns = own.senses.getValue(PartOfSpeech.NOUN).size
            return nouns <= 3 && bases.any { it.senses[PartOfSpeech.NOUN].orEmpty().size > 4 * nouns }
        }

        private fun hasCapitals(spelling: WordNetFile.Spelling): Boolean = spelling.written.any(Char::isUpperCase)

        /** Whether the page has the capitals of [written], as far as the shorter of the two goes: "Poles" has those of "Pole". */
        private fun hasCapitalsOf(page: String, written: String): Boolean =
            page.zip(written).all { (printed, letter) -> printed.isUpperCase() == letter.isUpperCase() }

        /** A capital after another letter, as in "CAT" and "PhD". */
        private fun isAbbreviation(spelling: WordNetFile.Spelling): Boolean =
            spelling.written.zipWithNext().any { (before, letter) -> before.isLetter() && letter.isUpperCase() }

        /**
         * A word's parts of speech, the one it is likeliest to be first: the
         * one with most meanings, since a word gathers them in use. "go" is
         * something to do before it is a turn at a game. WordNet divides verbs
         * finer than the rest, so a verb's count for half.
         */
        private fun inOrder(spelling: WordNetFile.Spelling): List<PartOfSpeech> =
            spelling.senses.keys.sortedByDescending { part -> spelling.senses.getValue(part).size * if (part == PartOfSpeech.VERB) 1 else 2 }

        private fun entry(word: String, spelling: WordNetFile.Spelling, file: WordNetFile) = DictionaryEntry(
            word,
            inOrder(spelling).map { part -> DictionaryEntry.Meaning(part, spelling.senses.getValue(part).map(file::definition)) },
        )

        /** A word as the file spells them: lower case, plain letters, straight apostrophes. */
        internal fun spelling(text: String): String = letters(text).lowercase(Locale.ROOT)

        /** A word in plain letters and straight apostrophes, with its capitals. */
        private fun letters(text: String): String {
            val plain = StringBuilder()
            for (letter in Normalizer.normalize(text, Normalizer.Form.NFKD)) {
                when (letter) {
                    '’' -> plain.append('\'')
                    'æ' -> plain.append("ae")
                    'Æ' -> plain.append("Ae")
                    'œ' -> plain.append("oe")
                    'Œ' -> plain.append("Oe")
                    'ø' -> plain.append('o')
                    'Ø' -> plain.append('O')
                    'ß' -> plain.append("ss")
                    else -> if (Character.getType(letter).toByte() != Character.NON_SPACING_MARK) plain.append(letter)
                }
            }
            return plain.toString()
        }

        /**
         * The words that hold a sentence together, which WordNet leaves out:
         * it has only nouns, verbs, adjectives and adverbs. Where it has one
         * of these it means something else, and "he" as helium, "it" as
         * information technology or "can" as a tin is worse than no answer.
         *
         * Not every pronoun, preposition and auxiliary there is. A word that
         * is as often a noun, a verb or an adjective ("mine", "like", "past",
         * "round", "being", "need") has its own meaning in the dictionary, and
         * so has one a reader may not know ("whence", "betwixt", "nigh").
         */
        private val functionWords: Set<String> = (
            // Pronouns.
            "i me my myself we us our ours ourselves you your yours yourself yourselves he him his himself " +
                "she her hers herself it its itself they them their theirs themselves thee thou thy thine thyself ye " +
                "this that these those who whom whose which what whoever whomever whatever whichever whosoever whatsoever " +
                "anybody anyone anything everybody everyone everything nobody none nothing somebody someone something oneself " +
                // Articles.
                "a an the " +
                // Prepositions.
                "about above across after against along alongside amid amidst among amongst around as at before behind below " +
                "beneath beside between beyond by down during for from in into of off on onto out over per since than through " +
                "throughout till to toward towards under underneath until unto up upon via with within without despite except " +
                // Conjunctions.
                "and but or nor so yet if because although though tho unless whereas while whilst whether when whenever where wherever lest " +
                // Auxiliaries.
                "be am is are was were been have has had having do does did doing will would shall should can could may might must " +
                "ought cannot hast hath hadst doth dost didst wast wert shalt wouldst shouldst couldst canst mayst " +
                // Two of them run together.
                "tis twas " +
                // And the sounds people make: "er" is not erbium, nor "ha" an
                // astronomer's angle.
                "er ha hm ho"
            ).split(' ').toSet()

        /**
         * The words written short with an apostrophe before them, which have
         * no entry either. Without the apostrophe they are other words: "em"
         * is a printer's measure and "cause" a reason, so they are not asked
         * for without it. One that is still the same word, like "’prentice",
         * is.
         */
        private val shortenedWords: Set<String> = (
            "'em 'er 'im 'is 'e 'un 'uns 'tis 'twas 'twere 'twill 'twould 'cause 'cos 'coz 'bout 'til 'till " +
                "'gainst 'mongst 'neath 'pon 'twixt 'cept 'ad 'as 'ave 'n 'n' " +
                // The ends of "it’s" and "I’ll", printed apart from them.
                "'s 't 'd 'm 'll 're 've"
            ).split(' ').toSet()
    }
}
