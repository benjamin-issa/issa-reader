package com.benjaminissa.issareader.core.model

import com.benjaminissa.issareader.testing.Fixtures
import com.benjaminissa.issareader.core.IssaJson
import com.benjaminissa.issareader.core.Stub
import com.benjaminissa.issareader.core.bodyText
import com.benjaminissa.issareader.core.download.BookContentService
import com.benjaminissa.issareader.core.download.BookMenu
import com.benjaminissa.issareader.core.fixture
import com.benjaminissa.issareader.core.fixtureBooks
import com.benjaminissa.issareader.core.fixtureStatuses
import com.benjaminissa.issareader.core.networking.ApiClient
import com.benjaminissa.issareader.core.networking.TokenProviding
import com.benjaminissa.issareader.core.store.LibraryStore
import com.benjaminissa.issareader.core.stubHttp
import com.benjaminissa.issareader.core.sync.LibraryArrangement
import com.benjaminissa.issareader.core.sync.MutationDrain
import com.benjaminissa.issareader.core.sync.MutationQueue
import com.benjaminissa.issareader.core.sync.StagedBooks
import com.benjaminissa.issareader.core.sync.StatusAdvance
import kotlinx.coroutines.runBlocking
import kotlinx.serialization.builtins.ListSerializer
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.net.URI
import java.time.LocalDate
import java.util.Locale

/**
 * What web-v3.0.1 answered for a small library with everything in it: custom
 * statuses, one of them relabelled; category scores, one in a category since
 * dropped; a graded read-along being made again; and shelves of both kinds.
 *
 * The Swift client's `PersonalTests.swift`, case for case.
 */
internal object Captured301 {
    fun book(title: String): Book = fixtureBooks("v3/3-0-1/books").first { it.title.startsWith(title) }
    val statuses: List<Status> get() = fixtureStatuses("v3/3-0-1/statuses")
    val rawShelves: List<JsonObject>
        get() = IssaJson.parseToJsonElement(fixture("v3/3-0-1/shelves")).jsonArray.map { it.jsonObject }
    val shelves: List<Shelf> get() = IssaJson.decodeFromString(ListSerializer(Shelf.serializer()), fixture("v3/3-0-1/shelves"))
}

class PersonalRatingTest {
    private val scored = PersonalRating(4.0, "Good.", mapOf("plot" to 4.0, "prose" to 5.0, "old" to 3.0))

    @Test
    fun `the captured ratings decode, scores and review with them`() {
        val alice = Captured301.book("Alice")
        val row = IssaJson.parseToJsonElement(fixture("v3/3-0-1/user-ratings")).jsonArray
            .first { it.jsonObject["bookUuid"] == JsonPrimitive(alice.uuid) }
        val rating = IssaJson.decodeFromJsonElement(PersonalRating.serializer(), row)
        assertEquals(PersonalRating(4.0, "Curiouser and curiouser.", mapOf("plot" to 4.0, "prose" to 5.0, "old" to 3.0)), rating)
        assertEquals(4.0, rating.average!!, 0.0)
        assertTrue(rating.followsScores)
    }

    @Test
    fun `a score of the wrong shape costs the score and nothing else`() {
        fun decode(json: String) = IssaJson.decodeFromString(PersonalRating.serializer(), json)
        assertEquals(PersonalRating(review = "Good."), decode("""{"rating":"four","review":"Good."}"""))
        assertEquals(PersonalRating(rating = 5.0), decode("""{"rating":1e300,"dimensions":"{}"}"""))
        assertTrue(decode("[]").isEmpty)
    }

    /** The server throws scores without stars away. */
    @Test
    fun `taking the stars away leaves the review, and the scores say the figure again`() {
        assertEquals(PersonalRating(review = "Good."), PersonalRating(2.0, "Good.").settingStars(null))
        val overruled = scored.copy(rating = 1.0)
        assertFalse(overruled.followsScores)
        assertEquals(scored, overruled.settingStars(null))
        assertTrue(PersonalRating(3.0).settingStars(null).isEmpty)
        assertEquals(scored.dimensions, scored.settingStars(2.0).dimensions)
        assertEquals(5.0, scored.settingStars(9.0).rating!!, 0.0)
    }

