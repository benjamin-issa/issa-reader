package com.benjaminissa.issareader.core.sync

import com.benjaminissa.issareader.core.InMemoryKeyValueStore
import com.benjaminissa.issareader.core.IssaJson
import com.benjaminissa.issareader.core.Stub
import com.benjaminissa.issareader.core.bodyText
import com.benjaminissa.issareader.core.model.BookFormat
import com.benjaminissa.issareader.core.model.ReadiumLocator
import com.benjaminissa.issareader.core.model.StoredPosition
import com.benjaminissa.issareader.core.networking.ApiClient
import com.benjaminissa.issareader.core.networking.Endpoint
import com.benjaminissa.issareader.core.networking.TokenProviding
import com.benjaminissa.issareader.core.store.LibraryStore
import com.benjaminissa.issareader.core.stubHttp
import kotlinx.coroutines.runBlocking
import kotlinx.serialization.json.double
import kotlinx.serialization.json.int
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.net.URI
import java.util.concurrent.CopyOnWriteArrayList

/**
 * A place as Storyteller 3 keeps one: what is said in it, how it is read back,
 * and which servers are sent one. The Swift client's `ProgressDocumentTests` and
 * `ProgressRouteTests`, case for case. The documents are as web-v3.0.1 answered
 * them.
 */
class ProgressDocumentTest {
    @get:Rule
    val folder = TemporaryFolder()

    private val device = ProgressDocument.Device("urn:uuid:test", "Issa Reader on Android")
    private val at = 1_798_856_309_314.0

    private fun text(fragment: String? = null, source: Int? = null) = ReadiumLocator(
        href = "OEBPS/text/ch2.xhtml", type = "application/xhtml+xml", title = "Chapter 2",
        locations = ReadiumLocator.Locations(
            fragments = fragment?.let { listOf(it) }, progression = 0.2, totalProgression = 0.4,
            charOffset = source?.let { it - 700 }, sourceOffset = source,
        ),
        text = ReadiumLocator.Text(highlight = "Chapter 2 sentence 11"),
    )

    private fun audio(href: String, seconds: Double?) = ReadiumLocator(
        href = href, type = "audio/mpeg",
        locations = ReadiumLocator.Locations(
            fragments = seconds?.let(ReadiumLocator::timeFragment)?.let { listOf(it) },
            progression = 0.1, totalProgression = 0.05,
        ),
    )

    private fun references(locator: ReadiumLocator) = ProgressDocument.of(locator, at, device)?.references

    @Test
    fun `a page is said by its character in the file, and not by the element after it`() {
        assertEquals(listOf("OEBPS/text/ch2.xhtml#char=1600"), references(text("ch2-s11", 1600)))
        assertEquals(listOf("OEBPS/text/ch2.xhtml#ch2-s11"), references(text("ch2-s11")))
        // A fraction of a chapter is no place the server could find again.
        assertNull(references(text()))
        // Nor is an id it would read as something else.
        assertNull(references(text("char=12")))
        assertNull(references(text("epubcfi(/6/4)")))
    }

    @Test
    fun `a listening place is said by its file and seconds`() {
        assertEquals(listOf("OEBPS/Audio/track%201.mp3#t=12.5"), references(audio("OEBPS/Audio/track 1.mp3", 12.5)))
        assertEquals(listOf("a.mp3#t=0"), references(audio("a.mp3", 0.0)))
        assertNull(references(audio("a.mp3", null)))
    }

    @Test
    fun `a path is encoded once, whether or not it already was`() {
        assertEquals("OEBPS/a%20b.xhtml", ProgressDocument.path("OEBPS/a b.xhtml"))
        assertEquals("OEBPS/a%20b.xhtml", ProgressDocument.path("/OEBPS/a%20b.xhtml#x"))
        assertEquals("100%25.mp3", ProgressDocument.path("100%.mp3"))
        assertEquals("Part%201%3A%20Dawn.mp3", ProgressDocument.path("Part 1: Dawn.mp3"))
        // As `encodeURIComponent` writes each. 3.0.1 took a comma left bare and
        // matched the place to nothing.
        assertEquals(
            "OEBPS/Audio/Tr%202%2C%20a%20%26%20b's%20(x)%3D%2B%40%3B%24!*~.mp3",
            ProgressDocument.path("OEBPS/Audio/Tr 2, a & b's (x)=+@;\$!*~.mp3"),
        )
        assertEquals("%C3%9Cnder.mp3", ProgressDocument.path("Ünder.mp3"))
        assertNull(ProgressDocument.path(""))
        assertNull(ProgressDocument.path("https://elsewhere.test/a.mp3"))
    }

