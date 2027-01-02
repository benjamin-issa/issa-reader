package com.benjaminissa.issareader.core.model

import com.benjaminissa.issareader.core.IssaJson
import com.benjaminissa.issareader.core.fixture
import com.benjaminissa.issareader.core.model.ShelfField.Unit
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test

/** The Swift client's `ShelfRuleEditingTests.swift`, case for case. */
class ShelfRuleEditingTest {
    private fun condition(field: String) = ShelfField.named(field)!!.blank()

    /**
     * Whatever a reader picks, what is on screen is something the server takes.
     * Held to the decoder, which refuses a value that does not fit.
     */
    @Test
    fun `every field, compared every way, asks for a value of the right kind`() {
        for (field in ShelfField.all) {
            for (counting in if (field.isCountable) listOf(false, true) else listOf(false)) {
                val ways = field.comparisons(counting)
                for (from in ways) for (to in ways) {
                    val condition = field.blank().counting(counting).comparing(from).comparing(to)
                    val place = "${field.id} $from → $to"
                    assertEquals(to, condition.comparison)
                    assertEquals(place, condition, ShelfRule.of(condition.json))
                    val value = condition.value
                    val fits = when (condition.valueKind) {
                        ShelfValueKind.Nothing -> value == null
                        ShelfValueKind.Words, ShelfValueKind.One, ShelfValueKind.Day -> value is ShelfValue.Text
                        ShelfValueKind.Several, ShelfValueKind.ManyWords -> value is ShelfValue.Items
                        is ShelfValueKind.Number -> value is ShelfValue.Number
                        is ShelfValueKind.Range -> value is ShelfValue.Between
                        ShelfValueKind.Days -> value is ShelfValue.Dates
                        ShelfValueKind.Role -> value is ShelfValue.Reference
                    }
                    if (!fits) fail("$place: ${condition.valueKind} with $value")
                }
            }
        }
    }

    @Test
    fun `what was there is kept where it still means something`() {
        val title = condition("title").copy(value = ShelfValue.Text("Wendy")).comparing(ShelfComparison.IS_ANY_OF)
        assertEquals(ShelfValue.Items(listOf("Wendy")), title.value)
        assertEquals(ShelfValue.Text("Wendy"), title.comparing(ShelfComparison.STARTS_WITH).value)
        val length = condition("duration").comparing(ShelfComparison.BETWEEN)
        assertEquals(ShelfValue.Between(ShelfValue.Number(21600.0), ShelfValue.Number(21600.0)), length.value)
        assertEquals(ShelfValue.Number(21600.0), length.comparing(ShelfComparison.GREATER_THAN).value)
        val reference = ShelfValue.Reference("pageCount", factor = 0.8)
        assertEquals(reference, condition("duration").copy(value = reference).comparing(ShelfComparison.LESS_OR_EQUAL).value)
        val status = condition("status").copy(value = ShelfValue.Text("s1")).comparing(ShelfComparison.IS_NOT)
        assertEquals(ShelfValue.Text("s1"), status.value)
        assertNull(status.comparing(ShelfComparison.IS_EMPTY).value)
    }

    @Test
    fun `counting, and back`() {
        val authors = condition("authors").copy(value = ShelfValue.Items(listOf("p1"))).counting(true)
        assertEquals(ShelfRule.Condition("authors", ShelfComparison.GREATER_THAN, ShelfValue.Number(1.0), counts = true), authors)
        assertEquals(ShelfValueKind.Number(Unit.COUNT), authors.valueKind)
        assertEquals(condition("authors"), authors.counting(false))
        assertFalse(condition("title").counting(true).counts)
    }

    @Test
    fun `a number as it is typed and as it is sent`() {
        for ((unit, stored, shown) in listOf(
            Triple(Unit.RATIO, 0.5, 50.0), Triple(Unit.BYTES, 104_857_600.0, 100.0), Triple(Unit.PERCENT, 90.0, 90.0),
            Triple(Unit.STARS, 4.5, 4.5), Triple(Unit.COUNT, 300.0, 300.0),
        )) {
            assertEquals(shown, unit.shown(stored), 0.0)
            assertEquals(stored, unit.stored(shown), 0.0)
        }
    }

