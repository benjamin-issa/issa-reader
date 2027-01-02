package com.benjaminissa.issareader.core.model

import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable

/**
 * A reader's own shelf, which Storyteller 3 keeps for them and shows to no one
 * else.
 *
 * Two kinds. On one the reader puts books themselves. The other is given rules
 * and gathers what matches: a smart shelf.
 */
@Serializable
data class Shelf(
    val uuid: String,
    val name: String,
    val description: String? = null,
    /** The rules of a smart shelf, and null for one the reader fills. */
    val filter: ShelfRule? = null,
    /**
     * `createdAt`, `title` and the like, or `position` for the order the reader
     * put them in.
     */
    val orderBy: String? = null,
    val orderDirection: String? = null,
    val limitCount: Int? = null,
    /** One of [ShelfIcon]'s, chosen on the website. */
    val icon: String? = null,
    /** `#31983D`, chosen on the website. */
    val color: String? = null,
    @SerialName("books") private val entries: List<Entry> = emptyList(),
) {
    @Serializable
    data class Entry(val bookUuid: String, val position: Double? = null)

    /**
     * The books the reader put here, in their order. Empty for a smart shelf,
     * whose books are the server's answer.
     */
    val bookUuids: List<String>
        get() = entries.withIndex().sortedBy { it.value.position ?: it.index.toDouble() }.map { it.value.bookUuid }

    fun withBooks(uuids: List<String>): Shelf = copy(entries = uuids.mapIndexed { index, uuid -> Entry(uuid, index.toDouble()) })

    val isSmart: Boolean get() = filter != null

    /** The rules as one group, which is how they are shown and edited. */
    val rules: ShelfRule.Group
        get() = when (filter) {
            null -> ShelfRule.Group()
            is ShelfRule.Group -> filter
            else -> ShelfRule.Group(rules = listOf(filter))
        }

    companion object {
        fun of(uuid: String, name: String, books: List<String> = emptyList()): Shelf = Shelf(uuid, name).withBooks(books)

        /** The same name, and the same as another's but for capitals and spaces. */
        fun isSameName(one: String, other: String): Boolean = one.trim().equals(other.trim(), ignoreCase = true)
    }
}

/** How a smart shelf's books are ordered, and what each way is called. */
data class ShelfSort(val field: String, val descending: Boolean) {
    val direction: String get() = if (descending) "desc" else "asc"

    /** "Date added, newest first". */
    val title: String
        get() {
            val named = ShelfField.named(this.field) ?: return "The website’s order"
            // The server puts grades in order of merit: an S is its highest.
            if (this.field == "alignmentGrade") return "${named.name}, ${if (descending) "best first" else "worst first"}"
            val order = when (val kind = named.kind) {
                ShelfField.Kind.Date -> if (descending) "newest first" else "oldest first"
                is ShelfField.Kind.Number ->
                    if (kind.unit == ShelfField.Unit.SECONDS) (if (descending) "longest first" else "shortest first")
                    else if (descending) "highest first" else "lowest first"
                else -> if (descending) "Z to A" else "A to Z"
            }
            return "${named.name}, $order"
        }

    companion object {
        /** The server's own order for a shelf that names none. */
        val standard = ShelfSort("createdAt", true)

        fun of(shelf: Shelf) = ShelfSort(
            shelf.orderBy ?: standard.field, shelf.orderDirection?.let { it == "desc" } ?: standard.descending,
        )

        /**
         * The ways to offer. Both directions of what readers sort by, the one
         * more often wanted first.
         */
        val all: List<ShelfSort> = listOf(
            "createdAt", "title", "authors", "lastRead", "userRating", "duration", "pageCount", "publicationDate",
            "seriesPosition",
        ).flatMap { field ->
            val downFirst = field !in setOf("title", "authors", "seriesPosition")
            listOf(ShelfSort(field, downFirst), ShelfSort(field, !downFirst))
        }
    }
}

/**
 * The pictures a shelf can have on Storyteller's website, by the SF Symbol the
 * iPhone draws for each: this app's own icons are named after those.
 */
object ShelfIcon {
    /** The symbol for a shelf, by its own picture or by its kind. */
    fun symbol(shelf: Shelf): String =
        shelf.icon?.let { symbols[it] } ?: if (shelf.isSmart) "line.3.horizontal.decrease" else "books.vertical"

    val symbols: Map<String, String> = mapOf(
        "book" to "book",
        "book-open" to "book.pages",
        "bookmark" to "bookmark",
        "library" to "books.vertical",
        "notebook" to "note.text",
        "headphones" to "headphones",
        "music" to "music.note",
        "microphone" to "mic",
        "film" to "film",
        "camera" to "camera",
        "folder" to "folder",
        "archive" to "archivebox",
        "tag" to "tag",
        "list" to "list.bullet",
        "grid" to "square.grid.2x2",
        "layers" to "square.3.layers.3d",
        "leaf" to "leaf",
        "tree" to "tree",
        "flower" to "camera.macro",
        "sun" to "sun.max",
        "moon" to "moon",
        "cloud" to "cloud",
        "atom" to "atom",
        "flask" to "flask",
        "brain" to "brain",
        "graduation" to "graduationcap",
        "telescope" to "scope",
        "palette" to "paintpalette",
        "brush" to "paintbrush",
        "pen" to "pencil",
        "sparkles" to "sparkles",
        "globe" to "globe",
        "map" to "map",
        "compass" to "location.north.line",
        "plane" to "airplane",
        "mountain" to "mountain.2",
        "running" to "figure.run",
        "trophy" to "trophy",
        "target" to "target",
        "flame" to "flame",
        "coffee" to "cup.and.saucer",
        "apple" to "carrot",
        "wine" to "wineglass",
        "user" to "person",
        "users" to "person.2",
        "heart" to "heart",
        "message" to "bubble.left",
        "star" to "star",
        "lightning" to "bolt",
        "shield" to "shield",
        "crown" to "crown",
        "diamond" to "diamond",
        "infinity" to "infinity",
        "clock" to "clock",
        "calendar" to "calendar",
    )
}
