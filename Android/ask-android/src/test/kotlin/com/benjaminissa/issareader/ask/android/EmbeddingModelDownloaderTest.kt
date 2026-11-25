package com.benjaminissa.issareader.ask.android

import com.benjaminissa.issareader.ask.EmbeddingMode
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.cancelAndJoin
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import mockwebserver3.Dispatcher
import mockwebserver3.MockResponse
import mockwebserver3.MockWebServer
import mockwebserver3.RecordedRequest
import mockwebserver3.SocketEffect
import okhttp3.OkHttpClient
import okhttp3.Protocol
import okhttp3.tls.HandshakeCertificates
import okhttp3.tls.HeldCertificate
import okio.Buffer
import org.junit.After
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File
import java.nio.file.Files
import java.util.concurrent.ConcurrentLinkedQueue
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.TimeUnit
import kotlin.math.abs
import kotlin.math.roundToLong
import kotlin.random.Random

/**
 * A file host that answers as the model's does: the whole file, or the rest of
 * it for a `Range` whose `If-Range` is still the file's `ETag`.
 */
private class ModelHost(@Volatile var bytes: ByteArray, @Volatile var etag: String? = "\"one\"") : Dispatcher() {
    val requests = CopyOnWriteArrayList<RecordedRequest>()
    val statuses = CopyOnWriteArrayList<Int>()

    /** One-off answers, given before the usual one. */
    val scripted = ConcurrentLinkedQueue<(RecordedRequest) -> MockResponse>()

    /** False for a host that sends the range asked for whatever `If-Range` says, as the model's real one does. */
    @Volatile var honoursIfRange = true

    /** Slow enough to be cancelled part-way. */
    @Volatile var throttled = false

    override fun dispatch(request: RecordedRequest): MockResponse {
        requests.add(request)
        val response = scripted.poll()?.invoke(request) ?: serve(request)
        statuses.add(response.code)
        return response
    }

    fun serve(request: RecordedRequest): MockResponse = answer(request).build()

    /** The answer, with the connection dropped once [sent] bytes of its body have gone. */
    fun droppedAfter(request: RecordedRequest, sent: Int): MockResponse {
        val whole = answer(request)
        val length = whole.body!!.contentLength
        val head = Buffer().also { whole.body!!.writeTo(it) }.readByteArray(sent.toLong())
        return whole.body(Buffer().write(head))
            .setHeader("Content-Length", length)
            .onResponseEnd(SocketEffect.CloseSocket())
            .build()
    }

    private fun answer(request: RecordedRequest): MockResponse.Builder {
        val from = request.headers["Range"]?.let { Regex("""bytes=(\d+)-""").find(it)?.groupValues?.get(1)?.toInt() }
        val ifRange = request.headers["If-Range"]
        val builder = MockResponse.Builder()
        etag?.let { builder.addHeader("ETag", it) }
        if (from != null && (!honoursIfRange || ifRange == null || ifRange == etag)) {
            if (from >= bytes.size) return builder.code(416).addHeader("Content-Range", "bytes */${bytes.size}")
            builder.code(206)
                .addHeader("Content-Range", "bytes $from-${bytes.size - 1}/${bytes.size}")
                .body(Buffer().write(bytes, from, bytes.size - from))
        } else {
            builder.code(200).body(Buffer().write(bytes))
        }
        if (throttled) builder.throttleBody(4_096, 10, TimeUnit.MILLISECONDS)
        return builder
    }
}

private val RecordedRequest.range: String? get() = headers["Range"]

class EmbeddingModelDownloaderTest {
    private val root: File = Files.createTempDirectory("issa-embedding-download").toFile()
    private val directory = File(root, "AskModels/test-model")
    private val bytes = ByteArray(600_000).also { Random(7).nextBytes(it) }
    private val spec = EmbeddingModelFile("model.litertlm", bytes.size.toLong(), EmbeddingRig.sha256(bytes), revision = "revision-a")
    private val modelFile = File(directory, "model.litertlm")
    private val partFile = File(directory, "model.litertlm.part")
    private val noteFile = File(directory, "model.litertlm.part.json")

    private val host = ModelHost(bytes)
    private val servers = ArrayList<MockWebServer>()
    private val server = started(host)

