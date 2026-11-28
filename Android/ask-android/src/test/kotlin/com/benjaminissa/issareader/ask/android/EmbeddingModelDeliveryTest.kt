package com.benjaminissa.issareader.ask.android

import com.benjaminissa.issareader.ask.EmbeddingMode
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.awaitCancellation
import kotlinx.coroutines.cancelAndJoin
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.test.currentTime
import kotlinx.coroutines.test.runTest
import mockwebserver3.Dispatcher
import mockwebserver3.MockResponse
import mockwebserver3.MockWebServer
import mockwebserver3.RecordedRequest
import okio.Buffer
import org.junit.After
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File
import java.nio.file.Files
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.atomic.AtomicInteger
import kotlin.random.Random
import kotlin.time.Duration.Companion.seconds

/**
 * A store's delivery of the model, scripted: what [answer] returns or throws
 * is what the store did.
 *
 * @param keeps whether [discard] leaves the pack's folder alone, for a test
 *   that looks at what the delivery itself did with the file.
 */
private class ScriptedPack(root: File, private val keeps: Boolean = false) : ModelPackSource {
    val folder = File(root, "store/assetpacks/ask_search_model/assets")
    val file = File(folder, "model.litertlm")
    val fetches = AtomicInteger()
    val discards = AtomicInteger()

    /** Told when a fetch has begun, for a test that cancels one under way. */
    val fetching = CompletableDeferred<Unit>()

    @Volatile var answer: suspend ScriptedPack.(onProgress: (Double) -> Unit) -> File = { throw PackUnavailable("unscripted") }

    /** The pack as the store would leave it on the device, holding [bytes]. */
    fun holding(bytes: ByteArray): File {
        folder.mkdirs()
        file.writeBytes(bytes)
        return file
    }

    override suspend fun fetch(onProgress: (Double) -> Unit): File {
        fetches.incrementAndGet()
        fetching.complete(Unit)
        return answer(onProgress)
    }

    override suspend fun discard() {
        discards.incrementAndGet()
        if (!keeps) folder.deleteRecursively()
    }
}

/**
 * The store's pack first, and the app's own download for everything the store
 * cannot do: `EmbeddingModelDelivery`'s rules, against a scripted store and a
 * local download host whose requests are counted.
 */
@OptIn(ExperimentalCoroutinesApi::class)
class EmbeddingModelDeliveryTest {
    private val root: File = Files.createTempDirectory("issa-embedding-delivery").toFile()
    private val directory = File(root, "AskModels/test-model")
    private val bytes = ByteArray(300_000).also { Random(11).nextBytes(it) }
    private val spec = EmbeddingModelFile("model.litertlm", bytes.size.toLong(), EmbeddingRig.sha256(bytes), revision = "release-a")
    private val modelFile = File(directory, "model.litertlm")
    private val packNote = File(directory, "model.litertlm.pack")
    private val adopted = File(directory, "model.litertlm.adopted")

    private val requests = CopyOnWriteArrayList<RecordedRequest>()
    private val server = MockWebServer().apply {
        dispatcher = object : Dispatcher() {
            override fun dispatch(request: RecordedRequest): MockResponse {
                requests.add(request)
                return MockResponse.Builder().code(200).addHeader("ETag", "\"one\"").body(Buffer().write(bytes)).build()
            }
        }
        start()
    }

    private var free = Long.MAX_VALUE
    private var online = true
    private val pack = ScriptedPack(root)
    private val files = downloader()
    private val delivery = EmbeddingModelDelivery(files, pack, isOnline = { online })

    private fun downloader() =
        EmbeddingModelDownloader(directory, server.url("/releases/download/release-a/").toString(), spec, freeSpace = { free })

    @After
    fun tearDown() {
        server.close()
        root.deleteRecursively()
    }

    private fun assertInstalled() {
        assertArrayEquals(bytes, modelFile.readBytes())
        assertFalse("nothing half-adopted is left", adopted.exists())
        assertFalse("no note of a pack is left", packNote.exists())
        assertFalse("the store's copy is gone: the model is stored once", pack.folder.exists())
    }

    private fun assertNotInstalled() {
        assertFalse(modelFile.exists())
        assertFalse(adopted.exists())
    }

    // The store delivers

