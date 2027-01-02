package com.benjaminissa.issareader.core.model

import kotlinx.serialization.Serializable

/**
 * What a reader thinks of a book, while they are saying it.
 *
 * Where there are category scores the stars are their average, and move with
 * them, until the reader taps a star of their own.
 */
@Serializable
data class RatingDraft(
    val original: PersonalRating,
    val value: PersonalRating,
    /** The reader has said the stars themselves, and they do not move. */
    private val isOwn: Boolean,
) {
    constructor(original: PersonalRating?) : this(
        original ?: PersonalRating(), original ?: PersonalRating(), original?.rating != null && !original.followsScores,
    )

    val stars: Double? get() = value.rating
    val isChanged: Boolean get() = value.changes(original).isNotEmpty()

    /**
     * The rating as it is by now, with what the reader changed here put on it.
     *
     * A review written on the website can arrive while this is open. Saving the
     * draft whole would put back what it opened with over what came since.
     */
    fun applied(current: PersonalRating?): PersonalRating {
        var result = current ?: PersonalRating()
        if (value.words != original.words) result = result.copy(review = value.review)
        val (scored, before) = value.scores to original.scores
        if (scored != before) {
            val scores = result.scores.toMutableMap()
            for (id in scored.keys + before.keys) {
                if (scored[id] == before[id]) continue
                val score = scored[id]
                if (score == null) scores.remove(id) else scores[id] = score
            }
            result = result.copy(dimensions = scores.takeIf { it.isNotEmpty() })
        }
        return when {
            isOwn -> if (value.rating != original.rating) result.copy(rating = value.rating) else result
            value.rating != original.rating || scored != before -> result.copy(rating = result.average)
            else -> result
        }
    }

    fun withReview(text: String): RatingDraft = copy(value = value.copy(review = text))

    /**
     * Taps a star. The one already tapped is taken away, and the stars go back
     * to saying what the scores come to.
     */
    fun tappingStar(star: Int): RatingDraft {
        val clears = isOwn && value.rating == star.toDouble()
        return copy(value = value.settingStars(star.toDouble().takeIf { !clears }), isOwn = !clears)
    }

    /** Scores a category, or takes the score away when it is the one there. */
    fun tappingScore(star: Int, id: String): RatingDraft {
        val scores = value.dimensions.orEmpty()
        val scored = value.copy(dimensions = if (scores[id] == star.toDouble()) scores - id else scores + (id to star.toDouble()))
        return copy(value = if (isOwn) scored else scored.copy(rating = scored.average))
    }

    fun score(id: String): Double? = value.scores[id]

    /** "Use that": the average, in place of the reader's own stars. */
    fun usingAverage(): RatingDraft = copy(value = value.copy(rating = value.average), isOwn = false)

    sealed interface Note {
        data class Average(val text: String) : Note
        data class Own(val stars: String, val average: String) : Note
    }

    /** What is said under the stars. Nothing where there are no scores. */
    val note: Note?
        get() {
            val average = value.average ?: return null
            val stars = PersonalRating.text(value.rating ?: return null)
            return if (isOwn && !value.followsScores) Note.Own(stars, PersonalRating.text(average)) else Note.Average(stars)
        }
}
