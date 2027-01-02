package com.benjaminissa.issareader.core.model

import kotlinx.serialization.KSerializer
import kotlinx.serialization.Serializable
import kotlinx.serialization.encoding.Decoder
import kotlinx.serialization.encoding.Encoder
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonDecoder
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonEncoder
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.booleanOrNull
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.doubleOrNull

/**
 * What a smart shelf gathers: conditions, in groups that all, any or none of
 * them have to hold. Storyteller 3's filter, which the server runs: this app
 * shows one, changes it and hands it back.
 */
@Serializable(with = ShelfRuleSerializer::class)
sealed interface ShelfRule {
    data class Group(val match: Match = Match.ALL, val rules: List<ShelfRule> = emptyList()) : ShelfRule

    /** One condition: a field, how it is compared, and with what. */
    data class Condition(
        /** The server's name for the field; see [ShelfField]. */
        val field: String,
        val comparison: ShelfComparison,
        val value: ShelfValue? = null,
        /**
         * Which of several the field means: a category of the reader's, for
         * their rating; a series, for a number in one; a kind, for an identifier.
         */
        val qualifier: String? = null,
        /** Only this edition's: an ebook's pages, an audiobook's length. */
        val format: BookFormat? = null,
        /** How many there are, and not which: a book with more than one author. */
        val counts: Boolean = false,
    ) : ShelfRule

    /**
     * One this version has no words for. Shown as such, kept as it came, and
     * taken off whole or not at all.
     */
    data class Unknown(val raw: JsonElement) : ShelfRule

    enum class Match(
        /** "all of these", as the menu beside "Books must match" says it. */
        val words: String,
    ) {
        ALL("all of these"), ANY("any of these"), NONE("none of these"),
    }

    val json: JsonElement
        get() = when (this) {
            is Group -> {
                val children = rules.map { it.json }
                fun of(type: String) = JsonObject(mapOf("type" to JsonPrimitive(type), "children" to JsonArray(children)))
                when (match) {
                    Match.ALL -> of("and")
                    Match.ANY -> of("or")
                    Match.NONE -> JsonObject(mapOf("type" to JsonPrimitive("not"), "child" to (children.singleOrNull() ?: of("or"))))
                }
            }
            is Condition -> conditionJson(this)
            is Unknown -> raw
        }

    companion object {
        /**
         * Never failing: what does not fit becomes [Unknown] whole, so a rule
         * from a newer server survives being opened and saved here.
         */
        fun of(json: JsonElement): ShelfRule {
            val fields = json as? JsonObject ?: return Unknown(json)
            val children = fields["children"] as? JsonArray
            val child = fields["child"]
            return when (fields.text("type")) {
                "and", "or" ->
                    if (children == null || fields.size != 2) Unknown(json)
                    else Group(if (fields.text("type") == "and") Match.ALL else Match.ANY, children.map(::of))
                "not" -> {
                    if (child == null || fields.size != 2) return Unknown(json)
                    val inner = of(child)
                    // "None of these" is how a person says "not any of these".
                    if (inner is Group && inner.match == Match.ANY) Group(Match.NONE, inner.rules) else Group(Match.NONE, listOf(inner))
                }
                "condition" -> condition(fields) ?: Unknown(json)
                else -> Unknown(json)
            }
        }
    }
}

enum class ShelfComparison(val wire: String) {
    IS("is"), IS_NOT("isNot"),
    CONTAINS("contains"), NOT_CONTAINS("notContains"), STARTS_WITH("startsWith"), ENDS_WITH("endsWith"),
    GREATER_THAN("greaterThan"), LESS_THAN("lessThan"), GREATER_OR_EQUAL("greaterOrEqual"), LESS_OR_EQUAL("lessOrEqual"),
    BETWEEN("between"), BEFORE("before"), AFTER("after"),
    INCLUDES("includes"), INCLUDES_ALL("includesAll"), EXCLUDES("excludes"), INTERSECTS("intersects"),
    IS_ANY_OF("isAnyOf"), IS_NONE_OF("isNoneOf"),
    IS_EMPTY("isEmpty"), IS_NOT_EMPTY("isNotEmpty"),
    ;

    /** Whether it needs something to compare with. */
    val takesValue: Boolean get() = this != IS_EMPTY && this != IS_NOT_EMPTY
    val takesList: Boolean get() = this in setOf(INCLUDES, INCLUDES_ALL, EXCLUDES, IS_ANY_OF, IS_NONE_OF)

    companion object {
        fun of(wire: String?): ShelfComparison? = entries.firstOrNull { it.wire == wire }
    }
}

/** What a field is compared with. */
sealed interface ShelfValue {
    data class Text(val text: String) : ShelfValue
    data class Number(val number: Double) : ShelfValue, Bound

    /** Several: names, grades, or the library's own ids for people and tags. */
    data class Items(val items: List<String>) : ShelfValue
    data class Between(val from: Bound, val to: Bound) : ShelfValue

    /** Dates, as `2027-01-02`. */
    data class Dates(val from: String, val to: String) : ShelfValue