    @Test
    fun `a timestamp goes to the server and comes back to the millisecond`() {
        for (milliseconds in listOf(0L, 1, 999, 1_798_856_309_000, 1_798_856_309_001, 1_798_856_309_314, 1_798_856_309_999)) {
            val string = requireNotNull(ProgressDocument.string(milliseconds.toDouble()))
            assertEquals(string, milliseconds.toDouble(), ProgressDocument.milliseconds(string)!!, 0.0)
        }
        assertEquals("2027-01-02T02:18:29.314Z", ProgressDocument.string(at))
        assertEquals(1_798_856_309_000.0, ProgressDocument.milliseconds("2027-01-02T02:18:29Z")!!, 0.0)
        assertEquals(1_798_856_309_300.0, ProgressDocument.milliseconds("2027-01-02T02:18:29.3Z")!!, 0.0)
        assertNull(ProgressDocument.string(Double.NaN))
        assertNull(ProgressDocument.milliseconds("yesterday"))
    }

    /** As 3.0.1 answered for a place saved at character 1600. */
    private val answered = """
        {"bookUuid":"31699856-8622-46e3-bb00-276f54818a14","title":"Chapter 2","modified":"2027-01-02T02:18:29.314Z",
        "progression":0.4,"references":["OEBPS/text/ch2.xhtml#ch2-s11","OEBPS/text/ch2.xhtml#char=1600",
        "#crengine(/body[1]/DocFragment[3]/body[1]/section[1]/p[14]/span[1]/text()[1].65)",
        "#epubcfi(/6/6!/4/2/30/2[ch2-s13]/1:65)","OEBPS/audio/a2%20b.wav#t=26"],
        "device":{"id":"urn:uuid:2b8a4c1e-5b0a-4c55-9b0e-0d9a5c5f1a10","name":"Storyteller"}}
    """.trimIndent()
    private val document = IssaJson.decodeFromString(ProgressDocument.serializer(), answered)

    @Test
    fun `an answer is read for the edition that was asked about`() {
        val readalong = requireNotNull(document.position(BookFormat.READALOUD))
        assertEquals(at, readalong.timestamp, 0.0)
        assertEquals("OEBPS/text/ch2.xhtml", readalong.locator.href)
        assertEquals("ch2-s11", readalong.locator.sentenceId)
        assertEquals(1600, readalong.locator.locations?.sourceOffset)
        assertNull(readalong.locator.locations?.charOffset)
        assertEquals(0.4, readalong.locator.totalProgression!!, 0.0)
        assertFalse(readalong.locator.isAudioScaled)
        // In an ebook the element is a landmark behind the place, not the place.
        assertNull(document.position(BookFormat.EBOOK)!!.locator.sentenceId)
        val listening = requireNotNull(document.position(BookFormat.AUDIOBOOK))
        assertEquals("OEBPS/audio/a2 b.wav", listening.locator.href)
        assertEquals(26.0, listening.locator.audioOffset!!, 0.0)
        assertTrue(listening.locator.isAudioScaled)
    }

    @Test
    fun `an answer with nothing in it this app can find is none`() {
        fun position(references: List<String>, format: BookFormat) = document.copy(references = references).position(format)
        assertNull(position(listOf("#epubcfi(/6/6!/4/2)"), BookFormat.EBOOK))
        assertNull(position(listOf("ch.xhtml#char=5"), BookFormat.AUDIOBOOK))
        assertNull(position(listOf("ch.xhtml#char="), BookFormat.EBOOK))
        assertNull(position(emptyList(), BookFormat.READALOUD))
    }

    @Test
    fun `the newer of the server's two places is the reader's`() {
        val document = requireNotNull(document.position(BookFormat.READALOUD))
        fun position(timestamp: Double) = StoredPosition(
            uuid = "p1",
            locator = ReadiumLocator(
                href = "OEBPS/text/ch2.xhtml", type = "application/xhtml+xml",
                locations = ReadiumLocator.Locations(
                    totalProgression = 0.743, cssSelector = ":nth-child(2)", sourceOffset = 1600,
                ),
            ),
            timestamp = timestamp,
        )
        val later = position(at + 1)
        assertEquals(later, ProgressService.newer(document, later))
        assertEquals(document, ProgressService.newer(document, position(1.0)))
        assertEquals(later, ProgressService.newer(null, later))
        assertEquals(document, ProgressService.newer(document, null))
        assertNull(ProgressService.newer(null, null))
        // One place, said twice: the document's words, and the fraction the
        // server worked out for the text.
        val same = requireNotNull(ProgressService.newer(document, position(at)))
        assertEquals("ch2-s11", same.locator.sentenceId)
        assertEquals(0.743, same.locator.totalProgression!!, 0.0)
        assertEquals("p1", same.uuid)
    }

