package com.benjaminissa.issareader.core.sync

import com.benjaminissa.issareader.core.IssaJson
import com.benjaminissa.issareader.core.Stub
import com.benjaminissa.issareader.core.bodyText
import com.benjaminissa.issareader.core.fixtureBooks
import com.benjaminissa.issareader.core.fixtureStatuses
import com.benjaminissa.issareader.core.fixture
import com.benjaminissa.issareader.core.model.Book
import com.benjaminissa.issareader.core.model.LibraryNames
import com.benjaminissa.issareader.core.model.RatingDimension
import com.benjaminissa.issareader.core.model.Shelf
import com.benjaminissa.issareader.core.model.ShelfComparison
import com.benjaminissa.issareader.core.model.ShelfField
import com.benjaminissa.issareader.core.model.ShelfQuickRule
import com.benjaminissa.issareader.core.model.ShelfRule
import com.benjaminissa.issareader.core.model.ShelfValue
import com.benjaminissa.issareader.core.networking.ApiClient
import com.benjaminissa.issareader.core.networking.TokenProviding
import com.benjaminissa.issareader.core.store.LibraryStore
import com.benjaminissa.issareader.core.stubHttp
import java.net.URI
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import kotlinx.serialization.builtins.ListSerializer
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import okhttp3.Request
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

/** A server that keeps shelves, as 3.0.1 does: partial changes, whole lists. */
private class ShelfServer {
    val shelves = mutableListOf<Map<String, JsonElement>>()

    /** Smart shelf → every book it gathers. */
    val gathers = mutableMapOf<String, List<String>>()
    val requests = mutableListOf<String>()
    var refuses = emptySet<String>()
    var hasShelves = true
    @Volatile var delayMillis = 0L
    private var made = 0

    @Synchronized
    fun books(uuid: String): List<String> = shelves.first { it.text("uuid") == uuid }["books"]!!.jsonArray
        .map { it.jsonObject["bookUuid"]!!.jsonPrimitive.content }

    fun answer(request: Request): Stub {
        if (delayMillis > 0) Thread.sleep(delayMillis)
        val (status, body) = synchronized(this) { reply(request) }
        return Stub.Answer(status, body.toString())
    }

    private fun reply(request: Request): Pair<Int, JsonElement> {
        val path = request.url.encodedPath.removePrefix("/api/v2/")
        val line = "${request.method} $path"
        requests += line
        if (!hasShelves) return 404 to JsonNull
        if (line in refuses) return 500 to JsonNull
        val sent = request.bodyText()?.takeIf { it.isNotEmpty() }?.let { IssaJson.parseToJsonElement(it).jsonObject }.orEmpty()
            .mapValues { (key, value) -> if (key == "books") placed(value.jsonArray.map { it.jsonPrimitive.content }) else value }
        if (path == "library/counts") {
            return 200 to JsonObject(mapOf("shelves" to JsonObject(gathers.mapValues { JsonPrimitive(it.value.size) })))
        }
        if (path == "shelves") {
            if (request.method != "POST") return 200 to JsonArray(shelves.map(::JsonObject))
            made += 1
            val shelf = mapOf("uuid" to JsonPrimitive("made-$made"), "filter" to JsonNull, "books" to JsonArray(emptyList())) + sent
            shelves += shelf
            return 201 to JsonObject(shelf)
        }
        val parts = path.split("/")
        val index = shelves.indexOfFirst { it.text("uuid") == parts[1] }
        if (index < 0) return 404 to JsonNull
        if (parts.size == 3) {
            var books = gathers[parts[1]].orEmpty()
            request.url.queryParameter("filter")?.let { filter ->
                val rule = ShelfRule.of(IssaJson.parseToJsonElement(filter)) as ShelfRule.Condition
                // Its title is small in A to Z alone, and the one asked for in full.
                fun small(title: String) = title.map { if (it in 'A'..'Z') it.lowercaseChar() else it }.joinToString("")
                books = books.filter { small(it) == (rule.value as ShelfValue.Text).text.lowercase() }
            }
            val limit = request.url.queryParameter("limit")?.toInt() ?: Int.MAX_VALUE
            return 200 to JsonArray(books.take(limit).map { JsonObject(mapOf("uuid" to JsonPrimitive(it))) })
        }
        when (request.method) {
            "PUT" -> shelves[index] = shelves[index] + sent
            "DELETE" -> {
                shelves.removeAt(index)
                return 204 to JsonNull
            }
        }
        return 200 to JsonObject(shelves[index])
    }