    @Test
    fun `only what changed is said to have`() {
        assertTrue(scored.changes(scored).isEmpty())
        assertEquals(setOf(PersonalRating.Field.RATING), scored.settingStars(2.0).changes(scored))
        val reviewed = scored.copy(review = "Very good.")
        assertEquals(setOf(PersonalRating.Field.REVIEW), reviewed.changes(scored))
        assertEquals(
            PersonalRating.Field.entries.toSet(),
            reviewed.copy(dimensions = scored.dimensions!! + ("plot" to 0.0)).changes(scored),
        )
        // Blank is the same as none.
        assertTrue(PersonalRating(review = "  \n").changes(PersonalRating()).isEmpty())
    }

    @Test
    fun `a figure is said as short as it is`() {
        for ((rating, text) in listOf(4.0 to "4", 4.2 to "4.2", 4.25 to "4.25", 4.666 to "4.67")) {
            assertEquals(text, PersonalRating.text(rating))
        }
    }

    @Test
    fun `a category since dropped is still shown where the book was scored in it`() {
        val chosen = listOf(RatingDimension("prose", "Prose"))
        assertEquals(listOf("prose", "old", "plot"), RatingDimension.shown(chosen, scored).map { it.id })
        assertEquals(RatingDimension.standard, RatingDimension.shown(null, null))
        assertEquals(RatingDimension.standard, RatingDimension.shown(emptyList(), null))
    }
}

/** Sending what changed about a rating, to a server that applies it as 3.0.1 does. */
class RatingSendingTest {
    @get:Rule
    val folder = TemporaryFolder()

    private object Tokens : TokenProviding {
        override suspend fun currentToken(): String = "test-token"
        override suspend fun invalidate() {}
    }

    private var requests = mutableListOf<String>()

    private fun send(changes: List<MutationDrain.RatingPayload>, held: PersonalRating?): PersonalRating? = runBlocking {
        var row: JsonObject? = held?.let { IssaJson.encodeToJsonElement(PersonalRating.serializer(), it).jsonObject }
        requests = mutableListOf()
        val http = stubHttp { request ->
            requests += request.method
            val kept = row
            when (request.method) {
                "GET" -> if (kept == null) Stub.Answer(404) else Stub.Answer(200, kept.toString())
                "DELETE" -> Stub.Answer(204).also { row = null }
                else -> {
                    val sent = IssaJson.parseToJsonElement(request.bodyText()!!).jsonObject
                    if (sent.values.all { it is JsonNull }) return@stubHttp Stub.Answer(405, "{}")
                    var next: Map<String, kotlinx.serialization.json.JsonElement> = kept.orEmpty() + sent
                    val scores = sent["dimensions"] as? JsonObject
                    if ("rating" !in sent && scores != null) {
                        next = next + ("rating" to JsonPrimitive(PersonalRating.average(scores.mapValues { scores.number(it.key)!! })))
                    }
                    // No stars and no review, and the row goes, scores and all.
                    if ((next["rating"] ?: JsonNull) is JsonNull && (next["review"] ?: JsonNull) is JsonNull) {
                        row = null
                        Stub.Answer(204)
                    } else {
                        row = JsonObject(next)
                        Stub.Answer(200, row.toString())
                    }
                }
            }
        }
        LibraryStore("http://example.test", folder.newFolder()).use { store ->
            MutationQueue(store).use { queue ->
                for (change in changes) queue.enqueueRating(change, "book")
                val drain = MutationDrain(queue, ApiClient(baseUrl = URI("https://storyteller.test"), tokens = Tokens, http = http))
                assertEquals(1, drain.drain())
                assertEquals(0, queue.count())
            }
        }
        row?.let { IssaJson.decodeFromJsonElement(PersonalRating.serializer(), it) }
    }

    private fun change(from: PersonalRating, to: PersonalRating) = MutationDrain.RatingPayload(to, to.changes(from))

    /** It deleted the whole of it, review and scores included. */
    @Test
    fun `clearing the stars leaves a review written on the website, known here or not`() {
        val website = PersonalRating(4.0, "From the website.")
        val stale = PersonalRating(4.0)
        assertEquals(PersonalRating(review = "From the website."), send(listOf(change(stale, stale.settingStars(null))), website))
        // And so with a row 1.14.0 queued, which says only that there are none.
        val old = IssaJson.decodeFromString(MutationDrain.RatingPayload.serializer(), "{}")
        assertEquals(PersonalRating(review = "From the website."), send(listOf(old), website))
    }

