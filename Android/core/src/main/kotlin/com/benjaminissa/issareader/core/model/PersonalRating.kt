package com.benjaminissa.issareader.core.model

import com.benjaminissa.issareader.core.sync.StarRating
import java.text.NumberFormat
import kotlin.math.abs
import kotlin.math.floor
import kotlinx.serialization.KSerializer
import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import kotlinx.serialization.descriptors.SerialDescriptor
import kotlinx.serialization.descriptors.buildClassSerialDescriptor
import kotlinx.serialization.encoding.Decoder
import kotlinx.serialization.encoding.Encoder
import kotlinx.serialization.json.JsonDecoder
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonEncoder
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.doubleOrNull

/**
 * What a reader thinks of a book: their stars, a score for each of their own
 * categories, and a review. Theirs alone: no one else on the server sees it.
 *
 * The categories are Storyteller 3's. Storyteller 2 keeps the stars and the
 * review, and a book there never has any.
 */
@Serializable(with = PersonalRatingSerializer::class)
data class PersonalRating(
    /** 0...5, and not always a whole number: 3.x averages the category scores. */
    val rating: Double? = null,
    val review: String? = null,
    /**
     * Category id to 0...5. An id the reader's list no longer has is kept and
     * shown, or the score could never be taken away.
     */
    val dimensions: Map<String, Double>? = null,
) {
    /** The review, when there are words in it. */
    val words: String? get() = review?.takeIf { it.isNotBlank() }

    /** The scores that say something. No stars is no score. */
    val scores: Map<String, Double> get() = dimensions.orEmpty().filterValues { it > 0 }

    val isEmpty: Boolean get() = rating == null && words == null && scores.isEmpty()

    /** What the category scores come to, as the server works it out. */
    val average: Double? get() = average(scores)

    /** Whether the stars are what the scores come to, and so move with them. */
    val followsScores: Boolean
        get() {
            val average = average ?: return false
            return rating == null || abs(rating - average) < 0.005
        }

    /**
     * This, with other stars, or with none.
     *
     * Taking the stars away takes only them. Where there are category scores
     * there is always a figure, so they go back to saying it: the server holds
     * no score without stars, and would throw the scores away with them.
     */
    fun settingStars(stars: Double?): PersonalRating = copy(rating = stars?.let(StarRating::clamped) ?: average)

    @Serializable
    enum class Field {
        @SerialName("rating") RATING,
        @SerialName("review") REVIEW,
        @SerialName("dimensions") DIMENSIONS,
    }

    /**
     * Which parts differ from [other]. What is sent: a part the reader did not
     * touch is left as the server has it, which may be newer.
     */
    fun changes(from: PersonalRating): Set<Field> = buildSet {
        if (rating != from.rating) add(Field.RATING)
        if (words != from.words) add(Field.REVIEW)
        if (scores != from.scores) {
            // The server works the stars out from scores sent alone. Saying
            // both keeps the figure the reader saw.
            add(Field.DIMENSIONS)
            add(Field.RATING)
        }
    }

    companion object {
        fun average(scores: Map<String, Double>): Double? =
            if (scores.isEmpty()) null else floor(scores.values.sum() / scores.size * 100 + 0.5) / 100

        /** The stars as a figure: "4", "4.2", "4.25". */
        fun text(rating: Double): String = figure(rating, 2)

        internal fun figure(value: Double, digits: Int): String =
            NumberFormat.getNumberInstance().apply {
                minimumFractionDigits = 0
                maximumFractionDigits = digits
            }.format(value)
    }
}

/**
 * Reads leniently, because this comes inside every book of a 3.x catalogue: a
 * score of the wrong shape must not cost the reader the book.
 */
internal object PersonalRatingSerializer : LenientObject<PersonalRating>("PersonalRating") {
    override fun read(fields: JsonObject) = PersonalRating(
        rating = fields.number("rating")?.let(StarRating::clamped),
        review = fields.text("review"),
        dimensions = (fields["dimensions"] as? JsonObject)?.let { scores ->
            // One that is no number spoils the lot, as it does in Swift.
            if (scores.values.any { it !is JsonPrimitive || it.isString || it.doubleOrNull == null }) return@let null
            buildMap { for (id in scores.keys) scores.number(id)?.let(StarRating::clamped)?.let { put(id, it) } }
        },
    )

    override fun write(value: PersonalRating) = buildJsonObject {
        value.rating?.let { put("rating", jsonNumber(it)) }
        value.review?.let { put("review", JsonPrimitive(it)) }
        value.dimensions?.let { scores -> put("dimensions", JsonObject(scores.mapValues { jsonNumber(it.value) })) }
    }
}

/** A JSON object read by hand, where anything that does not fit is simply not there. */
internal abstract class LenientObject<T>(name: String) : KSerializer<T> {
    override val descriptor: SerialDescriptor = buildClassSerialDescriptor("issa.$name")

    abstract fun read(fields: JsonObject): T
    abstract fun write(value: T): JsonElement

    override fun deserialize(decoder: Decoder): T =
        read((decoder as JsonDecoder).decodeJsonElement() as? JsonObject ?: JsonObject(emptyMap()))

    override fun serialize(encoder: Encoder, value: T) = (encoder as JsonEncoder).encodeJsonElement(write(value))
}

internal fun JsonObject.text(key: String): String? = (this[key] as? JsonPrimitive)?.takeIf { it.isString }?.content
internal fun JsonObject.number(key: String): Double? =
    (this[key] as? JsonPrimitive)?.takeIf { !it.isString && it !is JsonNull }?.doubleOrNull

/** A whole number as one: "3", never "3.0". */
internal fun jsonNumber(value: Double): JsonPrimitive =
    if (value % 1.0 == 0.0 && abs(value) < 9e15) JsonPrimitive(value.toLong()) else JsonPrimitive(value)

/**
 * One of a reader's own categories, from `GET /api/v2/user/settings` on 3.x.
 * They are edited on Storyteller's website and not here.
 */
@Serializable
data class RatingDimension(val id: String, val label: String) {
    companion object {
        /** What the server uses for a reader who has not chosen their own. */
        val standard = listOf(
            RatingDimension("plot", "Plot"),
            RatingDimension("personal", "Personal"),
            RatingDimension("pleasure", "Pleasure"),
            RatingDimension("purpose", "Purpose"),
            RatingDimension("prose", "Prose"),
        )

        /**
         * The categories to show for a book: the reader's, and any it was
         * scored in since taken off their list.
         */
        fun shown(chosen: List<RatingDimension>?, scored: PersonalRating?): List<RatingDimension> {
            val list = chosen?.takeIf { it.isNotEmpty() } ?: standard
            val known = list.map { it.id }.toSet()
            return list + scored?.scores?.keys.orEmpty().filter { it !in known }.sorted().map { RatingDimension(it, it) }
        }
    }
}