    /** How far ahead of the real clock the downloader's is. */
    private var ahead = 0L
    private var free = Long.MAX_VALUE

    private fun started(dispatcher: Dispatcher, configure: MockWebServer.() -> Unit = {}): MockWebServer =
        MockWebServer().apply {
            this.dispatcher = dispatcher
            configure()
            start()
            servers.add(this)
        }

    private fun downloader(
        file: EmbeddingModelFile = spec,
        baseUrl: String = server.url("/models/resolve/revision-a/").toString(),
        client: OkHttpClient? = null,
    ) = EmbeddingModelDownloader(directory, baseUrl, file, client, freeSpace = { free }, now = { System.currentTimeMillis() + ahead })

    @After
    fun tearDown() {
        servers.forEach { it.close() }
        root.deleteRecursively()
    }

    /** A first attempt whose connection drops after [sent] bytes, leaving its part behind. */
    private suspend fun interrupted(sent: Int = 250_000, with: EmbeddingModelDownloader = downloader()) {
        host.scripted.add { host.droppedAfter(it, sent) }
        val error = thrownBy<EmbeddingModelError.DownloadFailed> { with.download() }
        assertNull(error.statusCode)
        assertEquals(sent.toLong(), partFile.length())
        assertTrue(noteFile.isFile)
        assertFalse(modelFile.exists())
    }

    private fun assertInstalled() {
        assertArrayEquals(bytes, modelFile.readBytes())
        assertFalse("no part left", partFile.exists())
        assertFalse("no note left", noteFile.exists())
    }

    private fun assertNothingLeft() {
        assertFalse(modelFile.exists())
        assertFalse(partFile.exists())
        assertFalse(noteFile.exists())
    }

    // The whole file

    @Test
    fun `the file is downloaded, verified and put in place`() = runBlocking<Unit> {
        val downloader = downloader()
        assertFalse(downloader.isInstalledOnDisk())
        val progress = CopyOnWriteArrayList<Double>()
        var unloads = 0
        downloader.download(onProgress = { progress.add(it) }, beforeInstall = {
            // After the checks, and before the file is where the model loads from.
            assertFalse(modelFile.exists())
            assertTrue(downloader.matchesPin(partFile))
            unloads += 1
        })

        assertInstalled()
        assertTrue(downloader.isInstalledOnDisk())
        assertEquals(1, unloads)
        val request = host.requests.single()
        assertEquals("/models/resolve/revision-a/model.litertlm", request.url.encodedPath)
        assertNull(request.range)
        assertEquals("identity", request.headers["Accept-Encoding"])

        // Whole percents only, each once, from nothing to done.
        assertEquals(0.0, progress.first(), 0.0)
        assertEquals(1.0, progress.last(), 0.0)
        assertEquals(progress.sorted().distinct(), progress.toList())
        assertTrue(progress.size in 20..101)
        for (value in progress) assertTrue("$value", abs(value * 100 - (value * 100).roundToLong()) < 1e-9)
        assertTrue(progress[progress.size - 2] <= 0.99)
    }

    @Test
    fun `a file already in place is not downloaded again`() = runBlocking<Unit> {
        directory.mkdirs()
        modelFile.writeBytes(bytes)
        partFile.writeText("left over")
        val progress = ArrayList<Double>()
        downloader().download(onProgress = { progress.add(it) })
        assertEquals(0, server.requestCount)
        assertEquals(listOf(1.0), progress)
        assertInstalled()
    }

    @Test
    fun `two downloads asked for at once are one download`() = runBlocking<Unit> {
        host.throttled = true
        val downloader = downloader()
        listOf(
            async(Dispatchers.Default) { downloader.download() },
            async(Dispatchers.Default) { downloader.download() },
        ).awaitAll()
        assertEquals(1, host.requests.size)
        assertInstalled()
    }

    // Going on from where it stopped

