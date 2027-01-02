package com.benjaminissa.issareader.core.sync

import com.benjaminissa.issareader.core.IssaJson
import com.benjaminissa.issareader.core.diagnostics.IssaLog
import com.benjaminissa.issareader.core.model.Book
import com.benjaminissa.issareader.core.model.Shelf
import com.benjaminissa.issareader.core.model.ShelfComparison
import com.benjaminissa.issareader.core.model.ShelfRule
import com.benjaminissa.issareader.core.model.ShelfSort
import com.benjaminissa.issareader.core.model.ShelfValue
import com.benjaminissa.issareader.core.networking.ApiClient
import com.benjaminissa.issareader.core.networking.Endpoint
import com.benjaminissa.issareader.core.networking.QueryItem
import com.benjaminissa.issareader.core.networking.StorytellerError
import kotlinx.serialization.Serializable
import kotlinx.serialization.SerializationException
import kotlinx.serialization.builtins.ListSerializer
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.buildJsonObject
import java.util.Locale

/** A reader's shelves on a Storyteller 3 server. */
class ShelfService(private val client: ApiClient) {
    /**
     * Every shelf this user keeps.
     *
     * One that cannot be read is left out and the rest still come, for the
     * reason a book is (`LibraryService.catalogue`).
     *
     * @return null from a server that has no shelves.
     */
    suspend fun all(): List<Shelf>? = try {
        val rows = client.get(Endpoint.V3.shelves, ListSerializer(JsonElement.serializer()))
        val shelves = rows.mapNotNull { row ->
            try {
                IssaJson.decodeFromJsonElement(Shelf.serializer(), row)
            } catch (_: IllegalArgumentException) {
                null
            }
        }
        if (shelves.size < rows.size) {
            IssaLog.warning("shelves left out: could not be read", mapOf("count" to (rows.size - shelves.size).toString()))
        }
        shelves
    } catch (_: StorytellerError.NotFound) {
        null
    }

    suspend fun shelf(uuid: String): Shelf = client.get(Endpoint.V3.shelf(uuid), Shelf.serializer())

    /** The uuids of the books on a shelf, in its order: all of them, or the first few. */
    suspend fun books(uuid: String, first: Int? = null): List<String> =
        client.get(Endpoint.V3.shelfBooks(uuid), named, first?.let { listOf(QueryItem("limit", it.toString())) }.orEmpty())
            .mapNotNull { it.uuid }

    /** How many books each shelf holds, by uuid. One answer for all of them. */
    suspend fun counts(): Map<String, Int> = client.get(Endpoint.V3.libraryCounts, Counts.serializer()).shelves

    /**
     * Whether a smart shelf holds a book.
     *
     * The shelf is asked for the books of this one's title, and not for all it
     * holds. Except a shelf that keeps to so many: a book can match its rules
     * and still come after the last it has room for. And except a title with a
     * capital outside A to Z, which the server's two ways of making small letters
     * leave unlike itself.
     */
    internal suspend fun holds(book: Book, shelf: Shelf): Boolean {
        val small = book.title.map { if (it in 'A'..'Z') it + 32 else it }.joinToString("")
        if (shelf.limitCount != null || small != book.title.lowercase(Locale.ROOT)) return book.uuid in books(shelf.uuid)
        val title = ShelfRule.Condition("title", ShelfComparison.IS, ShelfValue.Text(book.title))
        val query = listOf(QueryItem("filter", title.json.toString()), QueryItem("limit", "100"))
        return client.get(Endpoint.V3.shelfBooks(shelf.uuid), named, query).any { it.uuid == book.uuid }
    }

    /** What rules would gather if they were saved. */
    data class Preview(
        val bookUuids: List<String>,
        /** More match than were asked for. */
        val hasMore: Boolean,
    ) {
        /** "9 books match". */
        val words: String
            get() = when {
                hasMore -> "More than ${bookUuids.size} books match"
                bookUuids.isEmpty() -> "No books match"
                bookUuids.size == 1 -> "1 book matches"
                else -> "${bookUuids.size} books match"
            }
    }

