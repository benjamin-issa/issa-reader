package com.benjaminissa.issareader.app.ui.fixture

import com.benjaminissa.issareader.core.IssaJson
import com.benjaminissa.issareader.core.networking.Endpoint
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive

/**
 * What Storyteller 3 adds to [FixtureServer]'s answers: the iPhone's
 * `Storyteller3Fixture`, answer for answer. Shelves the reader fills and ones
 * rules fill, a book with a review and a score in each category, read-alongs
 * in every state a page draws, and two statuses of the server's own making.
 *
 * It keeps what it is sent, as a server does, so a test can read back which
 * book and which shelf a tap reached. One is made for each launch.
 */
class Storyteller3(private val canMakeReadAlongs: Boolean = true) {
    /** Every change asked for, as "PUT /path" and its body, in order. */
    val changes = mutableListOf<Pair<String, String>>()

    private val shelves = linkedMapOf<String, JsonObject>()
    private val ratings = linkedMapOf<String, JsonObject>()
    private val statuses = mutableMapOf<String, String>()
    private val making = mutableSetOf<String>()

    init {
        fun shelf(uuid: String, name: String, books: List<String>, icon: String? = null, color: String? = null, rules: String? = null) {
            shelves[uuid] = buildJsonObject {
                put("uuid", JsonPrimitive(uuid))
                put("name", JsonPrimitive(name))
                put("icon", icon?.let(::JsonPrimitive) ?: JsonNull)
                put("color", color?.let(::JsonPrimitive) ?: JsonNull)
                put("filter", rules?.let(IssaJson::parseToJsonElement) ?: JsonNull)
                put("orderBy", JsonPrimitive(if (rules == null) "position" else "title"))
                put("orderDirection", JsonPrimitive("asc"))
                put("limitCount", JsonNull)
                put("books", entries(books))
            }
        }
        shelf(FAVOURITES, "Favourites", listOf(TIME_WAR, FixtureLibrary.READALONG_UUID, PRIDE), "heart", "#d64550")
        shelf(RAINY, "Rainy afternoons", listOf(FRANKENSTEIN, DRACULA), "coffee", "#f2c14e")
        shelf(CLUB, "Book club", listOf(PRIDE), "users")
        shelf(GOTHIC, "Gothic and still to read", listOf(BALLAD, DRACULA, FRANKENSTEIN), "moon", "#26355d", GOTHIC_RULES)
        ratings[TIME_WAR] = IssaJson.parseToJsonElement(
            """{"uuid":"rating-1","bookUuid":"$TIME_WAR","rating":4.5,"review":"Two rivals write to each other across the centuries, and every letter is a small wonder. I read the last third in one sitting.","dimensions":{"plot":4,"characters":5,"prose":5,"narration":3.5,"world":4}}""",
        ).jsonObject
        statuses[FRANKENSTEIN] = "Did not finish"
        making += PRIDE
    }

    /** Held, and no change is answered until it is let go: what a slow server is to a reader who goes on. */
    @Volatile var hold: CountDownLatch? = null

    /** Whether a change to a shelf is one the server will not have. */
    @Volatile var refusesShelves = false

    /** What the server answers, or null for what [FixtureServer] answers itself. */
    fun answer(method: String, path: String, body: String, filter: String?): Pair<Int, String>? {
        if (method != "GET") {
            synchronized(this) { changes += "$method $path" to body }
            hold?.await(20, TimeUnit.SECONDS)
            if (refusesShelves && path.startsWith(Endpoint.V3.shelves)) return 500 to ""
        }
        return synchronized(this) { reply(method, path, body, filter) }
    }