    @Test
    fun `a retry after a dropped connection asks for the rest, and the whole verifies`() = runBlocking<Unit> {
        val downloader = downloader()
        interrupted(sent = 250_000, with = downloader)
        assertEquals(250_000L, downloader.partialBytes())

        val progress = ArrayList<Double>()
        downloader.download(onProgress = { progress.add(it) })
        assertInstalled()

        assertEquals(2, host.requests.size)
        assertNull(host.requests[0].range)
        assertEquals("bytes=250000-", host.requests[1].range)
        assertEquals("\"one\"", host.requests[1].headers["If-Range"])
        assertEquals(listOf(200, 206), host.statuses.toList())
        // It goes on from 41%, not from nothing.
        assertEquals(0.41, progress.first(), 1e-9)
        assertEquals(0L, downloader.partialBytes())
    }

    @Test
    fun `a second drop is continued from the second place`() = runBlocking<Unit> {
        interrupted(sent = 100_000)
        host.scripted.add { host.droppedAfter(it, 200_000) }
        thrownBy<EmbeddingModelError.DownloadFailed> { downloader().download() }
        assertEquals(300_000L, partFile.length())
        downloader().download()
        assertInstalled()
        assertEquals(listOf(null, "bytes=100000-", "bytes=300000-"), host.requests.map { it.range })
    }

    @Test
    fun `a cancelled download keeps what arrived, and the next goes on from it`() = runBlocking<Unit> {
        host.throttled = true
        val underWay = CompletableDeferred<Unit>()
        var failure: Throwable? = null
        val job = launch(Dispatchers.Default) {
            try {
                downloader().download(onProgress = { if (it >= 0.1) underWay.complete(Unit) })
            } catch (error: Throwable) {
                failure = error
                throw error
            }
        }
        underWay.await()
        job.cancelAndJoin()
        assertTrue("$failure", failure is CancellationException)
        val kept = partFile.length()
        assertTrue("$kept", kept in 60_000 until bytes.size)
        assertFalse(modelFile.exists())

        host.throttled = false
        downloader().download()
        assertInstalled()
        assertEquals("bytes=$kept-", host.requests.last().range)
    }

    @Test
    fun `a file that changed on the host is started again, and verifies`() = runBlocking<Unit> {
        interrupted()
        host.etag = "\"two\""
        downloader().download()
        assertInstalled()
        // Asked to go on, told to start over, in one exchange.
        assertEquals("bytes=250000-", host.requests[1].range)
        assertEquals("\"one\"", host.requests[1].headers["If-Range"])
        assertEquals(listOf(200, 200), host.statuses.toList())
    }

    /** The model's real host answers 206 whatever `If-Range` says, so the range's own `ETag` is read too. */
    @Test
    fun `a host that ignores If-Range is not believed when its range is of another file`() = runBlocking<Unit> {
        interrupted()
        host.honoursIfRange = false
        host.etag = "\"two\""
        downloader().download()
        assertInstalled()
        assertEquals(listOf(null, "bytes=250000-", null), host.requests.map { it.range })
        assertEquals(listOf(200, 206, 200), host.statuses.toList())
    }

    @Test
    fun `a range that is not the one asked for, or no range at all, starts the file again`() = runBlocking<Unit> {
        interrupted()
        host.scripted.add {
            MockResponse.Builder().code(206).addHeader("ETag", "\"one\"")
                .addHeader("Content-Range", "bytes 0-${bytes.size - 1}/${bytes.size}")
                .body(Buffer().write(bytes)).build()
        }
        downloader().download()
        assertInstalled()
        assertEquals(listOf(null, "bytes=250000-", null), host.requests.map { it.range })

        modelFile.delete()
        interrupted()
        host.scripted.add { MockResponse.Builder().code(416).build() }
        downloader().download()
        assertInstalled()
    }

    @Test
    fun `a part more than a week old is not continued`() = runBlocking<Unit> {
        interrupted()
        ahead = 6L * 24 * 60 * 60 * 1_000
        host.scripted.add { host.droppedAfter(it, 50_000) }
        thrownBy<EmbeddingModelError.DownloadFailed> { downloader().download() }
        assertEquals("six days on, it is continued", "bytes=250000-", host.requests.last().range)

        ahead = 8L * 24 * 60 * 60 * 1_000
        downloader().download()
        assertNull("eight days on, it is not", host.requests.last().range)
        assertInstalled()
    }

