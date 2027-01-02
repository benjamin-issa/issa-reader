package com.benjaminissa.issareader.core.model

import kotlin.math.max
import kotlin.math.min
import kotlin.math.round

/** What a condition is compared with, as the thing a reader is asked for. */
sealed interface ShelfValueKind {
    data object Nothing : ShelfValueKind

    /** Typed. */
    data object Words : ShelfValueKind

    /** Typed, several of them. */
    data object ManyWords : ShelfValueKind

    /** Picked from a list. */
    data object One : ShelfValueKind
    data object Several : ShelfValueKind
    data class Number(val unit: ShelfField.Unit) : ShelfValueKind
    data class Range(val unit: ShelfField.Unit) : ShelfValueKind
    data object Day : ShelfValueKind
    data object Days : ShelfValueKind

    /** Another part the same person had. */
    data object Role : ShelfValueKind
}

/** The number as it is typed: 50 for a half, 100 for a hundred megabytes. */
fun ShelfField.Unit.shown(stored: Double): Double = when (this) {
    ShelfField.Unit.RATIO -> round(stored * 10000) / 100
    ShelfField.Unit.BYTES -> round(stored / 1_048_576 * 100) / 100
    else -> stored
}

fun ShelfField.Unit.stored(shown: Double): Double {
    val given = if (shown.isFinite()) max(shown, 0.0) else 0.0
    return when (this) {
        ShelfField.Unit.RATIO -> min(given, 100.0) / 100
        ShelfField.Unit.PERCENT -> min(given, 100.0)
        ShelfField.Unit.STARS -> min(given, 5.0)
        ShelfField.Unit.BYTES -> round(given * 1_048_576)
        else -> given
    }
}

/** What follows the box it is typed in. */
val ShelfField.Unit.suffix: String?
    get() = when (this) {
        ShelfField.Unit.RATIO, ShelfField.Unit.PERCENT -> "%"
        ShelfField.Unit.BYTES -> "MB"
        ShelfField.Unit.STARS -> "stars"
        ShelfField.Unit.COUNT, ShelfField.Unit.SECONDS -> null
    }

// Changing a condition one choice at a time, so that whatever is on screen is
// something the server takes.

private val ShelfRule.Condition.known: ShelfField? get() = ShelfField.named(field)

private val ShelfRule.Condition.unit: ShelfField.Unit?
    get() = if (counts) ShelfField.Unit.COUNT else (known?.kind as? ShelfField.Kind.Number)?.unit

val ShelfRule.Condition.valueKind: ShelfValueKind
    get() {
        val known = known
        if (!comparison.takesValue || known == null) return ShelfValueKind.Nothing
        if (comparison == ShelfComparison.INTERSECTS) return ShelfValueKind.Role
        val isRange = comparison == ShelfComparison.BETWEEN
        unit?.let { return if (isRange) ShelfValueKind.Range(it) else ShelfValueKind.Number(it) }
        return when (known.kind) {
            ShelfField.Kind.Date -> if (isRange) ShelfValueKind.Days else ShelfValueKind.Day
            ShelfField.Kind.Status, is ShelfField.Kind.Choice ->
                if (comparison.takesList) ShelfValueKind.Several else ShelfValueKind.One
            ShelfField.Kind.Items -> ShelfValueKind.Several
            ShelfField.Kind.Text -> when {
                !comparison.takesList -> ShelfValueKind.Words
                known.isFromLibrary -> ShelfValueKind.Several
                else -> ShelfValueKind.ManyWords
            }
            is ShelfField.Kind.Number -> ShelfValueKind.Nothing
        }
    }

/**
 * Compares another way, keeping what it was compared with where that still
 * means something.
 */
fun ShelfRule.Condition.comparing(other: ShelfComparison): ShelfRule.Condition {
    val changed = copy(comparison = other)
    return if (changed.valueKind == valueKind) changed else changed.copy(value = changed.carried(value))
}

/** Asks how many there are, or which. */
fun ShelfRule.Condition.counting(on: Boolean): ShelfRule.Condition {
    val known = known ?: return this
    if (on == counts || !known.isCountable) return this
    return if (on) {
        copy(comparison = ShelfComparison.GREATER_THAN, value = ShelfValue.Number(1.0), counts = true)
    } else {
        copy(comparison = known.blank().comparison, value = known.blank().value, counts = false)
    }
}