    @Test
    fun `clearing stars over scores this device had not heard of gives the scores their say`() {
        val website = PersonalRating(1.0, dimensions = mapOf("plot" to 4.0, "prose" to 5.0))
        val sent = send(listOf(change(PersonalRating(1.0), PersonalRating())), website)
        assertEquals(website.copy(rating = 4.5), sent)
    }

    @Test
    fun `the last of a rating taken away is deleted, and one never there is no error`() {
        val all = PersonalRating(4.0, "Good.", mapOf("plot" to 4.0))
        assertNull(send(listOf(change(all, PersonalRating())), all))
        assertEquals(listOf("GET", "DELETE"), requests)
        assertNull(send(listOf(change(PersonalRating(3.0), PersonalRating())), null))
    }

    @Test
    fun `a star tapped leaves the rest as the server has it`() {
        val website = PersonalRating(2.0, "Newer.", mapOf("plot" to 2.0))
        val stale = PersonalRating(2.0, "Older.")
        assertEquals(website.copy(rating = 5.0), send(listOf(change(stale, stale.settingStars(5.0))), website))
    }

    /** The queue keeps one rating per book, and the second used to replace the first. */
    @Test
    fun `a review written offline is sent with a star tapped after it`() {
        val reviewed = PersonalRating(review = "Written on a train.")
        val starred = reviewed.settingStars(4.0)
        assertEquals(starred, send(listOf(change(PersonalRating(), reviewed), change(reviewed, starred)), null))
        // And the later word wins where both are about the same part.
        val other = PersonalRating(2.0, "Second thoughts.")
        assertEquals(other, send(listOf(change(PersonalRating(), starred), change(starred, other)), null))
    }
}

class ReadAlongStateTest {
    @Test
    fun `the captured book is made, graded, and being made again`() {
        val state = ReadAlongState.of(Captured301.book("Synthetic"))
        assertTrue(state.isMade)
        assertEquals(AlignmentGrade.A, state.summary?.grade)
        assertEquals("96% of sentences, 98% of the audio", state.summary?.coverage)
        assertEquals(ReadAlongState.Work.Making(2, 2, ReadAlongState.Stage.MATCHING, 0.71), state.work)
        assertEquals("Step 2 of 2: matching the text, 71%", ReadAlongState.line(state.work!!))
        // It has no ebook and audiobook of its own to make one from.
        assertFalse(state.canBeMade)
        assertNull(ReadAlongState.of(Captured301.book("Alice")).work)
    }

    private fun book(readaloud: String, rest: String = ""): Book = IssaJson.decodeFromString(
        Book.serializer(),
        """
        {"uuid":"11111111-1111-4111-8111-111111111111","title":"T","authors":[],"narrators":[],"creators":[],
        "series":[],"tags":[],"collections":[],"identifiers":[],
        "ebook":{"uuid":"e","filepath":"e.epub","identifiers":[]},"audiobook":{"uuid":"a","filepath":"a","identifiers":[]},
        "readaloud":$readaloud$rest}
        """.trimIndent(),
    )

    @Test
    fun `a first try, as Storyteller 2 tells it`() {
        val cases = listOf(
            """{"uuid":"r","status":"CREATED","identifiers":[]}""" to ReadAlongState.Work.Waiting,
            """{"uuid":"r","status":"QUEUED","queuePosition":3,"identifiers":[]}""" to ReadAlongState.Work.Waiting,
            """{"uuid":"r","status":"PROCESSING","currentStage":"SPLIT_TRACKS","stageProgress":0.5,"identifiers":[]}""" to
                ReadAlongState.Work.Making(1, 3, ReadAlongState.Stage.PREPARING, 0.5),
            """{"uuid":"r","status":"PROCESSING","currentStage":"SYNC_CHAPTERS","stageProgress":0.25,"identifiers":[]}""" to
                ReadAlongState.Work.Making(3, 3, ReadAlongState.Stage.MATCHING, 0.25),
        )
        for ((readaloud, work) in cases) {
            val state = ReadAlongState.of(book(readaloud))
            assertEquals(work, state.work)
            assertTrue(!state.isMade && !state.isUnfinished && state.canBeMade)
        }
    }