    @Test
    fun `a part of another revision, or with nothing to say what it is, is not continued`() = runBlocking<Unit> {
        interrupted()
        downloader(file = spec.copy(revision = "revision-b")).download()
        assertNull(host.requests.last().range)
        assertInstalled()

        modelFile.delete()
        partFile.writeBytes(bytes.copyOf(1_000))
        downloader().download()
        assertNull(host.requests.last().range)
        assertInstalled()

        // The host never said which file it was sending: nothing to continue it by.
        modelFile.delete()
        host.etag = null
        interrupted()
        downloader().download()
        assertNull(host.requests.last().range)
        assertInstalled()
    }

    @Test
    fun `an abandoned part is swept once it is too old to continue`() = runBlocking<Unit> {
        interrupted()
        downloader().discardStalePart()
        assertTrue("a fresh one is kept", partFile.exists())
        ahead = 8L * 24 * 60 * 60 * 1_000
        downloader().discardStalePart()
        assertNothingLeft()
    }

    // What is not the file

    @Test
    fun `a file of the wrong size is refused, nothing is installed, and the retry starts clean`() = runBlocking<Unit> {
        // Longer, and saying so.
        host.bytes = bytes + ByteArray(10)
        val error = thrownBy<EmbeddingModelError.ChecksumMismatch> { downloader().download() }
        assertEquals("The download didn't verify cleanly. Try again.", error.userFacingMessage)
        assertNothingLeft()

        // Shorter, and saying so.
        host.bytes = bytes.copyOf(bytes.size - 10)
        thrownBy<EmbeddingModelError.ChecksumMismatch> { downloader().download() }
        assertNothingLeft()

        // Longer and shorter without saying: the length is only known once it has all come.
        for (wrong in listOf(bytes + ByteArray(100_000), bytes.copyOf(bytes.size - 100_000))) {
            host.scripted.add { MockResponse.Builder().addHeader("ETag", "\"one\"").chunkedBody(Buffer().write(wrong), 8_192).build() }
            thrownBy<EmbeddingModelError.ChecksumMismatch> { downloader().download() }
            assertNothingLeft()
        }

        host.bytes = bytes
        downloader().download()
        assertNull("from the beginning", host.requests.last().range)
        assertInstalled()
    }

    @Test
    fun `a file with the wrong hash is refused, nothing is installed, and the retry starts clean`() = runBlocking<Unit> {
        host.bytes = bytes.copyOf().also { it[300_000] = (it[300_000] + 1).toByte() }
        var unloads = 0
        thrownBy<EmbeddingModelError.ChecksumMismatch> { downloader().download(beforeInstall = { unloads += 1 }) }
        assertNothingLeft()
        assertEquals("never got as far as installing", 0, unloads)

        host.bytes = bytes
        downloader().download()
        assertNull(host.requests.last().range)
        assertInstalled()
    }

    @Test
    fun `a part that was spliced from two files fails its hash and is not kept`() = runBlocking<Unit> {
        interrupted()
        // Another file of the same size, from a host that says nothing has changed.
        host.bytes = ByteArray(bytes.size).also { Random(8).nextBytes(it) }
        thrownBy<EmbeddingModelError.ChecksumMismatch> { downloader().download() }
        assertEquals("bytes=250000-", host.requests.last().range)
        assertNothingLeft()
    }

    // Room

    @Test
    fun `no download starts without room for the file and its headroom`() = runBlocking<Unit> {
        val needed = bytes.size + EmbeddingModelDownloader.FREE_SPACE_HEADROOM_BYTES
        free = needed - 1
        val error = thrownBy<EmbeddingModelError.InsufficientStorage> { downloader().download() }
        assertEquals("Not enough free storage to download the search model.", error.userFacingMessage)
        assertEquals(0, server.requestCount)
        assertNothingLeft()

        free = needed
        downloader().download()
        assertInstalled()
    }

    @Test
    fun `a continued download needs room only for the rest`() = runBlocking<Unit> {
        interrupted(sent = 250_000)
        free = bytes.size - 250_000 + EmbeddingModelDownloader.FREE_SPACE_HEADROOM_BYTES - 1
        thrownBy<EmbeddingModelError.InsufficientStorage> { downloader().download() }
        assertEquals("the part is kept for when there is room", 250_000L, partFile.length())

        free += 1
        downloader().download()
        assertInstalled()
    }

    // The host