    /**
     * The server finds the words for a second in an audio file. Found again from
     * the words, without the read-along, it is no second at all.
     */
    @Test
    fun `a listening place keeps its second, beside the words the server found`() {
        val document = requireNotNull(document.position(BookFormat.READALOUD))
        val same = StoredPosition(uuid = "p1", locator = audio("a.mp3", 12.5), timestamp = at)
        assertEquals(same, ProgressService.newer(document, same))
        assertEquals(document, ProgressService.newer(document, same.copy(timestamp = 1.0)))
    }

    @Test
    fun `the device's number is kept`() {
        val kept = InMemoryKeyValueStore()
        ProgressDevice.store = kept
        try {
            val first = ProgressDevice.current
            assertTrue(first.id.startsWith("urn:uuid:"))
            assertEquals("Issa Reader on Android", first.name)
            assertEquals(first, ProgressDevice.current)
            assertEquals(first.id.removePrefix("urn:uuid:"), kept.getString("progressDeviceID"))
        } finally {
            ProgressDevice.store = null
        }
    }

    @Test
    fun `an offset is known for this app's or the server's by what came with it`() {
        fun decode(rest: String) = IssaJson.decodeFromString(
            ReadiumLocator.serializer(), """{"href":"a","type":"application/xhtml+xml",$rest}""",
        ).locations!!
        val old = decode(""""locations":{"charOffset":900},"text":{"highlight":"words"}""")
        assertEquals(900 to null, old.charOffset to old.sourceOffset)
        val server = decode(""""locations":{"charOffset":1500,"cssSelector":":nth-child(2)"}""")
        assertEquals(null to 1500, server.charOffset to server.sourceOffset)
        val now = decode(""""locations":{"charOffset":1500,"textOffset":900},"text":{"highlight":"words"}""")
        assertEquals(900 to 1500, now.charOffset to now.sourceOffset)

        // And what goes out says each under its own name.
        val written = IssaJson.encodeToString(ReadiumLocator.serializer(), text(source = 1600))
        val locations = IssaJson.parseToJsonElement(written).jsonObject["locations"]!!.jsonObject
        assertEquals(1600, locations["charOffset"]!!.jsonPrimitive.int)
        assertEquals(900, locations["textOffset"]!!.jsonPrimitive.int)
        assertEquals(text(source = 1600), IssaJson.decodeFromString(ReadiumLocator.serializer(), written))
    }

    @Test
    fun `a time is written plainly and read strictly`() {
        assertEquals("t=12.5", ReadiumLocator.timeFragment(12.5))
        assertEquals("t=0", ReadiumLocator.timeFragment(0.0004))
        assertEquals("t=61.05", ReadiumLocator.timeFragment(61.05))
        assertEquals("t=100000", ReadiumLocator.timeFragment(99_999.9999))
        assertNull(ReadiumLocator.timeFragment(-1.0))
        assertNull(ReadiumLocator.timeFragment(Double.POSITIVE_INFINITY))
        assertEquals(12.5, ReadiumLocator.seconds("t=12.5,20")!!, 0.0)
        assertEquals(3.0, ReadiumLocator.seconds("t=npt:3")!!, 0.0)
        assertNull(ReadiumLocator.seconds("t=the-end"))
        assertNull(ReadiumLocator.seconds("t="))
        assertNull(ReadiumLocator.seconds("ch1-s4"))
        // A sentence whose id only looks like one.
        assertEquals("t=tale", text("t=tale").sentenceId)
        assertNull(audio("a.mp3", 4.0).sentenceId)
    }

    // Saving and asking, on either generation.

    private data class Made(val method: String, val path: String, val format: String?, val body: String)

    private val made = CopyOnWriteArrayList<Made>()
    private val book = "31699856-8622-46e3-bb00-276f54818a14"
    private val other = "7293065a-29b6-450a-b0a5-d677b6596f2d"
    private val documents = Endpoint.V3.progress(book)
    private val positions = Endpoint.positions(book)
    private fun count(method: String, path: String) = made.count { it.method == method && it.path == path }

    private object Tokens : TokenProviding {
        override suspend fun currentToken(): String = "test-token"
        override suspend fun invalidate() = Unit
    }