    companion object {
        fun Map<String, JsonElement>.text(key: String) = this[key]?.jsonPrimitive?.content
        fun placed(books: List<String>) = JsonArray(
            books.mapIndexed { index, book -> JsonObject(mapOf("bookUuid" to JsonPrimitive(book), "position" to JsonPrimitive(index))) },
        )

        fun shelf(uuid: String, name: String, books: List<String> = emptyList(), smart: Boolean = false): Map<String, JsonElement> = mapOf(
            "uuid" to JsonPrimitive(uuid), "name" to JsonPrimitive(name), "icon" to JsonPrimitive("sun"), "color" to JsonPrimitive("#BF9100"),
            "filter" to if (smart) buildJsonObject { put("type", JsonPrimitive("and")); put("children", JsonArray(emptyList())) } else JsonNull,
            "books" to placed(books),
        )
    }
}

/** The Swift client's `ShelfModelTests.swift`, case for case. */
class ShelfModelTest {
    @get:Rule
    val folder = TemporaryFolder()

    private object Tokens : TokenProviding {
        override suspend fun currentToken(): String = "test-token"
        override suspend fun invalidate() {}
    }

    private val server = ShelfServer()
    private val client = ApiClient(baseUrl = URI("https://storyteller.test"), tokens = Tokens, http = stubHttp(server::answer))
    private val store by lazy { LibraryStore(serverKey = "http://example.test", directory = folder.root) }
    private val model = ShelfModel()
    private val now get() = model.state.value

    @After
    fun closes() = store.close()

    private fun opened(change: ShelfServer.() -> Unit = {}, test: suspend CoroutineScope.() -> Unit) = runBlocking {
        server.shelves += listOf(
            ShelfServer.shelf("one", "Holiday", listOf("a", "b")), ShelfServer.shelf("two", "Aloud", listOf("b", "c", "d")),
            ShelfServer.shelf("three", "Comfort", listOf("d")), ShelfServer.shelf("short", "Short ones", smart = true),
        )
        server.gathers["short"] = listOf("b", "c", "e", "f", "g", "h")
        server.change()
        model.open(client, store)
        model.refresh()
        test()
    }

    private fun book(uuid: String): Book = IssaJson.decodeFromString(
        Book.serializer(),
        """{"uuid":"$uuid","title":"$uuid","authors":[],"narrators":[],"creators":[],"series":[],"tags":[],"collections":[],"identifiers":[]}""",
    )
    private fun names() = now.shelves?.map { it.name }
    private fun holding(uuid: String) = now.holding(uuid).map { it.name }

    private suspend fun refuses(change: suspend () -> Unit) {
        try {
            change()
        } catch (_: Exception) {
            return
        }
        fail("the change was taken")
    }

    @Test
    fun `every shelf comes, with how many it holds and its first covers`() = opened {
        assertEquals(listOf("Holiday", "Aloud", "Comfort", "Short ones"), names())
        assertEquals(listOf(2, 3, 1, 6), now.shelves?.map { now.count(it) })
        val short = now.shelf("short")!!
        assertEquals(listOf("b", "c", "e", "f"), now.bookUuids(short))
        model.load(short)
        assertEquals(6, now.bookUuids(short).size)
        // Another refresh does not shorten what its page asked for.
        model.refresh()
        assertEquals(6, now.bookUuids(short).size)
        // And without a connection, they are there from before.
        server.refuses = setOf("GET shelves")
        val later = ShelfModel()
        later.open(client, store)
        later.refresh()
        assertEquals(now.shelves, later.state.value.shelves)
        assertEquals(6, later.state.value.bookUuids(short).size)
    }

    @Test
    fun `a server with no shelves has none, which is not an empty list`() = opened({ hasShelves = false }) {
        assertNull(now.shelves)
    }

    @Test
    fun `a book's page names the shelves it is on, filled and smart, the middle one and the last`() = opened {
        assertEquals(listOf("Holiday", "Aloud"), holding("b"))
        model.findSmartShelves(book("b"))
        assertEquals(listOf("Holiday", "Aloud", "Short ones"), holding("b"))
        model.findSmartShelves(book("d"))
        assertEquals(listOf("Aloud", "Comfort"), holding("d"))
        // Not asked again until something a rule can be about has changed.
        val asked = server.requests.size
        model.findSmartShelves(book("b"))
        assertEquals(asked, server.requests.size)
        model.forgetSmartShelves("b")
        server.gathers.clear()
        model.findSmartShelves(book("b"))
        assertEquals(listOf("Holiday", "Aloud"), holding("b"))
    }