    private fun reply(method: String, path: String, body: String, filter: String?): Pair<Int, String>? {
        val shelf = Regex("^${Endpoint.V3.shelves}/([^/]+)$").find(path)?.groupValues?.get(1)
        val shelfBooks = Regex("^${Endpoint.V3.shelves}/([^/]+)/books$").find(path)?.groupValues?.get(1)
        val book = Regex("^${Endpoint.books}/([^/]+)(/.*)?$").find(path)?.groupValues
        return when {
            path == Endpoint.user -> 200 to """{"id":"fixture-user","name":"Sweep","username":"sweep","readOnly":false,"permissions":{"bookList":true,"bookDownload":true,"bookRead":true,"bookProcess":$canMakeReadAlongs}}"""
            path == Endpoint.V3.serverPublic -> 200 to """{"id":"fixture","publicUrl":null,"capabilities":["progress-sync","readaloud-process"],"publicKey":"fixture"}"""
            path == Endpoint.V3.serverDetails -> 200 to """{"id":"fixture","name":"Storyteller","version":"3.0.1","capabilities":[]}"""
            path == Endpoint.statuses -> 200 to STATUSES
            path == Endpoint.userRatings -> 200 to JsonArray(ratings.values.toList()).toString()
            path == Endpoint.V3.userSettings -> 200 to CATEGORIES
            path == Endpoint.V3.libraryCounts -> 200 to JsonObject(mapOf("shelves" to JsonObject(shelves.mapValues { JsonPrimitive(booksOn(it.value).size) }))).toString()
            path == Endpoint.books -> 200 to JsonArray(books()).toString()
            path == Endpoint.V3.shelfPreview -> 200 to named(listOf(BALLAD, DRACULA, FRANKENSTEIN))
            path == Endpoint.V3.shelves && method == "POST" -> 201 to save("shelf-${shelves.size + 1}", body).toString()
            path == Endpoint.V3.shelves -> 200 to JsonArray(shelves.values.toList()).toString()
            shelf != null && method == "DELETE" -> (204 to "").also { shelves.remove(shelf) }
            shelf != null && method == "PUT" -> 200 to save(shelf, body).toString()
            shelf != null -> shelves[shelf]?.let { 200 to it.toString() } ?: (404 to "")
            shelfBooks != null -> {
                val titled = filter?.let { IssaJson.parseToJsonElement(it).jsonObject["value"]?.jsonPrimitive?.content }
                200 to named(booksOn(shelves.getValue(shelfBooks)).filter { titled == null || title(it) == titled })
            }
            book != null && book[2] == "/rating" && method == "GET" -> ratings[book[1]]?.let { 200 to it.toString() } ?: (404 to "")
            book != null && book[2] == "/rating" && method == "DELETE" -> (204 to "").also { ratings.remove(book[1]) }
            book != null && book[2] == "/rating" -> {
                val now = ratings[book[1]].orEmpty() + IssaJson.parseToJsonElement(body).jsonObject
                ratings[book[1]] = JsonObject(now + ("bookUuid" to JsonPrimitive(book[1])))
                200 to ratings.getValue(book[1]).toString()
            }
            book != null && book[2] == "/status" -> {
                val status = IssaJson.parseToJsonElement(body).jsonObject.values.first().jsonPrimitive.content
                statuses[book[1]] = status.removePrefix("status-")
                204 to ""
            }
            book != null && book[2] == "/process" -> {
                if (method == "DELETE") making -= book[1] else making += book[1]
                204 to ""
            }
            book != null && book[2].isEmpty() -> books().firstOrNull { it.text("uuid") == book[1] }?.let { 200 to it.toString() }
            else -> null
        }
    }

    fun shelf(uuid: String): JsonObject = synchronized(this) { shelves.getValue(uuid) }

    fun booksOn(uuid: String): List<String> = booksOn(shelf(uuid))

    /** The shelf of that name, for one a test made. */
    fun shelfNamed(name: String): JsonObject? = synchronized(this) { shelves.values.firstOrNull { it.text("name") == name } }

    fun rating(book: String): JsonObject? = synchronized(this) { ratings[book] }

    private fun save(uuid: String, body: String): JsonObject {
        val change = IssaJson.parseToJsonElement(body).jsonObject
        val now = shelves[uuid] ?: JsonObject(mapOf("uuid" to JsonPrimitive(uuid), "books" to JsonArray(emptyList())))
        val books = change["books"]?.jsonArray?.map { it.jsonPrimitive.content }
        return JsonObject(now + change + (if (books != null) mapOf("books" to entries(books)) else emptyMap())).also { shelves[uuid] = it }
    }

