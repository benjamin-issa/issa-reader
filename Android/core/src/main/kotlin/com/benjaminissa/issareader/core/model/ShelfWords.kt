package com.benjaminissa.issareader.core.model

import java.time.LocalDate
import java.time.format.DateTimeFormatter
import java.time.format.FormatStyle
import kotlin.math.roundToLong

/**
 * Says a smart shelf's rules in words.
 *
 * "Length" and "is less than 6 hours" on a row; the two together where a whole
 * group is one line.
 */
class ShelfWords(
    /**
     * What the library calls something a rule knows by its id: a person, a tag,
     * a status, a category of the reader's. Null when it has gone.
     */
    private val names: (NameKind, String) -> String?,
) {
    enum class NameKind { STATUS, TAG, SERIES, COLLECTION, PERSON, RATING_DIMENSION, IDENTIFIER }

    // A rule

    /** "Length", or "Number of authors", or "Your rating for Prose". */
    fun subject(condition: ShelfRule.Condition): String {
        val field = ShelfField.named(condition.field) ?: return condition.field
        var words = if (condition.counts) "Number of ${plural(field.noun)}" else field.name
        condition.qualifier?.let { qualifier ->
            when (condition.field) {
                "userRating" -> words += " for ${names(NameKind.RATING_DIMENSION, qualifier) ?: qualifier}"
                "seriesPosition" -> words = "Number in ${names(NameKind.SERIES, qualifier) ?: "a series"}"
                "identifiers" -> words = names(NameKind.IDENTIFIER, qualifier) ?: words
                "creators" -> words = role(qualifier)
            }
        }
        condition.format?.let { words += " of the ${edition(it)}" }
        return words
    }

    /** "is less than 6 hours". */
    fun predicate(condition: ShelfRule.Condition): String {
        val field = ShelfField.named(condition.field)
        val verb = verb(condition.comparison, field, condition.counts)
        if (!condition.comparison.takesValue) return verb
        val value = condition.value ?: return "$verb …"
        if (condition.comparison == ShelfComparison.INTERSECTS && value is ShelfValue.Reference) {
            return "$verb ${value.qualifier?.let { role(it).lowercase() } ?: reference(value, field)}"
        }
        return "$verb ${said(value, field, condition.counts, all = condition.comparison == ShelfComparison.INCLUDES_ALL)}"
    }

    /** A rule as one line of a group. */
    fun sentence(rule: ShelfRule): String = when (rule) {
        // "It has a read-along", where the field's own name is no subject.
        is ShelfRule.Condition -> "${if (rule.field == "format") "It" else subject(rule)} ${predicate(rule)}"
        is ShelfRule.Group -> {
            val parts = rule.rules.map(::sentence)
            when {
                parts.isEmpty() -> "No rules yet"
                rule.match == ShelfRule.Match.ALL -> parts.joinToString(", and ")
                rule.match == ShelfRule.Match.ANY -> parts.joinToString(", or ")
                else -> "Not: " + parts.joinToString(", nor ")
            }
        }
        is ShelfRule.Unknown -> UNKNOWN
    }

    /**
     * The comparison by itself, for the list a reader picks from: "less than".
     * [lead] goes before it.
     */
    fun choice(comparison: ShelfComparison, field: ShelfField, counting: Boolean = false): String {
        val isFormat = field.id == "format"
        val isText = field.kind == ShelfField.Kind.Text
        // Said alone, so that no two in the list read the same.
        when (comparison) {
            ShelfComparison.IS_ANY_OF -> return if (isFormat) "has any of" else if (isText) "is any of" else "any of"
            ShelfComparison.IS_NONE_OF -> return if (isFormat) "has none of" else if (isText) "is none of" else "none of"
            ShelfComparison.INCLUDES -> return "any of"
            ShelfComparison.INCLUDES_ALL -> return "all of"
            ShelfComparison.EXCLUDES -> return "none of"
            else -> Unit
        }
        val verb = verb(comparison, field, counting)
        if (isFormat || (!counting && isText)) return verb
        val kind = field.kind
        val isPicked = kind == ShelfField.Kind.Status || kind is ShelfField.Kind.Choice
        return when {
            comparison == ShelfComparison.INTERSECTS -> "one who is also the"
            comparison == ShelfComparison.IS_EMPTY && kind == ShelfField.Kind.Items -> "none at all"
            comparison == ShelfComparison.IS_NOT_EMPTY && kind == ShelfField.Kind.Items -> "at least one"
            comparison == ShelfComparison.IS_EMPTY -> if (field.group == ShelfField.Group.YOU) "not there yet" else "not known"
            comparison == ShelfComparison.IS_NOT && kind == ShelfField.Kind.Date -> "not on"
            comparison == ShelfComparison.IS && kind == ShelfField.Kind.Date -> "on"
            comparison == ShelfComparison.AFTER -> "on or after"
            comparison == ShelfComparison.IS && isPicked -> "this"
            comparison == ShelfComparison.IS_NOT && isPicked -> "not this"
            comparison == ShelfComparison.IS_NOT -> "not"
            else -> verb.removePrefix("is ")
        }
    }

    private fun verb(comparison: ShelfComparison, field: ShelfField?, counting: Boolean): String {
        val isNumber = counting || field?.kind is ShelfField.Kind.Number
        val isList = !counting && field?.kind == ShelfField.Kind.Items
        if (field?.id == "format") {
            return if (comparison == ShelfComparison.IS_NOT || comparison == ShelfComparison.IS_NONE_OF) "doesn’t have" else "has"
        }
        val isPeople = field?.isPeople == true
        val isYours = field?.group == ShelfField.Group.YOU
        return when (comparison) {
            ShelfComparison.IS -> if (isNumber) "is exactly" else "is"
            ShelfComparison.IS_NOT -> "isn’t"
            ShelfComparison.CONTAINS -> "contains"
            ShelfComparison.NOT_CONTAINS -> "doesn’t contain"
            ShelfComparison.STARTS_WITH -> "starts with"
            ShelfComparison.ENDS_WITH -> "ends with"
            ShelfComparison.GREATER_THAN -> "is more than"
            ShelfComparison.LESS_THAN -> "is less than"
            ShelfComparison.GREATER_OR_EQUAL -> "is at least"
            ShelfComparison.LESS_OR_EQUAL -> "is at most"
            ShelfComparison.BETWEEN -> "is between"
            ShelfComparison.BEFORE -> "is before"
            // The server holds a day against a day and its hour, as text, so what
            // comes after a day begins with it.
            ShelfComparison.AFTER -> "is on or after"
            ShelfComparison.INCLUDES -> if (isPeople) "is" else "include"
            ShelfComparison.INCLUDES_ALL -> if (isPeople) "are all of" else "include all of"
            ShelfComparison.EXCLUDES -> if (isPeople) "isn’t" else "don’t include"
            ShelfComparison.INTERSECTS -> "is also the"
            ShelfComparison.IS_ANY_OF -> "is"
            ShelfComparison.IS_NONE_OF -> "isn’t"
            ShelfComparison.IS_EMPTY -> if (isList) "aren’t known" else if (isYours) "isn’t there yet" else "isn’t known"
            ShelfComparison.IS_NOT_EMPTY -> if (isList) "are known" else if (isYours) "is there" else "is known"
        }
    }

    // A value

    private fun said(value: ShelfValue, field: ShelfField?, counting: Boolean, all: Boolean = false): String = when (value) {
        is ShelfValue.Text -> when (field?.kind) {
            ShelfField.Kind.Status -> if (value.text.isEmpty()) "…" else names(NameKind.STATUS, value.text) ?: GONE_STATUS
            is ShelfField.Kind.Choice -> option(value.text, field)
            ShelfField.Kind.Date -> date(value.text)
            else -> if (value.text.isEmpty()) "…" else "“${value.text}”"
        }
        is ShelfValue.Number -> number(value.number, unit(field, counting))
        is ShelfValue.Items -> if (value.items.isEmpty()) "…" else listed(value.items.map { item ->
            when (field?.kind) {
                ShelfField.Kind.Status -> names(NameKind.STATUS, item) ?: GONE_STATUS
                ShelfField.Kind.Items -> nameKind(field)?.let { names(it, item) } ?: "one that’s gone"
                is ShelfField.Kind.Choice -> option(item, field)
                else -> "“$item”"
            }
        }, all)
        is ShelfValue.Between -> {
            fun bound(bound: ShelfValue.Bound): String = when (bound) {
                is ShelfValue.Number -> number(bound.number, unit(field, counting))
                is ShelfValue.Reference -> reference(bound, field)
            }
            "${bound(value.from)} and ${bound(value.to)}"
        }
        is ShelfValue.Dates -> "${date(value.from)} and ${date(value.to)}"
        is ShelfValue.Reference -> reference(value, field)
    }

    private fun reference(other: ShelfValue.Reference, field: ShelfField?): String {
        val target = other.field?.let(ShelfField::named) ?: field
        var words = target?.name?.replaceFirstChar { it.lowercase() } ?: "another field"
        if (other.qualifier != null && (other.field ?: field?.id) == "userRating") {
            words += " for ${names(NameKind.RATING_DIMENSION, other.qualifier) ?: other.qualifier}"
        }
        other.format?.let { words += " of the ${edition(it)}" }
        if (other.factor == null || other.factor == 1.0) return "its $words"
        return "${PersonalRating.figure(other.factor * 100, 1)}% of its $words"
    }

    private fun unit(field: ShelfField?, counting: Boolean): ShelfField.Unit =
        (field?.kind as? ShelfField.Kind.Number)?.unit?.takeIf { !counting } ?: ShelfField.Unit.COUNT

    companion object {
        /** For a rule this version cannot show. */
        const val UNKNOWN = "A rule made on Storyteller’s website"

        /** What goes before the comparison where the two are on a row of their own: "It is", and then [choice]. */
        fun lead(field: ShelfField, counting: Boolean = false): String = when {
            counting -> "It is"
            field.kind == ShelfField.Kind.Items -> "It has"
            field.kind == ShelfField.Kind.Text || field.id == "format" -> "It"
            else -> "It is"
        }

        private const val GONE_STATUS = "a status that’s gone"

        fun nameKind(field: ShelfField?): NameKind? = when (field?.id) {
            "tags" -> NameKind.TAG
            "series" -> NameKind.SERIES
            "collections" -> NameKind.COLLECTION
            "status" -> NameKind.STATUS
            else -> if (field?.isPeople == true) NameKind.PERSON else null
        }

        /** "6 hours", "4 stars", "50%". */
        fun number(number: Double, unit: ShelfField.Unit): String {
            val plain = PersonalRating.figure(number, 2)
            return when (unit) {
                ShelfField.Unit.COUNT -> plain
                ShelfField.Unit.STARS -> if (number == 1.0) "1 star" else "$plain stars"
                ShelfField.Unit.PERCENT -> "$plain%"
                ShelfField.Unit.RATIO -> "${PersonalRating.figure(number * 100, 1)}%"
                ShelfField.Unit.BYTES -> "${PersonalRating.figure(number / 1_048_576, 1)} MB"
                ShelfField.Unit.SECONDS -> {
                    if (!number.isFinite() || number < 0 || number >= 1e9) return plain
                    val minutes = (number / 60).roundToLong()
                    val (hours, rest) = minutes / 60 to minutes % 60
                    listOfNotNull(
                        if (hours > 0) (if (hours == 1L) "1 hour" else "$hours hours") else null,
                        if (rest > 0 || hours == 0L) (if (rest == 1L) "1 minute" else "$rest minutes") else null,
                    ).joinToString(" ")
                }
            }
        }

        /** What the server calls a day, read for a person. */
        internal fun date(text: String): String {
            val day = day(text) ?: return text.ifEmpty { "…" }
            return day.format(DateTimeFormatter.ofLocalizedDate(FormatStyle.LONG))
        }

        /**
         * The day a rule's date names. The server compares dates as text, so a
         * day is all there is to it.
         */
        fun day(text: String): LocalDate? = runCatching { LocalDate.parse(text.take(10)) }.getOrNull()
        fun text(day: LocalDate): String = day.toString()

        /** A choice's own words: "A", "a read-along". */
        fun option(value: String, field: ShelfField?): String = if (field?.id != "format") value else when (value) {
            "ebook" -> "an ebook"
            "audiobook" -> "an audiobook"
            "readaloud" -> "a read-along"
            "ebook-only" -> "only an ebook"
            "audiobook-only" -> "only an audiobook"
            "readaloud-only" -> "only a read-along"
            // An ebook and an audiobook, and nothing made of them yet.
            "missing-readaloud" -> "a read-along still to make"
            "missing-files" -> "missing files"
            "no-media" -> "nothing to open"
            else -> value
        }

        /** "A, B or C", or "A, B and C". */
        private fun listed(items: List<String>, all: Boolean): String =
            if (items.size < 2) items.firstOrNull().orEmpty()
            else items.dropLast(1).joinToString(", ") + (if (all) " and " else " or ") + items.last()

        private fun edition(format: BookFormat): String = if (format == BookFormat.READALOUD) "read-along" else format.rawValue

        fun role(code: String): String = when (code) {
            "aut" -> "Author"
            "nrt" -> "Narrator"
            "trl" -> "Translator"
            "edt" -> "Editor"
            "ill" -> "Illustrator"
            else -> "Contributor"
        }

        private fun plural(noun: String): String = when (noun) {
            "series" -> noun
            "person credited" -> "people credited"
            else -> noun + "s"
        }
    }
}