    @Test
    fun `a host that refuses is a failed download, and what had arrived is kept`() = runBlocking<Unit> {
        interrupted()
        host.scripted.add { MockResponse.Builder().code(503).build() }
        val error = thrownBy<EmbeddingModelError.DownloadFailed> { downloader().download() }
        assertEquals(503, error.statusCode)
        assertEquals("Couldn't download the search model right now. Check your connection and try again.", error.userFacingMessage)
        assertEquals(250_000L, partFile.length())

        host.scripted.add { MockResponse.Builder().code(404).build() }
        assertEquals(404, thrownBy<EmbeddingModelError.DownloadFailed> { downloader().download() }.statusCode)
        downloader().download()
        assertInstalled()
    }

    @Test
    fun `nothing answering at all is told as no connection`() = runBlocking<Unit> {
        val base = server.url("/models/").toString()
        server.close()
        val error = thrownBy<EmbeddingModelError.Offline> { downloader(baseUrl = base).download() }
        assertEquals("No internet connection. Try again when you're back online.", error.userFacingMessage)
        assertNothingLeft()
    }

    // Redirects

    private val certificate = HeldCertificate.Builder()
        .addSubjectAlternativeName("localhost")
        .addSubjectAlternativeName("127.0.0.1")
        .build()
    private val trusting = HandshakeCertificates.Builder().addTrustedCertificate(certificate.certificate).build().let {
        OkHttpClient.Builder().sslSocketFactory(it.sslSocketFactory(), it.trustManager).build()
    }

    private fun encrypted(dispatcher: Dispatcher): MockWebServer = started(dispatcher) {
        useHttps(HandshakeCertificates.Builder().heldCertificate(certificate).build().sslSocketFactory())
        protocols = listOf(Protocol.HTTP_1_1)
    }

    /** The repository: every request is answered with a redirect to [target]. */
    private class Redirecting(private val target: () -> String) : Dispatcher() {
        val requests = CopyOnWriteArrayList<RecordedRequest>()

        override fun dispatch(request: RecordedRequest): MockResponse {
            requests.add(request)
            return MockResponse.Builder().code(302).addHeader("Location", target()).body("Found.").build()
        }
    }

    @Test
    fun `the repository's redirect to its file host is followed over https, and a retry carries its range there`() = runBlocking<Unit> {
        val files = encrypted(host)
        val repository = Redirecting { "https://localhost:${files.port}/signed/blob?expires=soon" }
        val front = encrypted(repository)
        val downloader = downloader(baseUrl = "https://localhost:${front.port}/models/resolve/revision-a/", client = trusting)

        interrupted(sent = 250_000, with = downloader)
        downloader.download()
        assertInstalled()

        assertEquals(2, repository.requests.size)
        assertEquals("/models/resolve/revision-a/model.litertlm", repository.requests[0].url.encodedPath)
        assertEquals(listOf("/signed/blob", "/signed/blob"), host.requests.map { it.url.encodedPath })
        assertEquals(listOf(null, "bytes=250000-"), host.requests.map { it.range })
        assertEquals("\"one\"", host.requests[1].headers["If-Range"])
        assertEquals(0, server.requestCount)
    }

    @Test
    fun `a redirect from https to http is not followed`() = runBlocking<Unit> {
        val repository = Redirecting { server.url("/plain/blob").toString() }
        val front = encrypted(repository)
        assertTrue(server.url("/").toString().startsWith("http://"))
        val downloader = downloader(baseUrl = "https://localhost:${front.port}/models/resolve/revision-a/", client = trusting)

        val error = thrownBy<EmbeddingModelError.DownloadFailed> { downloader.download() }
        assertEquals(302, error.statusCode)
        assertEquals(1, repository.requests.size)
        assertEquals("the unencrypted host was never asked", 0, server.requestCount)
        assertNothingLeft()
    }

    // Removal

    @Test
    fun `remove deletes the file, the part and the note`() = runBlocking<Unit> {
        val downloader = downloader()
        downloader.download()
        assertTrue(downloader.isInstalledOnDisk())
        downloader.remove()
        assertNothingLeft()
        assertFalse(downloader.isInstalledOnDisk())
        assertFalse(directory.exists())

        interrupted(with = downloader)
        downloader.remove()
        assertNothingLeft()
        // Removing nothing is nothing.
        downloader.remove()
    }