    @Test
    fun `the store's file is checked and installed, and the download host is never asked`() = runBlocking<Unit> {
        pack.holding(bytes)
        pack.answer = { onProgress ->
            for (fraction in listOf(0.0, 0.25, 0.25, 0.5, 0.999, 1.0)) onProgress(fraction)
            file
        }
        val progress = CopyOnWriteArrayList<Double>()
        var unloaded = 0
        delivery.deliver(onProgress = { progress.add(it) }, beforeInstall = { unloaded += 1 })

        assertInstalled()
        assertEquals("no request reached the download host", 0, requests.size)
        assertEquals(1, pack.fetches.get())
        assertTrue(pack.discards.get() >= 1)
        // Whole percents, never 100 before the file is in place, and 100 once it is.
        assertEquals(listOf(0.0, 0.25, 0.5, 0.99, 1.0), progress.toList())
        assertEquals("the model loaded from the old file is unloaded before the new one lands", 1, unloaded)
    }

    @Test
    fun `the file is moved out of the pack, never loaded from it and never copied when it can be moved`() = runBlocking<Unit> {
        val kept = ScriptedPack(root, keeps = true)
        val source = kept.holding(bytes)
        kept.answer = { file }
        EmbeddingModelDelivery(files, kept).deliver()
        assertArrayEquals(bytes, modelFile.readBytes())
        assertFalse("moved, so there was never a second copy", source.exists())
        assertEquals(files.modelFile, modelFile)
        assertFalse(modelFile.path.startsWith(kept.folder.path))
    }

    @Test
    fun `a file that cannot be moved is copied, and one there is no room to copy is the download's to fetch or refuse`() = runBlocking<Unit> {
        val source = pack.holding(bytes)
        pack.answer = { file }
        // A folder the file cannot be taken out of.
        assertTrue(pack.folder.setWritable(false))
        val movable = runCatching { Files.move(source.toPath(), File(root, "probe").toPath()) }.isSuccess
        if (movable) Files.move(File(root, "probe").toPath(), source.toPath())
        try {
            // No room for a second copy beside the pack's. The pack is
            // discarded, and with it gone the download is the one to say
            // whether there is room: here there is still none.
            free = 1_000
            if (!movable) {
                thrownBy<EmbeddingModelError.InsufficientStorage> { delivery.deliver() }
                assertEquals(0, requests.size)
                assertNotInstalled()
                assertTrue(pack.discards.get() >= 1)
                pack.holding(bytes)
            }
            free = Long.MAX_VALUE
            delivery.deliver()
            assertArrayEquals(bytes, modelFile.readBytes())
            assertEquals("copied from the pack, not downloaded", 0, requests.size)
        } finally {
            pack.folder.setWritable(true)
        }
    }

    @Test
    fun `an installed model asks neither the store nor the download host for anything`() = runBlocking<Unit> {
        directory.mkdirs()
        modelFile.writeBytes(bytes)
        val progress = CopyOnWriteArrayList<Double>()
        delivery.deliver(onProgress = { progress.add(it) })
        assertEquals(0, pack.fetches.get())
        assertEquals(0, pack.discards.get())
        assertEquals(0, requests.size)
        assertEquals(listOf(1.0), progress.toList())
    }

    @Test
    fun `with no store at all the file is downloaded as it always was`() = runBlocking<Unit> {
        EmbeddingModelDelivery(files, pack = null).deliver()
        assertArrayEquals(bytes, modelFile.readBytes())
        assertEquals(1, requests.size)
        assertFalse(packNote.exists())
    }

    // The store cannot

    @Test
    fun `a store that cannot supply the file is followed by the download`() = runBlocking<Unit> {
        for (reason in listOf("error -2", "waiting for wifi", "requires confirmation", "status 0")) {
            modelFile.delete()
            requests.clear()
            pack.answer = { throw PackUnavailable(reason) }
            delivery.deliver()
            assertInstalled()
            assertEquals(reason, 1, requests.size)
        }
        assertEquals("the store was told to stop each time", 4, pack.discards.get())
    }

    @Test
    fun `a store that throws anything else is followed by the download too`() = runBlocking<Unit> {
        pack.answer = { throw IllegalStateException("the store's own trouble") }
        delivery.deliver()
        assertInstalled()
        assertEquals(1, requests.size)
        assertEquals(1, pack.discards.get())
    }

    @Test
    fun `a delivery that says nothing is given up on, and the file is downloaded`() = runTest {
        pack.answer = { awaitCancellation() }
        delivery.deliver()
        assertTrue("it was waited for, for the whole of the bound", currentTime >= EmbeddingModelDelivery.STALL_TIMEOUT.inWholeMilliseconds)
        assertTrue("and not much longer", currentTime < 2 * EmbeddingModelDelivery.STALL_TIMEOUT.inWholeMilliseconds)
        assertInstalled()
        assertEquals(1, requests.size)
        assertEquals("the store was told to stop", 1, pack.discards.get())
    }