    @Test
    fun `one that stopped can be tried again, and one from before is still there to read`() {
        val first = ReadAlongState.of(book("""{"uuid":"r","status":"ERROR","identifiers":[]}"""))
        assertTrue(first.isUnfinished && !first.isMade && first.work == null)
        val again = book("""{"uuid":"r","status":"STOPPED","filepath":"r.epub","duration":360,"identifiers":[]}""")
        assertTrue(ReadAlongState.of(again).isMade && !ReadAlongState.of(again).isUnfinished)
        assertEquals(BookContentService.Format.READALOUD, BookContentService.preferredReadingFormat(again))
    }

    /**
     * For as long as it took to make one again, which can be hours, Read opened
     * the ebook and said nothing of the narration that was still there.
     */
    @Test
    fun `while one is made again, the one there is stays the one to open`() {
        val again = book(
            """{"uuid":"r","status":"PROCESSING","filepath":"r.epub","duration":360,"identifiers":[]}""",
            ""","processingJob":{"status":"RUNNING","stage":"TRANSCRIBE_CHAPTERS","progress":0.42}""",
        )
        assertEquals(BookContentService.Format.READALOUD, BookContentService.preferredReadingFormat(again))
        assertTrue(BookContentService.servesAlignedReadaloud(again))
        assertEquals(ReadAlongState.Work.Making(1, 2, ReadAlongState.Stage.LISTENING, 0.42), ReadAlongState.of(again).work)
        // A file with nothing to show it was ever finished is not one.
        val first = book("""{"uuid":"r","status":"PROCESSING","filepath":"r.epub","identifiers":[]}""")
        assertEquals(BookContentService.Format.EBOOK, BookContentService.preferredReadingFormat(first))
    }

    @Test
    fun `work on the audio is not work on a read-along, and one on hold says so`() {
        fun state(job: String) = ReadAlongState.of(
            book("""{"uuid":"r","status":"ALIGNED","filepath":"r.epub","identifiers":[]}""", ",\"processingJob\":$job"),
        )
        val audio = state("""{"type":"book_transcode","status":"RUNNING","stage":"TRANSCODE","progress":0.5}""")
        assertTrue(audio.work == null && audio.isMade)
        assertEquals(
            ReadAlongState.Work.Paused,
            state("""{"type":"book_align","status":"PAUSED","stage":"SYNC_CHAPTERS","progress":0.5}""").work,
        )
        assertEquals(ReadAlongState.Work.Waiting, state("""{"type":"book_align","status":"QUEUED"}""").work)
    }

    @Test
    fun `an answer this version does not know is no grade and no work, and the book is still a book`() {
        val odd = ReadAlongState.of(
            book(
                """{"uuid":"r","status":"ALIGNED","filepath":"r.epub","identifiers":[]}""",
                ""","alignmentSummary":{"grade":"Z","sentenceCoverage":"lots"},"processingJob":"busy"""",
            ),
        )
        assertNull(odd.summary)
        assertNull(odd.work)
        assertTrue(odd.isMade)
    }
}

class ShelfTest {
    private fun shelf(name: String) = Captured301.shelves.first { it.name == name }

    private val words = ShelfWords { kind, id ->
        when (kind) {
            ShelfWords.NameKind.RATING_DIMENSION -> id.replaceFirstChar { it.uppercase() }
            ShelfWords.NameKind.PERSON -> "Lewis Carroll"
            ShelfWords.NameKind.TAG -> "Fantasy"
            ShelfWords.NameKind.STATUS -> "Did not finish"
            else -> null
        }
    }

    private fun parse(json: String) = IssaJson.parseToJsonElement(json)

