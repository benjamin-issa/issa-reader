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

/** One word the dictionary has, and what it means as each part of speech. */
data class DictionaryEntry(val word: String, val meanings: List<Meaning>) {
    data class Meaning(val part: PartOfSpeech, val definitions: List<String>)
}

/**
 * What a look-up found.
 *
 * @property candidate the word or phrase it is about: the one that has an
 *   entry, or the one to say has none.
 * @property entries the word's own entry and then its base form's, or empty.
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

    /** The first of a term's candidates that has an entry, with that entry. */
    suspend fun lookUp(term: LookUpTerm): DictionaryAnswer = withContext(dispatcher) {
        read { file ->
            term.candidates.firstNotNullOfOrNull { candidate ->
                entries(candidate.text, file).takeIf { it.isNotEmpty() }?.let { DictionaryAnswer(candidate, it) }
            }
        } ?: DictionaryAnswer(term.unanswered, emptyList())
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
            val key = spelling(text)
            if (key in functionWords) return emptyList()
            // As it is written, then as two words, then as one: "tea-party" is
            // in the dictionary as "tea party" and "to-day" as "today".
            val spellings = listOf(key, key.replace('-', ' '), key.replace("-", "")).distinct()
            return spellings.firstNotNullOfOrNull { spelling ->
                val own = file.record(spelling)?.takeIf { it.senses.isNotEmpty() }?.let { record ->
                    entry(if (spelling == key) text else record.written, record, record.senses.keys, file)
                }
                val bases = Inflection.bases(spelling, file)
                    // One entry for "leave", though "leaves" is both its
                    // plural and its present tense.
                    .groupBy({ it.second }, { it.first })
                    .mapNotNull { (base, parts) -> file.record(base)?.let { entry(it.written, it, parts, file) } }
                (listOfNotNull(own) + bases).takeIf { it.isNotEmpty() }
            }.orEmpty()
        }

        private fun entry(word: String, record: WordNetFile.Record, parts: Collection<PartOfSpeech>, file: WordNetFile) =
            DictionaryEntry(
                word,
                PartOfSpeech.entries.filter { it in parts }.mapNotNull { part ->
                    record.senses[part]?.let { senses -> DictionaryEntry.Meaning(part, senses.map(file::definition)) }
                },
            )

        /** A word as the file spells them: lower case, plain letters, straight apostrophes. */
        internal fun spelling(text: String): String {
            val plain = StringBuilder()
            for (letter in Normalizer.normalize(text, Normalizer.Form.NFKD).lowercase(Locale.ROOT)) {
                when (letter) {
                    '’' -> plain.append('\'')
                    'æ' -> plain.append("ae")
                    'œ' -> plain.append("oe")
                    'ø' -> plain.append('o')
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
                "throughout to toward towards under underneath until unto up upon via with within without " +
                // Conjunctions.
                "and but or nor so yet if because although though unless whereas while whilst whether when whenever where wherever lest " +
                // Auxiliaries.
                "be am is are was were been have has had having do does did doing will would shall should can could may might must " +
                "ought cannot hast hath hadst doth dost didst wast wert shalt wouldst shouldst couldst canst mayst " +
                // And the two of them run together.
                "'tis tis 'twas twas"
            ).split(' ').toSet()
    }
}
