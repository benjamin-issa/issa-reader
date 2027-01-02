package com.benjaminissa.issareader.core.model

import com.benjaminissa.issareader.core.model.ShelfWords.NameKind

/**
 * What the things a rule names by id are called, and which there are to choose
 * from: this library's people, tags, series, collections and statuses, and the
 * reader's own rating categories.
 */
class LibraryNames(books: List<Book>, statuses: List<Status> = emptyList(), dimensions: List<RatingDimension>? = null) {
    data class Option(val id: String, val name: String)

    private val names = NameKind.entries.associateWith { mutableMapOf<String, String>() }

    /**
     * People by what they do: a library's editors are no use in a list of its
     * narrators.
     */
    private val people = mutableMapOf<String, MutableSet<String>>()
    private val values = mutableMapOf<String, MutableSet<String>>()

    /**
     * The books' own where the server's list has not come: a rule about a status
     * is not about one that has gone.
     */
    private val statuses = statuses.ifEmpty { books.mapNotNull { it.status } }.distinctBy { it.uuid }
        .map { Option(it.uuid, it.displayName) }

    /** The reader's rating categories, for a rule about one. */
    val ratingDimensions: List<Option> = (dimensions ?: RatingDimension.standard).map { Option(it.id, it.label) }

    init {
        fun name(kind: NameKind, id: String, name: String) {
            names.getValue(kind)[id] = name
        }
        fun person(creator: Creator, role: String?) {
            name(NameKind.PERSON, creator.uuid, creator.name)
            role?.let { people.getOrPut(it) { mutableSetOf() }.add(creator.uuid) }
        }
        for (book in books) {
            for (tag in book.tags) name(NameKind.TAG, tag.uuid, tag.name)
            for (series in book.series) name(NameKind.SERIES, series.uuid, series.name)
            for (collection in book.collections) name(NameKind.COLLECTION, collection.uuid, collection.name)
            for (author in book.authors) person(author, "authors")
            for (narrator in book.narrators) person(narrator, "narrators")
            for (creator in book.creators) person(creator, "translators".takeIf { creator.role == "trl" })
            for (identifier in book.identifiers) identifier.uuid?.let { name(NameKind.IDENTIFIER, it, identifier.label) }
            for ((field, value) in listOf(
                "language" to book.language, "alignedWith" to book.alignedWith,
                "alignedByStorytellerVersion" to book.alignedByStorytellerVersion,
            )) {
                if (!value.isNullOrEmpty()) values.getOrPut(field) { mutableSetOf() }.add(value)
            }
        }
    }

    fun name(kind: NameKind, id: String): String? = when (kind) {
        NameKind.STATUS -> statuses.firstOrNull { it.id == id }?.name
        NameKind.RATING_DIMENSION -> ratingDimensions.firstOrNull { it.id == id }?.name
        else -> names.getValue(kind)[id]
    }

    /** Everything there is to choose from for a field, in the order to show it. */
    fun options(field: ShelfField): List<Option> = when (val kind = field.kind) {
        ShelfField.Kind.Status -> statuses
        is ShelfField.Kind.Choice -> kind.options.map { Option(it, ShelfWords.option(it, field)) }
        ShelfField.Kind.Items -> {
            val all = ShelfWords.nameKind(field)?.let(names::getValue).orEmpty()
            val mine = people[field.id].orEmpty()
            sorted(if (field.isPeople && field.id != "creators") all.filterKeys { it in mine } else all)
        }
        ShelfField.Kind.Text -> values[field.id].orEmpty().sorted().map { Option(it, it) }
        is ShelfField.Kind.Number, ShelfField.Kind.Date -> emptyList()
    }

    /** The library's series, or its kinds of identifier, for a rule about one of them. */
    fun all(kind: NameKind): List<Option> = sorted(names.getValue(kind))

    private fun sorted(names: Map<String, String>): List<Option> =
        names.map { Option(it.key, it.value) }.sortedWith(compareBy({ it.name.lowercase() }, { it.id }))

    val words: ShelfWords get() = ShelfWords(::name)
}
