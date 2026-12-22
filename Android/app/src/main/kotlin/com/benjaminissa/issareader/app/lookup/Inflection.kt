package com.benjaminissa.issareader.app.lookup

/**
 * The words another word is a form of: "ran" is "run", "mice" is "mouse".
 *
 * WordNet lists the irregular ones, and the rest follow from their endings.
 * Nothing is guessed at that the dictionary does not have as that part of
 * speech, so a wrong ending finds nothing rather than a wrong word.
 */
internal object Inflection {
    /** Each base form of a word or a phrase, with the part of speech it is a form of. */
    fun bases(word: String, file: WordNetFile): List<Pair<PartOfSpeech, String>> {
        val space = word.indexOf(' ')
        if (space < 0) return PartOfSpeech.entries.flatMap { part -> bases(word, part, file).map { part to it } }
        // A phrase changes at one end: "ice creams" and "looked up".
        val phrases = bases(word.substring(word.lastIndexOf(' ') + 1), PartOfSpeech.NOUN, file)
            .map { PartOfSpeech.NOUN to word.substring(0, word.lastIndexOf(' ') + 1) + it } +
            bases(word.substring(0, space), PartOfSpeech.VERB, file).map { PartOfSpeech.VERB to it + word.substring(space) }
        return phrases.filter { (part, phrase) -> file.has(phrase, part) }
    }

    private fun bases(word: String, part: PartOfSpeech, file: WordNetFile): List<String> {
        if (word in notForms) return emptyList()
        val record = file.record(word)
        val irregular = record?.bases?.filter { it.first == part }?.map { it.second }.orEmpty()
        if (irregular.isNotEmpty()) return irregular
        val own = record?.parts.orEmpty()
        val shortest = when {
            own.isEmpty() -> 2
            // A word of its own that ends like a form of another: "alas" is
            // not two of anything, "seed" is not the past of "see", "forest"
            // is not the most fore. A longer base is safer to believe:
            // "stranger" is a noun, and more strange, and "agreed" is the past
            // of "agree".
            part == PartOfSpeech.NOUN && PartOfSpeech.NOUN !in own -> return emptyList()
            part == PartOfSpeech.VERB && word.endsWith("eed") -> 4
            // No word of its own but "going" and "being" ends in "-ing" after
            // a verb of two letters.
            part == PartOfSpeech.VERB && word.endsWith("ing") -> 2
            part == PartOfSpeech.ADJECTIVE -> 5
            else -> 3
        }
        return listOfNotNull(regular(word, part).firstOrNull { it.length >= shortest && file.has(it, part) })
    }

    /**
     * The words that are spelled like a form of another and are not one to a
     * reader: an evening levels nothing, a species is not a coin, and cola is
     * not two colons.
     */
    private val notForms = setOf("cola", "corps", "dive", "evening", "genus", "offer", "offing", "shilling", "species")

    /** The words a regular ending could have been added to, likeliest first. */
    private fun regular(word: String, part: PartOfSpeech): List<String> = when (part) {
        // "amen" is not two of an "aman".
        PartOfSpeech.NOUN -> if (word.endsWith("men") && word.length > 4) listOf(word.dropLast(2) + "an") else withoutS(word)
        PartOfSpeech.VERB -> when {
            word.endsWith("ied") -> listOf(word.dropLast(1), word.dropLast(3) + "y")
            word.endsWith("eed") -> listOf(word.dropLast(1))
            word.endsWith("ed") -> stems(word.dropLast(2))
            word.endsWith("ing") -> stems(word.dropLast(3))
            else -> withoutS(word)
        }
        PartOfSpeech.ADJECTIVE -> when {
            word.endsWith("ier") -> listOf(word.dropLast(3) + "y")
            word.endsWith("iest") -> listOf(word.dropLast(4) + "y")
            word.endsWith("er") -> compared(word.dropLast(2))
            word.endsWith("est") -> compared(word.dropLast(3))
            else -> emptyList()
        }
        PartOfSpeech.ADVERB -> emptyList()
    }

    /** "hopes", "cries", "boxes". */
    private fun withoutS(word: String): List<String> {
        if (!word.endsWith("s") || word.endsWith("ss")) return emptyList()
        return buildList {
            add(word.dropLast(1))
            if (word.endsWith("ies")) add(word.dropLast(3) + "y")
            if (endsInHiss.any(word::endsWith)) add(word.dropLast(2))
        }
    }

    private val endsInHiss = listOf("ses", "xes", "zes", "ches", "shes", "oes")

    /**
     * What a stem was before "-ed" or "-ing" was added to it.
     *
     * One short vowel and one consonant double before the ending ("hopping"),
     * so a stem that ends so and is not doubled has lost an "e": "hoping" is
     * "hope". In a longer word the consonant need not double ("visiting"), so
     * there it is only the likelier of the two.
     */
    private fun stems(stem: String): List<String> {
        if (stem.length < 2) return emptyList()
        val last = stem.last()
        val lostAnE = last !in "aeiouwxy" && stem[stem.length - 2] in "aeiouy" && (stem.length == 2 || stem[stem.length - 3] !in "aeiou")
        return when {
            lostAnE && stem.dropLast(2).none { it in "aeiouy" } -> listOf(stem + "e")
            lostAnE -> listOf(stem + "e", stem)
            stem.length > 2 && last == stem[stem.length - 2] -> listOf(stem, stem + "e", stem.dropLast(1))
            else -> listOf(stem, stem + "e")
        }
    }

    /**
     * The same for "-er" and "-est", but that no adjective with a double
     * letter has lost an "e" as well: "matter" is not more matte.
     */
    private fun compared(stem: String): List<String> =
        if (stem.length > 2 && stem.last() == stem[stem.length - 2]) listOf(stem, stem.dropLast(1)) else stems(stem)

    private fun WordNetFile.has(word: String, part: PartOfSpeech): Boolean = record(word)?.parts.orEmpty().contains(part)
}