    /** Another field of the same book, and how much of it. */
    data class Reference(
        /** Null for the condition's own field, under another qualifier or format. */
        val field: String? = null,
        val qualifier: String? = null,
        val format: BookFormat? = null,
        /** 0.8 for 80% of it. */
        val factor: Double? = null,
    ) : ShelfValue, Bound

    /** An end of a range. */
    sealed interface Bound

    val json: JsonElement
        get() = when (this) {
            is Text -> JsonPrimitive(text)
            is Number -> jsonNumber(number)
            is Items -> JsonArray(items.map(::JsonPrimitive))
            is Between -> JsonArray(listOf((from as ShelfValue).json, (to as ShelfValue).json))
            is Dates -> JsonArray(listOf(JsonPrimitive(from), JsonPrimitive(to)))
            is Reference -> buildJsonObject {
                put("ref", buildJsonObject {
                    this@ShelfValue.field?.let { put("field", JsonPrimitive(it)) }
                    qualifier?.let { put("qualifier", JsonPrimitive(it)) }
                    format?.let { put("format", JsonPrimitive(it.rawValue)) }
                })
                factor?.let { put("factor", jsonNumber(it)) }
            }
        }

    companion object {
        internal fun of(json: JsonElement, comparison: ShelfComparison): ShelfValue? = when {
            json is JsonArray && comparison == ShelfComparison.BETWEEN -> {
                val (from, to) = if (json.size == 2) json[0] to json[1] else return null
                val (start, end) = bound(from) to bound(to)
                if (from.isText && to.isText) Dates((from as JsonPrimitive).content, (to as JsonPrimitive).content)
                else if (start != null && end != null) Between(start, end) else null
            }
            json is JsonArray -> if (json.all { it.isText }) Items(json.map { (it as JsonPrimitive).content }) else null
            json.isText -> Text((json as JsonPrimitive).content)
            else -> bound(json) as ShelfValue?
        }

        private val JsonElement.isText: Boolean get() = this is JsonPrimitive && isString

        private fun bound(json: JsonElement): Bound? = when (json) {
            is JsonPrimitive -> if (json.isString || json is JsonNull || json.booleanOrNull != null) null else json.doubleOrNull?.let(::Number)
            is JsonObject -> reference(json)
            else -> null
        }

        private fun reference(json: JsonObject): Reference? {
            val named = json["ref"] as? JsonObject ?: return null
            if (!setOf("ref", "factor").containsAll(json.keys)) return null
            if (!setOf("field", "qualifier", "format").containsAll(named.keys)) return null
            val format = named.text("format")?.let { editionOf(it) ?: return null }
            val field = named.text("field")?.also { if (ShelfField.named(it) == null) return null }
            return Reference(field, named.text("qualifier"), format, json.number("factor"))
        }
    }
}

private val conditionKeys = setOf("type", "field", "operator", "value", "qualifier", "format", "aggregate")

/** Null when there is anything here this version would drop or misread. */
private fun condition(fields: JsonObject): ShelfRule.Condition? {
    if (!conditionKeys.containsAll(fields.keys)) return null
    val field = fields.text("field")?.takeIf { ShelfField.named(it) != null } ?: return null
    val comparison = ShelfComparison.of(fields.text("operator")) ?: return null
    val aggregate = fields["aggregate"]?.takeIf { it !is JsonNull }
    if (aggregate != null && aggregate != JsonPrimitive("count")) return null
    val format = fields["format"]?.takeIf { it !is JsonNull }?.let { fields.text("format")?.let(::editionOf) ?: return null }
    if (fields["qualifier"]?.takeIf { it !is JsonNull } != null && fields.text("qualifier") == null) return null
    val value = if (!comparison.takesValue) null else fields["value"]?.let { ShelfValue.of(it, comparison) } ?: return null
    return ShelfRule.Condition(field, comparison, value, fields.text("qualifier"), format, aggregate != null)
}

private fun conditionJson(condition: ShelfRule.Condition): JsonElement = buildJsonObject {
    put("type", JsonPrimitive("condition"))
    put("field", JsonPrimitive(condition.field))
    put("operator", JsonPrimitive(condition.comparison.wire))
    if (condition.comparison.takesValue) condition.value?.let { put("value", it.json) }
    condition.qualifier?.let { put("qualifier", JsonPrimitive(it)) }
    condition.format?.let { put("format", JsonPrimitive(it.rawValue)) }
    if (condition.counts) put("aggregate", JsonPrimitive("count"))
}

private fun editionOf(wire: String): BookFormat? = BookFormat.entries.firstOrNull { it.rawValue == wire }

internal object ShelfRuleSerializer : KSerializer<ShelfRule> {
    override val descriptor = JsonElement.serializer().descriptor
    override fun deserialize(decoder: Decoder): ShelfRule = ShelfRule.of((decoder as JsonDecoder).decodeJsonElement())
    override fun serialize(encoder: Encoder, value: ShelfRule) = (encoder as JsonEncoder).encodeJsonElement(value.json)
}