    @Test
    fun `a delivery that repeats one figure is saying nothing`() = runTest {
        pack.answer = { onProgress ->
            repeat(Int.MAX_VALUE) {
                onProgress(0.4)
                delay(10.seconds)
            }
            file
        }
        delivery.deliver()
        assertTrue(currentTime < 2 * EmbeddingModelDelivery.STALL_TIMEOUT.inWholeMilliseconds)
        assertInstalled()
        assertEquals(1, requests.size)
    }

    @Test
    fun `a slow delivery that keeps moving is waited for however long it takes`() = runTest {
        pack.holding(bytes)
        pack.answer = { onProgress ->
            // Twenty steps, each just inside the bound: forty minutes in all.
            for (step in 1..20) {
                delay(EmbeddingModelDelivery.STALL_TIMEOUT - 1.seconds)
                onProgress(step / 20.0)
            }
            file
        }
        delivery.deliver()
        assertTrue(currentTime > 19 * (EmbeddingModelDelivery.STALL_TIMEOUT - 1.seconds).inWholeMilliseconds)
        assertInstalled()
        assertEquals("the store delivered, so nothing was downloaded", 0, requests.size)
    }

    @Test
    fun `bytes that are not the pinned file are refused, the pack is discarded, and the file is downloaded`() = runBlocking<Unit> {
        val wrong = mapOf(
            "the right size and other bytes" to bytes.copyOf().also { it[1_234] = (it[1_234] + 1).toByte() },
            "a file cut short" to bytes.copyOf(bytes.size - 1),
            "an empty file" to ByteArray(0),
        )
        var discardsBefore = 0
        for ((what, content) in wrong) {
            modelFile.delete()
            requests.clear()
            pack.holding(content)
            pack.answer = { file }
            delivery.deliver()
            assertEquals(what, 1, requests.size)
            assertInstalled()
            assertTrue("$what: the pack was discarded", pack.discards.get() > discardsBefore)
            discardsBefore = pack.discards.get()
        }
        // And a file the store says is there and is not.
        modelFile.delete()
        requests.clear()
        pack.answer = { File(folder, "missing.litertlm") }
        delivery.deliver()
        assertEquals(1, requests.size)
        assertInstalled()
    }

    @Test
    fun `a store with no room is told as no room, and nothing is downloaded`() = runBlocking<Unit> {
        pack.answer = { throw EmbeddingModelError.InsufficientStorage() }
        val error = thrownBy<EmbeddingModelError.InsufficientStorage> { delivery.deliver() }
        assertEquals("Not enough free storage to download the search model.", error.userFacingMessage)
        assertEquals(0, requests.size)
        assertNotInstalled()
        assertEquals(1, pack.discards.get())
    }

    @Test
    fun `a network that fails under the store is no connection once, and the store's own fault the second time online`() = runBlocking<Unit> {
        pack.answer = { throw EmbeddingModelError.Offline() }
        // The first time: for the work to try again, with nothing downloaded.
        thrownBy<EmbeddingModelError.Offline> { delivery.deliver() }
        assertEquals(0, requests.size)
        assertNotInstalled()

        // Again, with the phone itself offline: still no connection.
        online = false
        thrownBy<EmbeddingModelError.Offline> { delivery.deliver() }
        thrownBy<EmbeddingModelError.Offline> { delivery.deliver() }
        assertEquals(0, requests.size)

        // Again, with the phone online: it is the store that cannot, and the download takes over.
        online = true
        delivery.deliver()
        assertInstalled()
        assertEquals(1, requests.size)
        assertEquals(4, pack.fetches.get())
    }

    @Test
    fun `one network failure is forgotten once the store has delivered`() = runBlocking<Unit> {
        pack.answer = { throw EmbeddingModelError.Offline() }
        thrownBy<EmbeddingModelError.Offline> { delivery.deliver() }
        pack.holding(bytes)
        pack.answer = { file }
        delivery.deliver()
        assertInstalled()
        // Removed and asked for again: one failure is the first again, not the second.
        files.remove()
        pack.answer = { throw EmbeddingModelError.Offline() }
        thrownBy<EmbeddingModelError.Offline> { delivery.deliver() }
        assertEquals(0, requests.size)
    }

    // The reader stops it