    /**
     * Every kind of condition the server takes, as it gave them back. None may
     * be lost, changed or unknown, or saving the shelf would change it.
     */
    @Test
    fun `every kind of rule is known, and goes back as it came`() {
        for (name in listOf("Every kind of rule", "Groups", "Did not finish")) {
            val raw = Captured301.rawShelves.first { it.text("name") == name }["filter"]!!
            val filter = shelf(name).filter!!
            assertEquals("$name changed", raw, filter.json)
            assertEquals(filter, IssaJson.decodeFromString(ShelfRule.serializer(), IssaJson.encodeToString(ShelfRule.serializer(), filter)))
        }
        val every = shelf("Every kind of rule").rules.rules
        assertTrue("${every.size}", every.size >= 40)
        for (rule in every) {
            if (rule !is ShelfRule.Condition) {
                fail("not understood: ${rule.json}")
                continue
            }
            val field = ShelfField.named(rule.field)!!
            // The day itself is taken by the server, and no book answers to it.
            val isOnADay = field.kind is ShelfField.Kind.Date && rule.comparison in listOf(ShelfComparison.IS, ShelfComparison.IS_NOT)
            assertTrue("${rule.field} ${rule.comparison} is not offered", isOnADay || rule.comparison in field.comparisons(rule.counts))
            val sentence = words.sentence(rule)
            assertFalse(sentence, "…" in sentence || "gone" in sentence)
        }
    }

    @Test
    fun `a rule from a newer server is kept whole and shown as what it is`() {
        val odd = listOf(
            """{"type":"condition","field":"mood","operator":"is","value":"blue"}""",
            """{"type":"condition","field":"title","operator":"rhymesWith","value":"blue"}""",
            """{"type":"condition","field":"title","operator":"is","value":"blue","weight":2}""",
            """{"type":"condition","field":"tags","operator":"includes","value":[1,2]}""",
            """{"type":"xor","children":[]}""", """{"type":"and"}""", """{"type":"not"}""", "7",
        )
        for (json in odd) {
            val value = parse(json)
            val rule = ShelfRule.of(value)
            assertEquals(ShelfRule.Unknown(value), rule)
            assertEquals(value, rule.json)
            assertEquals(ShelfWords.UNKNOWN, words.sentence(rule))
            // And inside a group, without taking the group with it.
            val group = ShelfRule.of(JsonObject(mapOf("type" to JsonPrimitive("and"), "children" to JsonArray(listOf(value)))))
            assertEquals(ShelfRule.Group(rules = listOf(ShelfRule.Unknown(value))), group)
        }
    }

    @Test
    fun `none of these is how the server's not is said`() {
        val title = ShelfRule.Condition("title", ShelfComparison.CONTAINS, ShelfValue.Text("A"))
        val pages = ShelfRule.Condition("pageCount", ShelfComparison.GREATER_THAN, ShelfValue.Number(300.0))
        for (rules in listOf(listOf(title), listOf(title, pages))) {
            val group = ShelfRule.Group(ShelfRule.Match.NONE, rules)
            assertEquals(group, ShelfRule.of(group.json))
            assertEquals("not", group.json.jsonObject.text("type"))
        }
    }

    @Test
    fun `rules are said as a person would`() {
        fun condition(
            field: String, comparison: ShelfComparison, value: ShelfValue? = null, qualifier: String? = null, counts: Boolean = false,
        ) = ShelfRule.Condition(field, comparison, value, qualifier, null, counts)
        val cases = listOf(
            condition("duration", ShelfComparison.LESS_THAN, ShelfValue.Number(21600.0)) to "Length is less than 6 hours",
            condition("duration", ShelfComparison.BETWEEN, ShelfValue.Between(ShelfValue.Number(5400.0), ShelfValue.Number(7260.0))) to
                "Length is between 1 hour 30 minutes and 2 hours 1 minute",
            condition("tags", ShelfComparison.EXCLUDES, ShelfValue.Items(listOf("t"))) to "Tags don’t include Fantasy",
            condition("tags", ShelfComparison.INCLUDES_ALL, ShelfValue.Items(listOf("t", "t", "t"))) to
                "Tags include all of Fantasy, Fantasy and Fantasy",
            condition("tags", ShelfComparison.INCLUDES, ShelfValue.Items(listOf("t", "t"))) to "Tags include Fantasy or Fantasy",
            condition("format", ShelfComparison.IS, ShelfValue.Text("missing-readaloud")) to "It has a read-along still to make",
            condition("authors", ShelfComparison.INCLUDES, ShelfValue.Items(listOf("p"))) to "Author is Lewis Carroll",
            condition("authors", ShelfComparison.GREATER_OR_EQUAL, ShelfValue.Number(2.0), counts = true) to
                "Number of authors is at least 2",
            condition("userRating", ShelfComparison.GREATER_OR_EQUAL, ShelfValue.Number(4.0)) to "Your rating is at least 4 stars",
            condition("userRating", ShelfComparison.GREATER_THAN, ShelfValue.Number(3.0), "prose") to
                "Your rating for Prose is more than 3 stars",
            condition("userRating", ShelfComparison.IS_EMPTY) to "Your rating isn’t there yet",
            condition("status", ShelfComparison.IS, ShelfValue.Text("s")) to "Status is Did not finish",
            condition("readingPosition", ShelfComparison.GREATER_THAN, ShelfValue.Number(0.5)) to "How far you’ve read is more than 50%",
            condition("duration", ShelfComparison.GREATER_THAN, ShelfValue.Reference(field = "pageCount", factor = 0.8)) to
                "Length is more than 80% of its pages",
            condition("creators", ShelfComparison.INTERSECTS, ShelfValue.Reference(qualifier = "nrt"), "aut") to
                "Author is also the narrator",
            condition("format", ShelfComparison.IS, ShelfValue.Text("readaloud")) to "It has a read-along",
            condition("title", ShelfComparison.CONTAINS, ShelfValue.Text("")) to "Title contains …",
        )
        for ((condition, sentence) in cases) assertEquals(sentence, words.sentence(condition))
    }

