package com.benjaminissa.issareader.core.model

/**
 * A field of a book that a smart shelf can ask about, as the server has them in
 * `src/fields/registry.ts` (web-v3.0.1), with this app's words for each.
 */
data class ShelfField(
    /** The server's name for it. */
    val id: String,
    val name: String,
    val group: Group,
    val kind: Kind,
    val isCountable: Boolean = false,
    val isSortable: Boolean = false,
    /** The editions it can be asked of one at a time. */
    val formats: List<BookFormat> = emptyList(),
    /** What one of them is called when they are counted or compared: "author". */
    val noun: String = "",
    /** Chosen from what the library has, and not typed. */
    val isFromLibrary: Boolean = false,
) {
    sealed interface Kind {
        data object Text : Kind
        data class Number(val unit: Unit) : Kind
        data object Date : Kind

        /** A reading status, by the library's id for it. */
        data object Status : Kind

        /** People, tags, series or collections, by the library's ids. */
        data object Items : Kind
        data class Choice(val options: List<String>) : Kind
    }

    enum class Unit {
        COUNT, SECONDS, BYTES, STARS,

        /** 0...1, said as a percentage. */
        RATIO,

        /** 0...100. */
        PERCENT,
    }

    enum class Group(val title: String) {
        YOU("You"), BOOK("The book"), SIZE("Size and length"), DATES("Dates"), READ_ALONG("Read-along"),
    }

    // How it can be compared

    /**
     * The comparisons worth offering for this field, the likeliest first.
     */
    fun comparisons(counting: Boolean = false): List<ShelfComparison> {
        if (counting) return numbers
        return when (kind) {
            Kind.Text -> when {
                id == "search" -> listOf(ShelfComparison.CONTAINS)
                id == "review" -> listOf(ShelfComparison.IS_NOT_EMPTY, ShelfComparison.IS_EMPTY) + matches
                isFromLibrary -> listOf(ShelfComparison.IS_ANY_OF, ShelfComparison.IS_NONE_OF) + matches + known
                else -> matches + listOf(ShelfComparison.IS_ANY_OF, ShelfComparison.IS_NONE_OF) + known
            }
            is Kind.Number -> numbers + known
            // Not "on" or "not on", which the server takes and no book answers
            // to: it holds the day against the day and its hour. A rule that has
            // one keeps it.
            Kind.Date -> listOf(ShelfComparison.AFTER, ShelfComparison.BEFORE, ShelfComparison.BETWEEN) + known
            Kind.Status -> choices + known
            Kind.Items -> listOf(ShelfComparison.INCLUDES, ShelfComparison.INCLUDES_ALL, ShelfComparison.EXCLUDES) + known +
                if (isPeople) listOf(ShelfComparison.INTERSECTS) else emptyList()
            is Kind.Choice -> choices
        }
    }

    /**
     * Whether it names people, who can be one and the same in two parts: an
     * author who reads their own book.
     */
    val isPeople: Boolean get() = id in setOf("authors", "narrators", "translators", "creators")

    /** The role a person has here, as the server writes one. */
    val role: String?
        get() = when (id) {
            "authors" -> "aut"
            "narrators" -> "nrt"
            "translators" -> "trl"
            else -> null
        }

    /** The number fields another can be held against: those in the same unit. */
    val comparable: List<ShelfField> get() = if (kind is Kind.Number) all.filter { it.kind == kind && it.id != id } else emptyList()

    /** A first condition on this field, as sensible as can be guessed. */
    fun blank(): ShelfRule.Condition {
        fun of(comparison: ShelfComparison, value: ShelfValue? = null) = ShelfRule.Condition(id, comparison, value)
        return when (kind) {
            Kind.Text -> when {
                id == "review" -> of(ShelfComparison.IS_NOT_EMPTY)
                isFromLibrary -> of(ShelfComparison.IS_ANY_OF, ShelfValue.Items(emptyList()))
                else -> of(ShelfComparison.CONTAINS, ShelfValue.Text(""))
            }
            is Kind.Number -> {
                val (comparison, value) = when (kind.unit) {
                    Unit.COUNT -> if (id == "pageCount") ShelfComparison.GREATER_THAN to 300.0 else ShelfComparison.IS to 1.0
                    Unit.SECONDS -> ShelfComparison.LESS_THAN to 6 * 3600.0
                    Unit.BYTES -> ShelfComparison.GREATER_THAN to 100 * 1024 * 1024.0
                    Unit.STARS -> ShelfComparison.GREATER_OR_EQUAL to 4.0
                    Unit.RATIO -> ShelfComparison.GREATER_THAN to 0.5
                    Unit.PERCENT -> ShelfComparison.GREATER_OR_EQUAL to 90.0
                }
                of(comparison, ShelfValue.Number(value))
            }
            Kind.Date -> of(ShelfComparison.AFTER, ShelfValue.Text(""))
            Kind.Status -> of(ShelfComparison.IS, ShelfValue.Text(""))
            Kind.Items -> of(ShelfComparison.INCLUDES, ShelfValue.Items(emptyList()))
            is Kind.Choice -> of(ShelfComparison.IS, ShelfValue.Text(kind.options.first()))
        }
    }

    companion object {
        private val numbers = listOf(
            ShelfComparison.LESS_THAN, ShelfComparison.LESS_OR_EQUAL, ShelfComparison.GREATER_THAN,
            ShelfComparison.GREATER_OR_EQUAL, ShelfComparison.IS, ShelfComparison.IS_NOT, ShelfComparison.BETWEEN,
        )
        private val matches = listOf(
            ShelfComparison.CONTAINS, ShelfComparison.NOT_CONTAINS, ShelfComparison.IS, ShelfComparison.IS_NOT,
            ShelfComparison.STARTS_WITH, ShelfComparison.ENDS_WITH,
        )
        private val choices =
            listOf(ShelfComparison.IS, ShelfComparison.IS_NOT, ShelfComparison.IS_ANY_OF, ShelfComparison.IS_NONE_OF)
        private val known = listOf(ShelfComparison.IS_EMPTY, ShelfComparison.IS_NOT_EMPTY)

        val grades = AlignmentGrade.entries.map { it.letter }
        private val formatChoices = listOf(
            "ebook", "audiobook", "readaloud", "ebook-only", "audiobook-only", "readaloud-only",
            "missing-readaloud", "missing-files", "no-media",
        )

        val all: List<ShelfField> = listOf(
            ShelfField("status", "Status", Group.YOU, Kind.Status, isSortable = true),
            ShelfField("userRating", "Your rating", Group.YOU, Kind.Number(Unit.STARS), isSortable = true),
            ShelfField("review", "Your review", Group.YOU, Kind.Text),
            ShelfField("readingPosition", "How far you’ve read", Group.YOU, Kind.Number(Unit.RATIO)),
            ShelfField("lastRead", "Last read", Group.YOU, Kind.Date, isSortable = true),

            ShelfField("title", "Title", Group.BOOK, Kind.Text, isSortable = true),
            ShelfField("subtitle", "Subtitle", Group.BOOK, Kind.Text),
            ShelfField("authors", "Author", Group.BOOK, Kind.Items, isCountable = true, isSortable = true, noun = "author"),
            ShelfField("narrators", "Narrator", Group.BOOK, Kind.Items, isCountable = true, noun = "narrator"),
            ShelfField("translators", "Translator", Group.BOOK, Kind.Items, isCountable = true, noun = "translator"),
            ShelfField("creators", "Anyone credited", Group.BOOK, Kind.Items, isCountable = true, noun = "person credited"),
            ShelfField("series", "Series", Group.BOOK, Kind.Items, isCountable = true, noun = "series"),
            ShelfField("seriesPosition", "Number in its series", Group.BOOK, Kind.Number(Unit.COUNT), isSortable = true),
            ShelfField("tags", "Tags", Group.BOOK, Kind.Items, isCountable = true, noun = "tag"),
            ShelfField("collections", "Collections", Group.BOOK, Kind.Items, isCountable = true, noun = "collection"),
            ShelfField("language", "Language", Group.BOOK, Kind.Text, isSortable = true, isFromLibrary = true),
            ShelfField("description", "Description", Group.BOOK, Kind.Text),
            ShelfField(
                "identifiers", "Identifier", Group.BOOK, Kind.Text, isCountable = true, formats = listOf(BookFormat.EBOOK, BookFormat.AUDIOBOOK, BookFormat.READALOUD), noun = "identifier",
            ),
            ShelfField("search", "Anything about it", Group.BOOK, Kind.Text),

            ShelfField("format", "Editions", Group.SIZE, Kind.Choice(formatChoices)),
            ShelfField(
                "duration", "Length", Group.SIZE, Kind.Number(Unit.SECONDS), isSortable = true, formats = listOf(BookFormat.AUDIOBOOK, BookFormat.READALOUD),
            ),
            ShelfField(
                "pageCount", "Pages", Group.SIZE, Kind.Number(Unit.COUNT), isSortable = true, formats = listOf(BookFormat.EBOOK, BookFormat.READALOUD),
            ),
            ShelfField(
                "fileSize", "File size", Group.SIZE, Kind.Number(Unit.BYTES), isSortable = true, formats = listOf(BookFormat.EBOOK, BookFormat.AUDIOBOOK, BookFormat.READALOUD),
            ),

            ShelfField("createdAt", "Date added", Group.DATES, Kind.Date, isSortable = true),
            ShelfField("updatedAt", "Last changed", Group.DATES, Kind.Date, isSortable = true),
            ShelfField("publicationDate", "Date published", Group.DATES, Kind.Date, isSortable = true),
            ShelfField(
                "releaseDate", "Audiobook released", Group.DATES, Kind.Date, isSortable = true, formats = listOf(BookFormat.AUDIOBOOK, BookFormat.READALOUD),
            ),

            ShelfField("alignmentGrade", "Grade", Group.READ_ALONG, Kind.Choice(grades), isSortable = true),
            ShelfField("alignmentPreviousGrade", "Grade before the last try", Group.READ_ALONG, Kind.Choice(grades)),
            ShelfField(
                "alignmentSentenceCoverage", "Sentences matched", Group.READ_ALONG, Kind.Number(Unit.PERCENT), isSortable = true,
            ),
            ShelfField("alignmentAudioCoverage", "Audio matched", Group.READ_ALONG, Kind.Number(Unit.PERCENT), isSortable = true),
            ShelfField("alignmentConfidence", "Confidence", Group.READ_ALONG, Kind.Number(Unit.PERCENT), isSortable = true),
            ShelfField("alignedAt", "Date made", Group.READ_ALONG, Kind.Date, isSortable = true),
            ShelfField("alignedWith", "Made with", Group.READ_ALONG, Kind.Text, isFromLibrary = true),
            ShelfField("alignedByStorytellerVersion", "Made by version", Group.READ_ALONG, Kind.Text, isFromLibrary = true),
        )

        private val byId = all.associateBy { it.id }
        fun named(id: String): ShelfField? = byId[id]
    }
}

/** Rules worth one tap. */
data class ShelfQuickRule(val name: String, val condition: ShelfRule.Condition) {
    companion object {
        val all = listOf(
            ShelfQuickRule(
                "Rated 4 or more", ShelfRule.Condition("userRating", ShelfComparison.GREATER_OR_EQUAL, ShelfValue.Number(4.0)),
            ),
            ShelfQuickRule("Not rated yet", ShelfRule.Condition("userRating", ShelfComparison.IS_EMPTY)),
            ShelfQuickRule("You reviewed it", ShelfRule.Condition("review", ShelfComparison.IS_NOT_EMPTY)),
            ShelfQuickRule("Has a read-along", ShelfRule.Condition("format", ShelfComparison.IS, ShelfValue.Text("readaloud"))),
            ShelfQuickRule(
                "Over 300 pages", ShelfRule.Condition("pageCount", ShelfComparison.GREATER_THAN, ShelfValue.Number(300.0)),
            ),
            ShelfQuickRule(
                "Read by its author",
                ShelfRule.Condition(
                    "creators", ShelfComparison.INTERSECTS, ShelfValue.Reference(qualifier = "nrt"), qualifier = "aut",
                ),
            ),
        )
    }
}