    @Test
    fun `a number out of reach is brought back`() {
        assertEquals(1.0, Unit.RATIO.stored(250.0), 0.0)
        assertEquals(5.0, Unit.STARS.stored(9.0), 0.0)
        assertEquals(0.0, Unit.COUNT.stored(-4.0), 0.0)
        assertEquals(0.0, Unit.BYTES.stored(Double.NaN), 0.0)
    }

    @Test
    fun `a rule not yet filled in is not run`() {
        for (field in listOf("tags", "title", "lastRead")) assertFalse(field, condition(field).isComplete)
        for (field in listOf("duration", "review")) assertTrue(field, condition(field).isComplete)
        assertFalse(condition("title").copy(value = ShelfValue.Text("  ")).isComplete)
        assertFalse(ShelfRule.Group(rules = listOf(ShelfRule.Group(ShelfRule.Match.ANY))).isComplete)
        assertTrue(ShelfRule.Group().isComplete)
        assertTrue(ShelfRule.Group(rules = listOf(ShelfRule.Unknown(jsonNumber(1.0)))).isComplete)
    }

    /**
     * The row acted on is the row tapped: the middle one and the last, and
     * inside a group as well.
     */
    @Test
    fun `a rule is changed, added and taken off where it is`() {
        val rules = listOf("title", "duration", "status").map(::condition)
        val any = ShelfRule.Match.ANY
        var group = ShelfRule.Group(rules = listOf(rules[0], ShelfRule.Group(any, rules), rules[2]))
        assertEquals(group, group.rule(emptyList()))
        assertEquals(rules[1], group.rule(listOf(1, 1)))
        assertEquals(rules[2], group.rule(listOf(2)))
        assertNull(group.rule(listOf(2, 0)))
        assertNull(group.rule(listOf(3)))

        val unrated = ShelfRule.Condition("userRating", ShelfComparison.IS_EMPTY)
        group = group.replacing(listOf(1, 2), unrated)
        assertEquals(ShelfRule.Group(any, listOf(rules[0], rules[1], unrated)), group.rule(listOf(1)))
        assertEquals(3, group.rules.size)
        group = group.removing(listOf(1, 1))
        assertEquals(ShelfRule.Group(any, listOf(rules[0], unrated)), group.rule(listOf(1)))
        group = group.adding(rules[1], listOf(1))!!.also { assertEquals(listOf(1, 2), it.second) }.first
        group = group.adding(rules[1], after = 0)!!.also { assertEquals(listOf(1), it.second) }.first
        assertEquals(listOf(false, false, true, false), group.rules.map { it is ShelfRule.Group })
        group = group.removing(listOf(3))
        assertEquals(3, group.rules.size)
        assertNull(group.adding(rules[1], listOf(0)))
        assertEquals(3, group.removing(listOf(9)).rules.size)
    }
}

class RatingDraftTest {
    @Test
    fun `stars alone`() {
        var draft = RatingDraft(null)
        assertTrue(!draft.isChanged && draft.note == null)
        draft = draft.tappingStar(4)
        assertTrue(draft.stars == 4.0 && draft.isChanged && draft.note == null)
        draft = draft.tappingStar(4)
        assertTrue(draft.stars == null && !draft.isChanged)
    }

    @Test
    fun `the stars move with the scores until the reader says otherwise`() {
        // Four of the reader's own, from before there were scores.
        var draft = RatingDraft(PersonalRating(4.0, "Good.")).tappingScore(5, "plot")
        assertEquals(4.0, draft.stars!!, 0.0)
        assertEquals(RatingDraft.Note.Own("4", "5"), draft.note)
        draft = draft.usingAverage()
        assertEquals(RatingDraft.Note.Average("5"), draft.note)
        draft = draft.tappingScore(4, "prose")
        assertEquals(RatingDraft.Note.Average("4.5"), draft.note)
        draft = draft.tappingStar(3)
        assertEquals(RatingDraft.Note.Own("3", "4.5"), draft.note)
        draft = draft.tappingScore(1, "prose")
        assertEquals(3.0, draft.stars!!, 0.0)
        // The star tapped again is taken back, and the scores speak.
        draft = draft.tappingStar(3)
        assertEquals(RatingDraft.Note.Average("3"), draft.note)
        draft = draft.tappingScore(1, "prose")
        assertNull(draft.score("prose"))
        assertEquals(5.0, draft.stars!!, 0.0)
        assertEquals("Good.", draft.value.review)
    }

