package com.benjaminissa.issareader.core.sync

import com.benjaminissa.issareader.core.model.PersonalRating
import com.benjaminissa.issareader.core.model.ReadAlongRequest
import com.benjaminissa.issareader.core.model.jsonNumber
import com.benjaminissa.issareader.core.networking.ApiClient
import com.benjaminissa.issareader.core.networking.Endpoint
import com.benjaminissa.issareader.core.networking.QueryItem
import com.benjaminissa.issareader.core.networking.StorytellerError
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.buildJsonObject

/**
 * Writes the per-user state a reader actually changes: reading status and
 * their own rating.
 *
 * Both are per-user rather than per-book — two people sharing a server keep
 * separate shelves and separate ratings.
 */
class LibraryMutationService(private val client: ApiClient) {
    // Reading status

    @Serializable
    internal data class StatusBody(val status: String)

    @Serializable
    internal data class BulkStatusBody(val books: List<String>, val status: String)

    /**
     * Moves a book to a status.
     *
     * Worth knowing: the server also moves status on its own whenever a reading
     * position is written — to "Reading" below 98% and "Read" at or above it.
     * A manual choice can therefore be overwritten by simply continuing to
     * read, which is usually what someone wants but is surprising if they have
     * just marked something "To read". 3.x skips a book with *no* status — its
     * update has no row to change — so the client makes that one move itself
     * ([StatusAdvance]), and not through this call: the app applies the
     * status it chose to the book and queues the write in [MutationQueue], and
     * [MutationDrain] sends it, as the same PUT this call makes, which inserts
     * the missing row.
     */
    suspend fun setStatus(statusUuid: String, bookUuid: String) {
        client.put(Endpoint.status(bookUuid), StatusBody(statusUuid), StatusBody.serializer())
    }

    /** Moves several books at once, for multi-select in the library. */
    suspend fun setStatus(statusUuid: String, bookUuids: List<String>) {
        if (bookUuids.isEmpty()) return
        client.put(Endpoint.bulkStatus, BulkStatusBody(bookUuids, statusUuid), BulkStatusBody.serializer())
    }

    // Rating

    /**
     * What is sent for a rating: the parts that changed, an empty one as `null`.
     *
     * The server leaves a part it is not sent as it is, so a tap on a star can
     * not undo a review written since on another device.
     */
    internal data class RatingBody(val values: PersonalRating, val fields: Set<PersonalRating.Field>) {
        val json: JsonObject
            get() = buildJsonObject {
                if (PersonalRating.Field.RATING in fields) put("rating", values.rating?.let(::jsonNumber) ?: JsonNull)
                if (PersonalRating.Field.REVIEW in fields) put("review", values.words?.let(::JsonPrimitive) ?: JsonNull)
                if (PersonalRating.Field.DIMENSIONS in fields) {
                    put("dimensions", values.scores.takeIf { it.isNotEmpty() }
                        ?.let { scores -> JsonObject(scores.mapValues { jsonNumber(it.value) }) } ?: JsonNull)
                }
            }

        /**
         * Whether it would say nothing but "take these away", which the server
         * answers with a 405.
         */
        val isAllNull: Boolean get() = json.values.all { it is JsonNull }
    }

    suspend fun rating(bookUuid: String): PersonalRating? = try {
        client.get(Endpoint.rating(bookUuid), PersonalRating.serializer())
    } catch (_: StorytellerError.NotFound) {
        // Unrated, which is not an error.
        null
    }

    /**
     * Sends the parts of this user's rating that changed.
     *
     * The server refuses a write that only takes something away (a 405), so
     * what it still holds is said again beside it, or, when that leaves
     * nothing, the whole of it is deleted. Clearing the stars used to go
     * straight to the delete, and took a review written on the website with
     * them.
     */
    internal suspend fun setRating(values: PersonalRating, fields: Set<PersonalRating.Field>, bookUuid: String) {
        if (fields.isEmpty()) return
        var body = RatingBody(values, fields)
        if (body.isAllNull) {
            val held = rating(bookUuid)
            body = when {
                // Nothing there to clear. Said all the same: a 404 can be from
                // something in front of the server, and only a delete it took
                // is proof the row is dealt with.
                held == null -> return clearRating(bookUuid)
                PersonalRating.Field.REVIEW !in fields && held.words != null ->
                    RatingBody(values.copy(review = held.words), fields + PersonalRating.Field.REVIEW)
                // Before the scores: said on their own, they would have the
                // server put their average over stars the reader chose.
                PersonalRating.Field.RATING !in fields && held.rating != null ->
                    RatingBody(values.copy(rating = held.rating), fields + PersonalRating.Field.RATING)
                // Sent without the stars, which the server then works out again.
                PersonalRating.Field.DIMENSIONS !in fields && held.scores.isNotEmpty() -> RatingBody(
                    values.copy(dimensions = held.scores),
                    fields + PersonalRating.Field.DIMENSIONS - PersonalRating.Field.RATING,
                )
                else -> return clearRating(bookUuid)
            }
        }
        client.put(Endpoint.rating(bookUuid), body.json, JsonObject.serializer())
    }

    suspend fun clearRating(bookUuid: String) {
        client.delete(Endpoint.rating(bookUuid))
    }

    // Making a read-along

    /**
     * Asks the server to make a book's read-along, or to make it again. It goes
     * in the server's queue, and the book says how it is getting on.
     */
    suspend fun makeReadAlong(request: ReadAlongRequest, bookUuid: String) {
        client.post(
            Endpoint.process(bookUuid), JsonObject(emptyMap()), JsonObject.serializer(),
            request.restart?.let { listOf(QueryItem("restart", it)) }.orEmpty(),
        )
    }

    /** Takes it out of the queue, or stops it part-way. */
    suspend fun stopReadAlong(bookUuid: String) {
        client.delete(Endpoint.process(bookUuid))
    }
}