    /** The server's count is of the books that match, and the shelf keeps to fewer. */
    @Test
    fun `a shelf that keeps to so many says so many`() = opened({ shelves[3] = shelves[3] + ("limitCount" to JsonPrimitive(4)) }) {
        assertEquals(4, now.count(now.shelf("short")!!))
        server.gathers["short"] = listOf("b", "c")
        model.refresh()
        assertEquals(2, now.count(now.shelf("short")!!))
    }

    @Test
    fun `a title the server would not find again by itself is still found`() = opened {
        for (title in listOf("Élan", "1+1", "Ø & Å", "Plain")) {
            server.gathers["short"] = listOf("b", title, "z")
            model.refresh()
            model.findSmartShelves(book(title))
            assertEquals(title, listOf("Short ones"), holding(title))
            model.findSmartShelves(book("Another"))
            assertEquals(emptyList<String>(), holding("Another"))
        }
    }

    /** A book can match and still come after the last one there is room for. */
    @Test
    fun `a shelf that keeps to so many is asked for them, and not whether the book matches`() = opened({
        shelves[3] = shelves[3] + ("limitCount" to JsonPrimitive(3))
        gathers["short"] = listOf("b", "c", "e")
    }) {
        model.findSmartShelves(book("h"))
        assertTrue(holding("h").isEmpty())
        assertEquals("GET shelves/short/books", server.requests.last())
    }

    private fun ticks(uuid: String) = opened {
        val others = listOf("one", "two", "three") - uuid
        val before = server.books(uuid)
        val beforeOthers = others.map(server::books)
        model.put(listOf("x"), true, uuid)
        assertEquals(before + "x", server.books(uuid))
        assertEquals(before + "x", now.shelf(uuid)?.bookUuids)
        assertEquals(JsonPrimitive("sun"), server.shelves.first { it["uuid"] == JsonPrimitive(uuid) }["icon"])
        model.put(listOf("d"), false, uuid)
        assertEquals(before - "d" + "x", server.books(uuid))
        assertEquals(beforeOthers, others.map(server::books))
    }

    @Test
    fun `a tick goes on the middle shelf, and leaves the rest of it alone`() = ticks("two")

    @Test
    fun `a tick goes on the last shelf, and leaves the rest of it alone`() = ticks("three")

    /**
     * Each change sends the whole list. Two at once, each from the list as it
     * was before either, left only the second.
     */
    @Test
    fun `two ticks one after the other are both kept`() = opened({ delayMillis = 30 }) {
        listOf(
            async { model.put(listOf("x"), true, "one") },
            async { model.put(listOf("y"), true, "one") },
            async { model.put(listOf("a"), false, "one") },
        ).awaitAll()
        assertEquals(setOf("b", "x", "y"), server.books("one").toSet())
        assertEquals(setOf("b", "x", "y"), now.shelf("one")!!.bookUuids.toSet())
    }

    @Test
    fun `what another device put on the shelf since is kept`() = opened {
        server.shelves[0] = ShelfServer.shelf("one", "Holiday", listOf("a", "b", "website"))
        model.put(listOf("x"), true, "one")
        assertEquals(listOf("a", "b", "website", "x"), server.books("one"))
        assertEquals(listOf("a", "b", "website", "x"), now.shelf("one")?.bookUuids)
    }

    @Test
    fun `a change the server will not have is put back, and said to have failed`() = opened({ refuses = setOf("PUT shelves/two") }) {
        refuses { model.put(listOf("x"), true, "two") }
        assertEquals(listOf("b", "c", "d"), now.shelf("two")?.bookUuids)
        refuses { model.put(listOf("c"), false, "two") }
        assertEquals("back where it was, and not at the end", listOf("b", "c", "d"), now.shelf("two")?.bookUuids)
        assertEquals(listOf("a", "b"), now.shelf("one")?.bookUuids)
    }

    /** The second took its "before" from a screen the first had already changed. */
    @Test
    fun `two changes the server will not have are both put back`() = opened({ refuses = setOf("PUT shelves/two"); delayMillis = 20 }) {
        val changes = listOf(
            async { runCatching { model.put(listOf("x"), true, "two") } }, async { runCatching { model.put(listOf("c"), false, "two") } },
        )
        for (change in changes) assertTrue(change.await().isFailure)
        assertEquals(listOf("b", "c", "d"), now.shelf("two")?.bookUuids)
        assertEquals(listOf("b", "c", "d"), server.books("two"))
    }