    private fun client(
        publicStatus: Int = 200, capabilities: List<String> = listOf("server-info", "progress-sync/v3"),
        writeStatus: Int = 201, positionStatus: Int = 204, document: String? = null, position: String? = null,
    ): ApiClient {
        made.clear()
        return ApiClient(
            URI("https://storyteller.test"), Tokens,
            stubHttp { request ->
                val path = request.url.encodedPath
                made += Made(request.method, path, request.url.queryParameter("format"), request.bodyText().orEmpty())
                fun held(answer: String?) = answer?.let { Stub.Answer(200, it) } ?: Stub.Answer(404, "{}")
                when {
                    path == Endpoint.V3.serverPublic ->
                        Stub.Answer(publicStatus, """{"id":"s1","capabilities":[${capabilities.joinToString { "\"$it\"" }}]}""")
                    path.startsWith("/api/v3/") -> if (request.method == "POST") Stub.Answer(writeStatus, "{}") else held(document)
                    request.method == "GET" && path.endsWith("/positions") -> held(position)
                    path.endsWith("/positions") -> Stub.Answer(positionStatus, "{}")
                    else -> Stub.Answer(200, "{}")
                }
            },
        )
    }

    private fun drain(client: ApiClient, vararg rows: Triple<String, BookFormat?, ReadiumLocator>): Pair<Int, Int> = runBlocking {
        val queue = MutationQueue(LibraryStore("http://example.test", folder.newFolder()))
        for ((index, row) in rows.withIndex()) {
            queue.enqueue(
                MutationQueue.Kind.POSITION, row.first,
                IssaJson.encodeToString(
                    MutationDrain.PositionPayload.serializer(),
                    MutationDrain.PositionPayload(row.third, at + index, row.second),
                ).encodeToByteArray(),
                supersedes = at + index,
            )
        }
        MutationDrain(queue, client).drain() to queue.count()
    }

    @Test
    fun `a server that keeps documents is sent one, for the edition the place is in`() {
        assertEquals(1 to 0, drain(client(), Triple(book, BookFormat.READALOUD, text(source = 1600))))
        val request = made.first { it.method == "POST" }
        assertEquals(listOf(documents, "readaloud"), listOf(request.path, request.format))
        val sent = IssaJson.decodeFromString(ProgressDocument.serializer(), request.body)
        assertEquals(listOf("OEBPS/text/ch2.xhtml#char=1600"), sent.references)
        assertEquals("2027-01-02T02:18:29.314Z", sent.modified)
        assertEquals(0.4, sent.progression, 0.0)
        // And as the older kind, of the same moment: the library goes by it, and
        // the server makes it from a document only for words it has audio for.
        val older = made.last()
        assertEquals(listOf("POST", positions), listOf(older.method, older.path))
        assertEquals(at, IssaJson.parseToJsonElement(older.body).jsonObject["timestamp"]!!.jsonPrimitive.double, 0.0)
    }

    /**
     * It answers 409 for a time it already has another place at, and that is its
     * own, made from the document a moment before.
     */
    @Test
    fun `a place the server has made its own position from is saved`() {
        for (status in listOf(409, 404)) {
            val sent = drain(client(positionStatus = status), Triple(book, BookFormat.EBOOK, text(source = 1600)))
            assertEquals(1 to 0, sent)
            assertEquals(1 to 1, count("POST", documents) to count("POST", positions))
        }
    }

    @Test
    fun `a place only half saved waits to be sent again`() {
        assertEquals(0 to 1, drain(client(positionStatus = 503), Triple(book, BookFormat.EBOOK, text(source = 1600))))
    }

    /**
     * Seen on 3.0.1: as a document, a second in an audiobook with no read-along
     * stayed with the audiobook, and no other device was told of it.
     */
    @Test
    fun `a place in the audiobook goes the older way alone, to the second`() {
        assertEquals(1 to 0, drain(client(), Triple(book, BookFormat.AUDIOBOOK, audio("a.mp3", 12.5))))
        assertEquals(0, count("POST", documents))
        assertEquals(positions, made.last().path)
        assertTrue("t=12.5" in made.last().body)
    }

    @Test
    fun `a place in a read-along's audio is said as a document`() {
        assertEquals(1 to 0, drain(client(), Triple(book, BookFormat.READALOUD, audio("OEBPS/Audio/1.mp3", 12.5))))
        assertEquals("readaloud", made.first { it.path == documents }.format)
        assertEquals(1, count("POST", positions))
    }