    @Test
    fun `dates are days, wherever the reader is`() {
        val day = LocalDate.of(2027, 1, 2)
        assertEquals(day, ShelfWords.day("2027-01-02"))
        assertEquals("2027-01-02", ShelfWords.text(day))
        assertEquals(day, ShelfWords.day("2027-01-02T10:00:00.000Z"))
        assertNull(ShelfWords.day("soon"))
    }

    @Test
    fun `no two comparisons for a field read the same`() {
        for (field in ShelfField.all) {
            for (counting in if (field.isCountable) listOf(false, true) else listOf(false)) {
                val choices = field.comparisons(counting).map { words.choice(it, field, counting) }
                assertEquals("${field.id}: $choices", choices.size, choices.toSet().size)
            }
        }
    }

    @Test
    fun `a comparison reads on from what goes before it`() {
        fun said(id: String, counting: Boolean = false): List<String> {
            val field = ShelfField.named(id)!!
            return field.comparisons(counting).map { "${ShelfWords.lead(field, counting)} ${words.choice(it, field, counting)}" }
        }
        assertEquals(
            listOf(
                "It is less than", "It is at most", "It is more than", "It is at least", "It is exactly", "It is not",
                "It is between", "It is not known", "It is known",
            ),
            said("duration"),
        )
        assertEquals(
            listOf(
                "It has any of", "It has all of", "It has none of", "It has none at all", "It has at least one",
                "It has one who is also the",
            ),
            said("authors"),
        )
        assertEquals("It is less than", said("authors", counting = true).first())
        assertEquals(listOf("It is any of", "It is none of", "It contains"), said("language").take(3))
        assertEquals(
            listOf("It is this", "It is not this", "It is any of", "It is none of", "It is not there yet", "It is there"),
            said("status"),
        )
        assertEquals(listOf("It has", "It doesn’t have", "It has any of", "It has none of"), said("format"))
        // The server's "after" has the day itself in it, and its "on" has no book.
        assertEquals(listOf("It is on or after", "It is before", "It is between", "It is not known", "It is known"), said("createdAt"))
    }

    @Test
    fun `every field has a first condition the server would take, once filled in`() {
        assertEquals(35, ShelfField.all.size)
        for (field in ShelfField.all) {
            val blank = field.blank()
            assertTrue(field.id, blank.comparison in field.comparisons())
            assertEquals(field.id, blank, ShelfRule.of(blank.json))
        }
        for (quick in ShelfQuickRule.all) assertEquals(quick.name, quick.condition, ShelfRule.of(quick.condition.json))
    }