    @Test
    fun `shelves are made, renamed and deleted, the right one each time`() = opened {
        val made = model.create("New", listOf("c"))
        assertEquals(made, now.shelves?.last())
        assertEquals(listOf("c"), made.bookUuids)
        assertTrue(now.isTaken(" new "))
        assertFalse(now.isTaken("new", except = made.uuid))
        model.rename("two", "Out loud")
        assertEquals(listOf("Holiday", "Out loud", "Comfort", "Short ones", "New"), names())
        assertEquals(listOf("b", "c", "d"), server.books("two"))
        model.delete("three")
        assertEquals(listOf("Holiday", "Out loud", "Short ones", "New"), names())
        assertEquals(listOf("one", "two", "short", "made-1"), server.shelves.map { it["uuid"]!!.jsonPrimitive.content })
    }

    @Test
    fun `new rules are saved with their order and limit, and what they gather is asked again`() = opened {
        model.findSmartShelves(book("b"))
        val rules = ShelfRule.Group(ShelfRule.Match.ANY, listOf(ShelfQuickRule.all[1].condition))
        val before = now.shelf("short")!!
        val short = before.copy(filter = rules, orderBy = "title", orderDirection = "asc", limitCount = 25)
        server.gathers["short"] = listOf("z")
        model.saveRules(short, before)
        val saved = server.shelves[3]
        assertEquals(rules.json, saved["filter"])
        assertEquals(JsonPrimitive("title"), saved["orderBy"])
        assertEquals(JsonPrimitive(25), saved["limitCount"])
        assertEquals(JsonPrimitive("Short ones"), saved["name"])
        assertEquals(1, now.count(short))
        assertEquals(listOf("Holiday", "Aloud"), holding("b"))
        // The rules changed on the website since, and here only how many.
        val website = ShelfRule.Group(ShelfRule.Match.ALL, listOf(ShelfQuickRule.all[0].condition)).json
        server.shelves[3] = server.shelves[3] + ("filter" to website)
        val current = now.shelf("short")!!
        model.saveRules(current.copy(limitCount = 5), current)
        assertEquals(website, server.shelves[3]["filter"])
        assertEquals(JsonPrimitive(5), server.shelves[3]["limitCount"])
    }

    @Test
    fun `a reader who signs out takes their shelves, even ones on their way`() = opened({ delayMillis = 50 }) {
        val late = launch { model.refresh() }
        delay(10)
        model.close()
        store.clearAccountData()
        late.join()
        assertNull(now.shelves)
        assertNull(store.accountValue(LibraryStore.AccountKey.shelves))
    }

    @Test
    fun `a rule's choices are this library's, by name`() {
        val names = LibraryNames(
            fixtureBooks("v3/3-0-1/books"), fixtureStatuses("v3/3-0-1/statuses"), listOf(RatingDimension("prose", "Prose")),
        )
        fun options(field: String) = names.options(ShelfField.named(field)!!).map { it.name }
        assertEquals(listOf("To read", "Reading", "Read", "Did not finish", "Lent to a friend", "Someday"), options("status"))
        assertTrue("Lewis Carroll" in options("authors"))
        assertFalse("Lewis Carroll" in options("narrators"))
        assertTrue("Lewis Carroll" in options("creators"))
        assertEquals(listOf("S", "A", "B", "C", "D", "F"), options("alignmentGrade"))
        assertEquals(listOf("Prose"), names.ratingDimensions.map { it.name })
        // Without the server's own list, the books say what theirs are called.
        val offline = LibraryNames(fixtureBooks("v3/3-0-1/books"), emptyList(), emptyList())
        val known = offline.options(ShelfField.named("status")!!).first()
        val rule = ShelfRule.Condition("status", ShelfComparison.IS, ShelfValue.Text(known.id))
        assertEquals("Status is ${known.name}", offline.words.sentence(rule))
        val every = IssaJson.decodeFromString(ListSerializer(Shelf.serializer()), fixture("v3/3-0-1/shelves"))
            .first { it.name == "Every kind of rule" }
        for (rule in every.rules.rules) {
            val sentence = names.words.sentence(rule)
            assertFalse(sentence, "gone" in sentence)
        }
    }
}
