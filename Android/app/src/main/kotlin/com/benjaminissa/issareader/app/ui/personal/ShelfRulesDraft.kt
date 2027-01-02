package com.benjaminissa.issareader.app.ui.personal

import androidx.compose.runtime.Composable
import androidx.compose.runtime.Stable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.listSaver
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import com.benjaminissa.issareader.app.model.AppModel
import com.benjaminissa.issareader.app.model.libraryNames
import com.benjaminissa.issareader.app.ui.shell.appModel
import com.benjaminissa.issareader.core.IssaJson
import com.benjaminissa.issareader.core.model.LibraryNames
import com.benjaminissa.issareader.core.model.Shelf
import com.benjaminissa.issareader.core.model.ShelfRule
import com.benjaminissa.issareader.core.model.ShelfSort
import com.benjaminissa.issareader.core.model.isComplete
import com.benjaminissa.issareader.core.model.removing
import com.benjaminissa.issareader.core.model.replacing
import com.benjaminissa.issareader.core.model.rule
import com.benjaminissa.issareader.core.sync.ShelfModel
import com.benjaminissa.issareader.core.sync.ShelfService
import kotlin.coroutines.cancellation.CancellationException
import kotlin.time.Duration.Companion.milliseconds
import kotlinx.coroutines.delay
import kotlinx.serialization.Serializable

/** A smart shelf as it is being changed, and what it would hold. */
@Stable
internal class ShelfRulesDraft(original: Shelf, shelf: Shelf = original) {
    var original by mutableStateOf(original)
        private set
    var shelf by mutableStateOf(shelf)

    /** What the rules name by id, as the library had them when this opened. */
    var names = LibraryNames(emptyList())
        private set

    /** The reader's rating categories can be asked about. */
    var hasCategories = false
        private set
    var preview by mutableStateOf<ShelfService.Preview?>(null)
        private set
    var isLooking by mutableStateOf(false)
        private set
    var couldNotLook by mutableStateOf(false)
        private set
    private var looked: Question? = null

    var rules: ShelfRule.Group
        get() = shelf.rules
        set(value) {
            shelf = shelf.copy(filter = value)
        }

    val isChanged: Boolean get() = shelf != original

    /** With no rules at all it would hold the whole library. */
    val canSave: Boolean get() = rules.rules.isNotEmpty() && rules.isComplete

    fun open(names: LibraryNames, hasCategories: Boolean) {
        this.names = names
        this.hasCategories = hasCategories
    }

    fun call(name: String) {
        original = original.copy(name = name)
        shelf = shelf.copy(name = name)
    }

    /** What a look depends on, so that the same is not looked up twice. */
    data class Question(val rules: ShelfRule.Group, val sort: ShelfSort, val limit: Int?)

    val question: Question? get() = if (canSave) Question(rules, ShelfSort.of(shelf), shelf.limitCount) else null

    /** Asks the server what matches, once the reader stops changing things. */
    suspend fun look(ask: suspend (Shelf) -> ShelfService.Preview) {
        val question = question ?: return
        if (question == looked && !couldNotLook) return
        isLooking = true
        try {
            delay(450.milliseconds)
            val found = ask(shelf)
            if (question != this.question) return
            preview = found
            looked = question
            couldNotLook = false
        } catch (error: CancellationException) {
            throw error
        } catch (_: Exception) {
            preview = null
            looked = null
            couldNotLook = true
        } finally {
            isLooking = false
        }
    }

    // One rule

    fun condition(path: List<Int>): ShelfRule.Condition? = rules.rule(path) as? ShelfRule.Condition

    fun group(path: List<Int>): ShelfRule.Group? = if (path.isEmpty()) rules else rules.rule(path) as? ShelfRule.Group

    fun set(path: List<Int>, rule: ShelfRule) {
        rules = rules.replacing(path, rule)
    }

    fun remove(path: List<Int>) {
        rules = rules.removing(path)
    }

    companion object {
        val Saver = listSaver<ShelfRulesDraft, String>(
            save = { listOf(IssaJson.encodeToString(it.original), IssaJson.encodeToString(it.shelf)) },
            restore = { (original, shelf) -> ShelfRulesDraft(IssaJson.decodeFromString(original), IssaJson.decodeFromString(shelf)) },
        )
    }
}

@Composable
internal fun rememberShelfRulesDraft(shelf: Shelf): ShelfRulesDraft {
    val app: AppModel = appModel
    val draft = rememberSaveable(saver = ShelfRulesDraft.Saver) { ShelfRulesDraft(shelf) }
    return remember(draft) { draft.apply { open(app.libraryNames, hasCategories = app.ratingDimensions != null) } }
}

/** The screens of a shelf being made or changed. */
@Serializable
internal sealed interface ShelfStep {
    /** Choosing the books of one the reader fills. */
    @Serializable
    data object Books : ShelfStep

    /** The rules of one that fills itself. */
    @Serializable
    data object Rules : ShelfStep

    /** What to ask about, for a new rule of the group at this place. */
    @Serializable
    data class Add(val place: List<Int>) : ShelfStep

    /** A rule, or a group of them. */
    @Serializable
    data class Rule(val place: List<Int>) : ShelfStep

    /** What the rule at this place is about. */
    @Serializable
    data class Field(val place: List<Int>) : ShelfStep

    /** What it is compared with, from a list. */
    @Serializable
    data class Values(val place: List<Int>) : ShelfStep
}