private fun ShelfRule.Condition.carried(value: ShelfValue?): ShelfValue? = when (val kind = valueKind) {
    ShelfValueKind.Nothing -> null
    ShelfValueKind.Words, ShelfValueKind.One -> when (value) {
        is ShelfValue.Text -> value
        is ShelfValue.Items -> ShelfValue.Text(value.items.firstOrNull().orEmpty())
        else -> ShelfValue.Text("")
    }
    ShelfValueKind.Day -> when (value) {
        is ShelfValue.Text -> value
        is ShelfValue.Dates -> ShelfValue.Text(value.from)
        else -> ShelfValue.Text("")
    }
    ShelfValueKind.Days -> if (value is ShelfValue.Text) ShelfValue.Dates(value.text, value.text) else ShelfValue.Dates("", "")
    ShelfValueKind.Several, ShelfValueKind.ManyWords -> when (value) {
        is ShelfValue.Items -> value
        is ShelfValue.Text -> ShelfValue.Items(listOf(value.text).filter { it.isNotEmpty() })
        else -> ShelfValue.Items(emptyList())
    }
    is ShelfValueKind.Number -> when (value) {
        is ShelfValue.Number, is ShelfValue.Reference -> value
        is ShelfValue.Between -> value.from as ShelfValue
        else -> ShelfValue.Number(if (kind.unit == ShelfField.Unit.COUNT) 1.0 else firstNumber)
    }
    is ShelfValueKind.Range -> when (value) {
        is ShelfValue.Number ->
            ShelfValue.Between(value, ShelfValue.Number(max(value.number, if (kind.unit == ShelfField.Unit.STARS) 5.0 else value.number)))
        is ShelfValue.Reference -> ShelfValue.Between(ShelfValue.Number(0.0), value)
        else -> ShelfValue.Between(ShelfValue.Number(0.0), ShelfValue.Number(firstNumber))
    }
    ShelfValueKind.Role -> ShelfValue.Reference(qualifier = if (field == "narrators") "aut" else "nrt")
}

private val ShelfRule.Condition.firstNumber: Double get() = (known?.blank()?.value as? ShelfValue.Number)?.number ?: 1.0

/** The other fields this one's number can be held against. */
val ShelfRule.Condition.comparableReferences: List<ShelfValue.Reference>
    get() = if (counts) emptyList() else known?.comparable.orEmpty().map { ShelfValue.Reference(field = it.id) }

/** Whether it says enough to be run: a name typed, a person chosen. */
val ShelfRule.Condition.isComplete: Boolean
    get() = !comparison.takesValue || when (value) {
        null -> false
        is ShelfValue.Text -> value.text.isNotBlank()
        is ShelfValue.Items -> value.items.isNotEmpty()
        is ShelfValue.Dates -> value.from.isNotEmpty() && value.to.isNotEmpty()
        is ShelfValue.Number, is ShelfValue.Between, is ShelfValue.Reference -> true
    }

// A rule by where it is: `[2, 0]` is the first rule of the group that is third.

fun ShelfRule.Group.rule(path: List<Int>): ShelfRule? {
    val first = rules.getOrNull(path.firstOrNull() ?: return this) ?: return null
    return if (path.size == 1) first else (first as? ShelfRule.Group)?.rule(path.drop(1))
}

fun ShelfRule.Group.replacing(path: List<Int>, rule: ShelfRule): ShelfRule.Group {
    val first = path.firstOrNull() ?: return rule as? ShelfRule.Group ?: this
    val old = rules.getOrNull(first) ?: return this
    val new = if (path.size == 1) rule else (old as? ShelfRule.Group ?: return this).replacing(path.drop(1), rule)
    return copy(rules = rules.mapIndexed { index, it -> if (index == first) new else it })
}

fun ShelfRule.Group.removing(path: List<Int>): ShelfRule.Group {
    val first = path.firstOrNull() ?: return this
    val old = rules.getOrNull(first) ?: return this
    if (path.size == 1) return copy(rules = rules.filterIndexed { index, _ -> index != first })
    return replacing(listOf(first), (old as? ShelfRule.Group ?: return this).removing(path.drop(1)))
}

/**
 * Adds a rule at the end of the group at [to], or after the rule at [after] of it.
 *
 * @return the rules and where the new one is, or null where [to] is no group.
 */
fun ShelfRule.Group.adding(rule: ShelfRule, to: List<Int> = emptyList(), after: Int? = null): Pair<ShelfRule.Group, List<Int>>? {
    val group = rule(to) as? ShelfRule.Group ?: return null
    val index = after?.let { min(it + 1, group.rules.size) } ?: group.rules.size
    val rules = group.rules.toMutableList().apply { add(index, rule) }
    return replacing(to, group.copy(rules = rules)) to to + index
}

/**
 * Whether every rule says enough to be run, and no group inside is empty. An
 * empty one would match everything, or nothing.
 */
val ShelfRule.Group.isComplete: Boolean
    get() = rules.all {
        when (it) {
            is ShelfRule.Condition -> it.isComplete
            is ShelfRule.Group -> it.rules.isNotEmpty() && it.isComplete
            is ShelfRule.Unknown -> true
        }
    }