    @Test
    fun `a removal that lands on a download stops it with its own error, and leaves nothing`() = runBlocking<Unit> {
        host.throttled = true
        val downloader = downloader()
        val underWay = CompletableDeferred<Unit>()
        val download = async(Dispatchers.Default) {
            runCatching { downloader.download(onProgress = { if (it >= 0.1) underWay.complete(Unit) }) }
        }
        underWay.await()
        downloader.remove()
        val error = download.await().exceptionOrNull()
        assertTrue("$error", error is EmbeddingModelError.Withdrawn)
        assertNothingLeft()
    }

    // Through the model

    @Test
    fun `the model's state follows a download from nothing to ready`() = runBlocking<Unit> {
        val model = LiteRtEmbeddingModel(downloader(), File(root, "cache"), FakeEmbeddingRuntime())
        assertEquals(EmbeddingModelState.NotInstalled, model.state.value)
        assertFalse(model.state.value.isReady)

        val seen = CopyOnWriteArrayList<EmbeddingModelState>()
        val reported = CopyOnWriteArrayList<Double>()
        model.download { progress ->
            reported.add(progress)
            seen.add(model.state.value)
        }
        assertEquals(reported.map { EmbeddingModelState.Downloading(it) }, seen.toList())
        assertEquals(EmbeddingModelState.Ready, model.state.value)
        assertTrue(model.state.value.isReady)
        assertTrue(model.isInstalledOnDisk())
        assertEquals(1, model.embed(listOf("a"), EmbeddingMode.QUERY).size)
    }

    @Test
    fun `a failed download is a state with its sentence, and a cancelled one is not a failure`() = runBlocking<Unit> {
        val model = LiteRtEmbeddingModel(downloader(), File(root, "cache"), FakeEmbeddingRuntime())
        host.scripted.add { MockResponse.Builder().code(503).build() }
        thrownBy<EmbeddingModelError.DownloadFailed> { model.download() }
        assertEquals(
            EmbeddingModelState.Failed("Couldn't download the search model right now. Check your connection and try again."),
            model.state.value,
        )
        assertEquals(EmbeddingModelState.NotInstalled, model.refreshState())

        host.throttled = true
        val underWay = CompletableDeferred<Unit>()
        val job = launch(Dispatchers.Default) { model.download { if (it >= 0.1) underWay.complete(Unit) } }
        underWay.await()
        assertTrue(model.state.value is EmbeddingModelState.Downloading)
        assertTrue("a running download's progress is left alone", model.refreshState() is EmbeddingModelState.Downloading)
        job.cancelAndJoin()
        assertEquals(EmbeddingModelState.NotInstalled, model.state.value)
        assertTrue(model.partialDownloadBytes() > 0)

        host.throttled = false
        model.download()
        assertEquals(EmbeddingModelState.Ready, model.state.value)
        assertTrue(host.requests.last().range != null)
    }

    @Test
    fun `installing a new file unloads the model that was loaded from the old one`() = runBlocking<Unit> {
        val runtime = FakeEmbeddingRuntime()
        val model = LiteRtEmbeddingModel(downloader(), File(root, "cache"), runtime)
        model.download()
        assertTrue(model.prewarm())
        val old = runtime.session

        // The file goes missing under the loaded model, and is downloaded again.
        modelFile.delete()
        assertEquals(EmbeddingModelState.NotInstalled, model.refreshState())
        model.download()
        old.awaitClosed()
        assertFalse(model.isResident)
        assertTrue(model.prewarm())
        assertEquals(2, runtime.opens.get())
    }

    @Test
    fun `a removal that lands on the model's download leaves it not installed, without a failure to show`() = runBlocking<Unit> {
        host.throttled = true
        val model = LiteRtEmbeddingModel(downloader(), File(root, "cache"), FakeEmbeddingRuntime())
        val underWay = CompletableDeferred<Unit>()
        val download = async(Dispatchers.Default) { runCatching { model.download { if (it >= 0.1) underWay.complete(Unit) } } }
        underWay.await()
        model.remove()
        assertTrue(download.await().exceptionOrNull() is EmbeddingModelError.Withdrawn)
        assertEquals(EmbeddingModelState.NotInstalled, model.state.value)
        assertNothingLeft()
    }
}