    @Test
    fun `scores that came with their average keep to it, and ones that did not do not`() {
        val following = RatingDraft(PersonalRating(4.2, dimensions = mapOf("a" to 4.0, "b" to 5.0, "c" to 5.0, "d" to 4.0, "e" to 3.0)))
        assertEquals(RatingDraft.Note.Average("4.2"), following.note)
        assertEquals(4.6, following.tappingScore(5, "e").stars!!, 0.0)
        val own = RatingDraft(PersonalRating(2.0, dimensions = mapOf("a" to 4.0)))
        assertEquals(RatingDraft.Note.Own("2", "4"), own.note)
        val changed = own.tappingScore(5, "a")
        assertEquals(2.0, changed.stars!!, 0.0)
        assertEquals(setOf(PersonalRating.Field.DIMENSIONS, PersonalRating.Field.RATING), changed.value.changes(changed.original))
    }

    /** Another device's words can come while this one's are being written. */
    @Test
    fun `what came while it was open stays, but for what the reader changed`() {
        val opened = PersonalRating(4.0, "Old.", mapOf("plot" to 3.0, "prose" to 5.0))
        val draft = RatingDraft(opened).tappingStar(2)
        val since = PersonalRating(4.0, "From the website.", mapOf("plot" to 1.0, "world" to 2.0))
        assertEquals(PersonalRating(2.0, "From the website.", mapOf("plot" to 1.0, "world" to 2.0)), draft.applied(since))
        val scored = RatingDraft(opened).tappingScore(4, "prose").applied(since)
        assertEquals(mapOf("plot" to 1.0, "prose" to 4.0, "world" to 2.0), scored.scores)
        assertEquals("From the website.", scored.review)
        assertEquals(since, RatingDraft(opened).applied(since))
        assertEquals(PersonalRating(2.0), draft.applied(null))
    }

    @Test
    fun `only a review changed is only a review sent, and blank is none`() {
        val draft = RatingDraft(PersonalRating(4.0, "Good."))
        val better = draft.withReview("Better.")
        assertEquals(setOf(PersonalRating.Field.REVIEW), better.value.changes(better.original))
        assertTrue(better.withReview("  ").let { it.value.words == null && it.isChanged })
        assertFalse(better.withReview("Good.").isChanged)
    }
}

class ServerFeatureTest {
    private fun user(json: String) = IssaJson.decodeFromString(User.serializer(), json)
    private fun server(generation: ServerGeneration?, version: String? = null) =
        ServerCapabilities(generation = generation, reportedVersion = version)
    private fun answers(capabilities: ServerCapabilities, user: User) = ServerFeature.entries.map { it.answer(capabilities, user)?.words }

    @Test
    fun `each answer, by server and by account`() {
        val admin = user(fixture("v3/3-0-1/user"))
        val reader = user("""{"id":"1","permissions":{"bookList":true,"bookProcess":false}}""")
        val shown = user("""{"id":"1","readOnly":true,"permissions":{"bookList":true,"bookProcess":true}}""")
        val (v2, v3) = server(ServerGeneration.V2) to server(ServerGeneration.V3)
        assertEquals(listOf("Yes", "Yes", "Yes", "Yes"), answers(v3, admin))
        assertEquals(listOf("Needs Storyteller 3", "Yes", "Needs Storyteller 3", "Yes"), answers(v2, admin))
        assertEquals(listOf("Yes", "Yes", "Yes", "Not with your account"), answers(v3, reader))
        assertEquals(List(4) { "Not with your account" }, answers(v3, shown))
        // Nothing is said of a server that has not said what it is.
        assertEquals(listOf(null, null, null, null), answers(server(null), admin))
    }

    @Test
    fun `the server by name`() {
        assertEquals("3.0.1", server(ServerGeneration.V3, "3.0.1").serverName)
        assertEquals("3", server(ServerGeneration.V3).serverName)
        assertEquals("2", server(ServerGeneration.V2).serverName)
        assertEquals("3.x (reports 2.14.21)", server(ServerGeneration.V3, "2.14.21").serverName)
        assertNull(server(null).serverName)
    }
}