    @Test
    fun `a shelf keeps its books in order, and says what it is`() {
        val holiday = shelf("Seaside holiday")
        assertFalse(holiday.isSmart)
        assertEquals(listOf(Captured301.book("The Time").uuid, Captured301.book("Alice").uuid), holiday.bookUuids)
        assertEquals("sun.max", ShelfIcon.symbol(holiday))
        assertEquals("#BF9100", holiday.color)
        assertEquals("line.3.horizontal.decrease", ShelfIcon.symbol(shelf("Groups")))
        assertEquals("books.vertical", ShelfIcon.symbol(Shelf("1", "N", icon = "one-of-next-years")))
        assertEquals(holiday, IssaJson.decodeFromString(Shelf.serializer(), IssaJson.encodeToString(Shelf.serializer(), holiday)))
        assertEquals("Date added, newest first", ShelfSort.of(shelf("Groups")).title)
        assertEquals("Title, A to Z", ShelfSort("title", false).title)
        assertEquals("Grade, best first", ShelfSort("alignmentGrade", true).title)
        assertEquals("Grade, worst first", ShelfSort("alignmentGrade", false).title)
        assertEquals(ShelfSort.standard, ShelfSort.all.first())
        assertTrue(Shelf.isSameName(" Lent Out", "lent out "))
    }

    /** The two apps read one list of fields and pictures, said the same way. */
    @Test
    fun `the fields and the pictures are the iPhone's`() {
        val models = Fixtures.core("").resolve("../../Sources/IssaCore/Model").normalize()
        val fields = models.resolve("ShelfField.swift").readText()
        val declared = Regex("""\.init\(id: "(\w+)", name: "([^"]+)", group""").findAll(fields).map { it.groupValues[1] to it.groupValues[2] }
        assertEquals(declared.toList(), ShelfField.all.map { it.id to it.name })
        val icons = Regex("""^ {8}"([\w-]+)": "([\w.]+)",$""", RegexOption.MULTILINE).findAll(models.resolve("Shelf.swift").readText())
        assertEquals(icons.associate { it.groupValues[1] to it.groupValues[2] }, ShelfIcon.symbols)
        assertEquals(55, ShelfIcon.symbols.size)
    }
}

/** Storyteller 3 lets whoever runs the server add statuses of their own. */
class CustomStatusTest {
    @Test
    fun `the server's list is shown in its own words, the last one too`() {
        val statuses = Captured301.statuses
        assertEquals(
            listOf("To read", "Reading", "Read", "Did not finish", "Lent to a friend", "Someday"), statuses.map { it.displayName },
        )
        val menu = BookMenu.resolve(Captured301.book("The Time"), BookMenu.Inputs(isSignedIn = true, statuses = statuses))
        val choices = menu.sections.flatten().filterIsInstance<BookMenu.Item.MarkAs>().single().choices
        assertEquals(statuses.map { it.displayName }, choices.map { it.status.displayName })
        assertEquals("a middle row", listOf("Lent to a friend"), choices.filter { it.isCurrent }.map { it.status.displayName })
    }

    /** The server moves a book on from To read and Reading, and from nothing. */
    @Test
    fun `a place saved in a book with one is not a reason to change it`() {
        for (progress in listOf(0.1, 0.99)) {
            val place = ReadiumLocator("a", "application/xhtml+xml", locations = ReadiumLocator.Locations(totalProgression = progress))
            for (status in Captured301.statuses) {
                assertNull(status.name, StatusAdvance.statusToSet(place, status, ServerGeneration.V3, Captured301.statuses))
            }
        }
    }

    @Test
    fun `a refresh brings the server's, and keeps one this device has yet to send`() {
        val someday = Captured301.statuses.last()
        val server = Captured301.book("Alice")
        val mine = server.copy(status = someday)
        assertEquals(someday.uuid, mine.reconciled(server, keepingStatus = true).status?.uuid)
        assertEquals("Did not finish", mine.reconciled(server).status?.name)
    }

    /** Deleting one on the website takes it from every book that had it. */
    @Test
    fun `a book whose status was deleted has none, and is filed by where it was left`() {
        val book = Captured301.book("Alice").copy(status = null, position = null)
        assertEquals(LibraryArrangement.Stage.TO_READ, LibraryArrangement.stage(book))
        val place = ReadiumLocator("a", "application/xhtml+xml", locations = ReadiumLocator.Locations(totalProgression = 0.4))
        assertEquals(LibraryArrangement.Stage.READING, LibraryArrangement.stage(book.copy(position = StoredPosition(locator = place, timestamp = 1.0))))
    }

    @Test
    fun `every book is under one of the three filters, whatever its status is called`() {
        val books = fixtureBooks("v3/3-0-1/books")
        assertEquals(books.size, StagedBooks(books, Captured301.statuses).sections.sumOf { it.books.size })
    }
}