    /**
     * @param limit how many to ask for. The server answers with whole books and
     *   has no way to be asked only how many, and this is asked again with
     *   every change to a rule.
     */
    suspend fun preview(shelf: Shelf, limit: Int = 200): Preview {
        val sort = ShelfSort.of(shelf)
        // A shelf that keeps to so many never holds more.
        val most = minOf(shelf.limitCount ?: limit, limit)
        val body = buildJsonObject {
            put("filter", shelf.rules.json)
            put("orderBy", JsonPrimitive(sort.field))
            put("orderDirection", JsonPrimitive(sort.direction))
            put("limit", JsonPrimitive(most + 1))
        }
        val found = decode(named, client.post(Endpoint.V3.shelfPreview, body, JsonObject.serializer())).mapNotNull { it.uuid }
        return Preview(found.take(most), found.size > most && (shelf.limitCount == null || shelf.limitCount > limit))
    }

    // Changes
    //
    // Only what is given is sent. A name left out is a name left alone, and so
    // are the picture and the colour, which are chosen on the website.

    /** Makes a shelf the reader fills, with these books to begin with. */
    suspend fun create(name: String, books: List<String>): Shelf =
        send(null, change(name = name, books = books, order = ShelfSort("position", false) to null))

    /** Makes a smart shelf. */
    suspend fun createSmart(shelf: Shelf): Shelf =
        send(null, change(name = shelf.name, rules = shelf.rules, order = ShelfSort.of(shelf) to shelf.limitCount))

    suspend fun rename(uuid: String, name: String): Shelf = send(uuid, change(name = name))

    /**
     * Saves what was changed of a smart shelf's rules, order and limit. What was
     * not is left as the server has it: the rules may have been changed on the
     * website since this device last asked for them.
     */
    suspend fun saveRules(shelf: Shelf, original: Shelf): Shelf {
        val order = ShelfSort.of(shelf) to shelf.limitCount
        val change = change(
            rules = shelf.rules.takeIf { it != original.rules },
            order = order.takeIf { it != ShelfSort.of(original) to original.limitCount },
        )
        return if (change.isEmpty()) this.shelf(shelf.uuid) else send(shelf.uuid, change)
    }

    /**
     * Puts books on a shelf the reader fills, or takes them off.
     *
     * The server takes the whole list and nothing less, so the shelf is read
     * again first: one changed on another device since keeps what was done there.
     */
    suspend fun put(bookUuids: List<String>, isOn: Boolean, uuid: String): Shelf {
        val now = shelf(uuid)
        val books = if (isOn) now.bookUuids + bookUuids.filter { it !in now.bookUuids } else now.bookUuids - bookUuids.toSet()
        if (books == now.bookUuids) return now
        return send(uuid, change(books = books))
    }

    suspend fun delete(uuid: String) {
        client.delete(Endpoint.V3.shelf(uuid))
    }

    private fun change(
        name: String? = null, rules: ShelfRule.Group? = null, books: List<String>? = null, order: Pair<ShelfSort, Int?>? = null,
    ): JsonObject = buildJsonObject {
        name?.let { put("name", JsonPrimitive(it)) }
        rules?.let { put("filter", it.json) }
        books?.let { put("books", JsonArray(it.map(::JsonPrimitive))) }
        order?.let { (sort, limit) ->
            put("orderBy", JsonPrimitive(sort.field))
            put("orderDirection", JsonPrimitive(sort.direction))
            put("limitCount", limit?.let(::JsonPrimitive) ?: JsonNull)
        }
    }

    private suspend fun send(uuid: String?, change: JsonObject): Shelf = decode(
        Shelf.serializer(),
        if (uuid != null) {
            client.put(Endpoint.V3.shelf(uuid), change, JsonObject.serializer())
        } else {
            client.post(Endpoint.V3.shelves, change, JsonObject.serializer())
        },
    )

    private fun <T> decode(serializer: kotlinx.serialization.DeserializationStrategy<T>, data: ByteArray): T = try {
        IssaJson.decodeFromString(serializer, data.decodeToString())
    } catch (error: SerializationException) {
        throw StorytellerError.Decoding(error.toString())
    }

    @Serializable
    private data class Named(val uuid: String? = null)

    @Serializable
    private data class Counts(val shelves: Map<String, Int> = emptyMap())

    private companion object {
        val named = ListSerializer(Named.serializer())
    }
}