    @Test
    fun `the server is asked what it keeps once, and not for every save`() {
        val sent = drain(
            client(), Triple(book, BookFormat.EBOOK, text(source = 1600)), Triple(other, BookFormat.READALOUD, audio("a.mp3", 3.0)),
        )
        assertEquals(2 to 0, sent)
        assertEquals(1, count("GET", Endpoint.V3.serverPublic))
        assertEquals(1, count("POST", Endpoint.V3.progress(other)))
    }

    @Test
    fun `Storyteller 2, an early 3, and a server that cannot be asked take a position`() {
        for ((status, capabilities) in listOf(404 to emptyList(), 200 to listOf("server-info"), 502 to listOf("progress-sync/v3"))) {
            val sent = drain(client(publicStatus = status, capabilities = capabilities), Triple(book, BookFormat.EBOOK, text(source = 1600)))
            assertEquals(1 to 0, sent)
            assertEquals(0, count("POST", documents))
            assertEquals(positions, made.last().path)
            val body = IssaJson.parseToJsonElement(made.last().body).jsonObject
            assertEquals(at, body["timestamp"]!!.jsonPrimitive.double, 0.0)
            assertNull("the older route is sent what it always was", body["format"])
        }
    }

    @Test
    fun `a document the server will not take goes as a position`() {
        for (status in listOf(400, 404, 500)) {
            assertEquals(1 to 0, drain(client(writeStatus = status), Triple(book, BookFormat.EBOOK, text(source = 1600))))
            assertEquals(1, count("POST", documents))
            assertEquals(1, count("POST", positions))
        }
    }

    @Test
    fun `a newer place on the server stands, and nothing else is sent`() {
        val sent = drain(client(writeStatus = 409), Triple(book, BookFormat.EBOOK, text(source = 1600)))
        assertEquals("ours is out of date, so it is dropped", 0 to 0, sent)
        assertEquals(0, count("POST", positions))
    }

    @Test
    fun `a server that is down keeps the place waiting`() {
        for (status in listOf(502, 503)) {
            assertEquals(0 to 1, drain(client(writeStatus = status), Triple(book, BookFormat.EBOOK, text(source = 1600))))
            assertEquals(0, count("POST", positions))
        }
    }

    @Test
    fun `a row from an older build, and a place with no words, go as they would have`() {
        val sent = drain(client(), Triple(book, null, text(source = 1600)), Triple(other, BookFormat.EBOOK, text()))
        assertEquals(2 to 0, sent)
        assertEquals(listOf(positions, Endpoint.positions(other)), made.map { it.path })
    }

    @Test
    fun `the place asked for is the newer of the two the server keeps`() = runBlocking {
        val position = """{"uuid":"p1","timestamp":1798856309999,"locator":{"href":"a.mp3","type":"audio/mpeg",""" +
            """"locations":{"totalProgression":0.9}}}"""
        var place = ProgressService(client(document = answered, position = position)).current(book, BookFormat.READALOUD)
        assertEquals(1_798_856_309_999.0, place!!.timestamp, 0.0)
        assertEquals("readaloud", made.first { it.path == documents }.format)

        place = ProgressService(client(document = answered)).current(book, BookFormat.READALOUD)
        assertEquals(1600, assertNotNullAnd(place).locator.locations?.sourceOffset)

        place = ProgressService(client(publicStatus = 404, position = position)).current(book, BookFormat.READALOUD)
        assertEquals("p1", place?.uuid)
        assertEquals(0, count("GET", documents))

        assertNull(ProgressService(client()).current(book, BookFormat.EBOOK))

        // Somebody was listening: the second, and the words there beside it. Not
        // the words of an older place.
        fun listening(timestamp: Long) = """{"uuid":"p1","timestamp":$timestamp,"locator":{"href":"a.mp3",""" +
            """"type":"audio/mpeg","locations":{"fragments":["t=12.5"],"totalProgression":0.9}}}"""
        var held = ProgressService(client(document = answered, position = listening(1_798_856_309_314)))
            .held(book, BookFormat.EBOOK)
        assertEquals(12.5, held.place!!.locator.audioOffset!!, 0.0)
        assertEquals(1600, held.words!!.locator.locations?.sourceOffset)
        held = ProgressService(client(document = answered, position = listening(1_798_856_309_999))).held(book, BookFormat.EBOOK)
        assertEquals(12.5, held.place!!.locator.audioOffset!!, 0.0)
        assertNull(held.words)
    }

    private fun assertNotNullAnd(place: StoredPosition?): StoredPosition {
        assertNotNull(place)
        return place!!
    }
}