    @Test
    fun `a cancelled delivery stops the store, and nothing is downloaded in its place`() = runBlocking<Unit> {
        pack.answer = { awaitCancellation() }
        val job = launch(Dispatchers.Default) { delivery.deliver() }
        pack.fetching.await()
        job.cancelAndJoin()
        assertTrue(job.isCancelled)
        assertEquals("the store was told to stop", 1, pack.discards.get())
        assertEquals("cancel never falls back to the download", 0, requests.size)
        assertNotInstalled()
        assertFalse(packNote.exists())
    }

    // What a dead process left

    @Test
    fun `a pack an earlier process fetched and never removed goes at the next launch, and nothing is asked without one`() = runBlocking<Unit> {
        delivery.discardLeftoverPack()
        assertEquals("no note, so the store is not touched", 0, pack.discards.get())

        pack.holding(bytes)
        directory.mkdirs()
        packNote.writeText("")
        delivery.discardLeftoverPack()
        assertEquals(1, pack.discards.get())
        assertFalse(packNote.exists())
        assertFalse(pack.folder.exists())
    }

    @Test
    fun `the launch's sweep leaves a delivery that is running alone`() = runBlocking<Unit> {
        // Work an earlier process queued, fetching again by the time the launch looks.
        val release = CompletableDeferred<Unit>()
        pack.holding(bytes)
        pack.answer = {
            release.await()
            file
        }
        val job = launch(Dispatchers.Default) { delivery.deliver() }
        pack.fetching.await()
        assertTrue("the note of a pack is there while it is fetched", packNote.exists())

        delivery.discardLeftoverPack()
        assertEquals("not left over: it is being fetched", 0, pack.discards.get())

        release.complete(Unit)
        job.join()
        assertInstalled()
        assertEquals(0, requests.size)
    }

    @Test
    fun `a pack that would not be discarded is noted, and tried again`() = runBlocking<Unit> {
        val stubborn = object : ModelPackSource {
            var refuses = true
            var discards = 0
            override suspend fun fetch(onProgress: (Double) -> Unit): File = throw PackUnavailable("error -100")
            override suspend fun discard() {
                discards += 1
                if (refuses) throw IllegalStateException("the store would not")
            }
        }
        val delivery = EmbeddingModelDelivery(files, stubborn)
        delivery.deliver()
        assertArrayEquals("the download still installs the file", bytes, modelFile.readBytes())
        assertTrue("the note stays while the pack may", packNote.exists())
        stubborn.refuses = false
        delivery.discardLeftoverPack()
        assertFalse(packNote.exists())
    }

    @Test
    fun `a file half-adopted by a dead process is swept at launch`() = runBlocking<Unit> {
        directory.mkdirs()
        adopted.writeBytes(bytes)
        files.discardStalePart()
        assertFalse(adopted.exists())
    }

    // Through the model

    @Test
    fun `the model's state follows a delivery from nothing to ready, and removing the model discards the pack`() = runBlocking<Unit> {
        pack.holding(bytes)
        pack.answer = { onProgress ->
            onProgress(0.5)
            file
        }
        val model = LiteRtEmbeddingModel(files, File(root, "cache"), FakeEmbeddingRuntime(), delivery = delivery)
        assertEquals(EmbeddingModelState.NotInstalled, model.state.value)
        val seen = CopyOnWriteArrayList<EmbeddingModelState>()
        model.download { seen.add(model.state.value) }
        assertEquals(listOf(EmbeddingModelState.Downloading(0.5), EmbeddingModelState.Downloading(1.0)), seen.toList())
        assertEquals(EmbeddingModelState.Ready, model.state.value)
        assertEquals(0, requests.size)
        assertEquals(1, model.embed(listOf("a"), EmbeddingMode.QUERY).size)

        val discardsBefore = pack.discards.get()
        model.remove()
        assertEquals(EmbeddingModelState.NotInstalled, model.state.value)
        assertFalse(modelFile.exists())
        assertEquals("a removal reaches the store too", discardsBefore + 1, pack.discards.get())
    }

    @Test
    fun `a store with no room is the model's failure to show, with its sentence`() = runBlocking<Unit> {
        pack.answer = { throw EmbeddingModelError.InsufficientStorage() }
        val model = LiteRtEmbeddingModel(files, File(root, "cache"), FakeEmbeddingRuntime(), delivery = delivery)
        thrownBy<EmbeddingModelError.InsufficientStorage> { model.download() }
        assertEquals(EmbeddingModelState.Failed("Not enough free storage to download the search model."), model.state.value)
    }
}