    /** The fixture's catalogue as version 3 sends it: read-alongs with a grade, one being made again, one that stopped. */
    private fun books(): List<JsonObject> = IssaJson.parseToJsonElement(FixtureLibrary.booksJson).jsonArray.map { row ->
        val fields = row.jsonObject.toMutableMap()
        val uuid = row.jsonObject.text("uuid")!!
        statuses[uuid]?.let { name -> fields["status"] = status(name) }
        (fields["readaloud"] as? JsonObject)?.let {
            fields["readaloud"] = JsonObject(it + ("status" to JsonPrimitive("ALIGNED")))
            fields["alignmentSummary"] = summary(if (uuid == PRIDE) "C" else "A", if (uuid == PRIDE) 74.2 else 96.4, if (uuid == PRIDE) 81.0 else 97.8)
            // Both halves are there, so it can be made again.
            fields["audiobook"] = IssaJson.parseToJsonElement("""{"uuid":"$uuid-audiobook","filepath":"$uuid.m4b","missing":false,"identifiers":[]}""")
        }
        if (uuid in making) {
            fields["processingJob"] = IssaJson.parseToJsonElement("""{"status":"RUNNING","stage":"TRANSCRIBE_CHAPTERS","progress":0.42}""")
        }
        JsonObject(fields)
    }

    companion object {
        const val TIME_WAR = "33333333-3333-4333-8333-333333333333"
        const val FRANKENSTEIN = "22222222-2222-4222-8222-222222222222"
        const val DRACULA = "44444444-4444-4444-8444-444444444444"
        const val PRIDE = "55555555-5555-4555-8555-555555555555"
        const val BALLAD = "66666666-6666-4666-8666-666666666666"

        const val FAVOURITES = "shelf-favourites"
        const val RAINY = "shelf-rainy"
        const val CLUB = "shelf-club"
        const val GOTHIC = "shelf-gothic"

        private const val STATUSES =
            """[{"uuid":"status-To read","name":"To read","label":"To read","isDefault":true},
                {"uuid":"status-Reading","name":"Reading","label":"Reading","isDefault":false},
                {"uuid":"status-Finished","name":"Finished","label":"Finished","isDefault":false},
                {"uuid":"status-Did not finish","name":"Did not finish","label":"Did not finish","isDefault":false},
                {"uuid":"status-Lent out","name":"Lent out","label":"Lent out","isDefault":false}]"""

        private const val CATEGORIES =
            """{"ratingDimensions":[{"id":"plot","label":"Plot"},{"id":"characters","label":"Characters"},
                {"id":"prose","label":"Prose"},{"id":"narration","label":"Narration"},{"id":"world","label":"World building"}]}"""

        /** Every shape a rule's line is drawn in: a list of names, words, a number, a date, and a group of its own. */
        private const val GOTHIC_RULES =
            """{"type":"and","children":[
                {"type":"condition","field":"series","operator":"includes","value":["series-Gothic Horror"]},
                {"type":"condition","field":"title","operator":"contains","value":"the"},
                {"type":"condition","field":"pageCount","operator":"lessThan","value":600},
                {"type":"or","children":[
                  {"type":"condition","field":"status","operator":"isAnyOf","value":["status-To read"]},
                  {"type":"condition","field":"status","operator":"isAnyOf","value":["status-Did not finish"]}]}]}"""

        private fun entries(books: List<String>) = JsonArray(
            books.mapIndexed { index, uuid -> JsonObject(mapOf("bookUuid" to JsonPrimitive(uuid), "position" to JsonPrimitive(index))) },
        )

        private fun booksOn(shelf: JsonObject) = shelf.getValue("books").jsonArray.mapNotNull { it.jsonObject.text("bookUuid") }

        private fun named(uuids: List<String>) = JsonArray(uuids.map { JsonObject(mapOf("uuid" to JsonPrimitive(it))) }).toString()

        private fun title(uuid: String) = FixtureLibrary.books.first { it.uuid == uuid }.title

        private fun status(name: String) = JsonObject(mapOf("uuid" to JsonPrimitive("status-$name"), "name" to JsonPrimitive(name)))

        private fun summary(grade: String, sentences: Double, audio: Double) = JsonObject(
            mapOf("grade" to JsonPrimitive(grade), "sentenceCoverage" to JsonPrimitive(sentences), "audioCoverage" to JsonPrimitive(audio)),
        )

        private fun JsonObject.text(key: String): String? = (this[key] as? JsonPrimitive)?.contentOrNull

        private fun JsonObject?.orEmpty(): Map<String, JsonElement> = this ?: emptyMap()
    }
}
