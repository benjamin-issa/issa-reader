package com.benjaminissa.issareader.ask.android

import com.benjaminissa.issareader.ask.EmbeddingFault
import com.benjaminissa.issareader.ask.EmbeddingMath
import com.benjaminissa.issareader.ask.EmbeddingMode
import com.benjaminissa.issareader.testing.Fixtures
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.cancel
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import org.junit.After
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test
import java.io.File
import java.nio.file.Files
import java.security.MessageDigest
import kotlin.math.abs
import kotlin.math.sqrt
import kotlin.time.Duration.Companion.minutes

/** A model over the scripted engine, with a small file standing in for the real one. */
internal class EmbeddingRig(installed: Boolean = true, tokenLimit: Int = 512) {
    val root: File = Files.createTempDirectory("issa-embedding").toFile()
    val bytes = ByteArray(4_096) { (it * 7 + 3).toByte() }
    val spec = EmbeddingModelFile("model.litertlm", bytes.size.toLong(), sha256(bytes), revision = "revision-a")
    val files = EmbeddingModelDownloader(File(root, "AskModels/test-model"), baseUrl = "https://localhost:1/", file = spec)
    val cache = File(root, "cache/AskModels/test-model")
    val runtime = FakeEmbeddingRuntime(tokenLimit)

    /** The model's clock, in nanoseconds. */
    @Volatile var clock = 0L

    init {
        if (installed) install()
    }

    val model = LiteRtEmbeddingModel(files, cache, runtime, nanoTime = { clock })

    fun install(content: ByteArray = bytes) {
        files.directory.mkdirs()
        files.modelFile.writeBytes(content)
    }

    fun delete() {
        root.deleteRecursively()
    }

    companion object {
        fun sha256(bytes: ByteArray): String =
            MessageDigest.getInstance("SHA-256").digest(bytes).joinToString("") { "%02x".format(it) }
    }
}

/** What [block] threw, which has to be a [T]. */
internal suspend inline fun <reified T : Throwable> thrownBy(block: suspend () -> Unit): T {
    try {
        block()
    } catch (error: Throwable) {
        if (error is T) return error
        throw AssertionError("expected ${T::class.simpleName}, got $error", error)
    }
    throw AssertionError("expected ${T::class.simpleName}, and nothing was thrown")
}

/** What goes to the engine, and what comes back from it. */
class EmbeddingRequestTest {
    private val rig = EmbeddingRig()

    @After
    fun tearDown() = rig.delete()

    @Test
    fun `a passage and a question each carry their own prompt`() = runBlocking<Unit> {
        rig.model.embed(listOf("The Cat only grinned."), EmbeddingMode.DOCUMENT)
        rig.model.embed(listOf("Who is the Cheshire Cat?"), EmbeddingMode.QUERY)
        assertEquals(
            listOf("title: none | text: The Cat only grinned.", "task: search result | query: Who is the Cheshire Cat?"),
            rig.runtime.session.attempts.toList(),
        )
    }

    @Test
    fun `one normalised vector per text, in the order asked`() = runBlocking<Unit> {
        val texts = listOf("first", "second", "third")
        val vectors = rig.model.embed(texts, EmbeddingMode.DOCUMENT)
        assertEquals(3, vectors.size)
        for ((text, vector) in texts.zip(vectors)) {
            val expected = EmbeddingMath.l2Normalize(FakeEmbeddingRuntime.vectorFor("title: none | text: $text"))
            assertArrayEquals(text, expected, vector, 0f)
            assertEquals(768, vector.size)
            assertEquals(1.0, sqrt(vector.sumOf { (it * it).toDouble() }), 1e-4)
        }
    }

    @Test
    fun `nothing asked is nothing loaded`() = runBlocking<Unit> {
        assertEquals(emptyList<FloatArray>(), rig.model.embed(emptyList(), EmbeddingMode.DOCUMENT))
        assertEquals(0, rig.runtime.opens.get())
    }

    @Test
    fun `a vector of the wrong size, a value that is not a number, and all zeros are each that text's failure`() = runBlocking<Unit> {
        val bad: List<FloatArray> = listOf(
            FloatArray(767) { 1f },
            FloatArray(768) { if (it == 5) Float.NaN else 1f },
            FloatArray(768) { if (it == 5) Float.POSITIVE_INFINITY else 1f },
            FloatArray(768),
            FloatArray(768) { 1e-9f },
        )
        for (vector in bad) {
            rig.runtime.vector = { text -> if (text.endsWith("bad")) vector else FakeEmbeddingRuntime.vectorFor(text) }
            val error = thrownBy<EmbeddingModelError.InferenceFailed> { rig.model.embed(listOf("good", "bad"), EmbeddingMode.DOCUMENT) }
            // The text's failure, not the model's: the index may set the span aside for it.
            assertFalse((error as Throwable) is EmbeddingFault)
            // The text beside it is still embedded when asked for alone, as the index does.
            assertEquals(1, rig.model.embed(listOf("good"), EmbeddingMode.DOCUMENT).size)
        }
        assertEquals(1, rig.runtime.opens.get())
    }

    @Test
    fun `the engine running and throwing on a text is that text's failure, with the sentence to show`() = runBlocking<Unit> {
        rig.runtime.vector = { text ->
            if (text.endsWith("bad")) throw IllegalStateException("native text the reader never sees") else FakeEmbeddingRuntime.vectorFor(text)
        }
        val error = thrownBy<EmbeddingModelError.InferenceFailed> { rig.model.embed(listOf("bad"), EmbeddingMode.QUERY) }
        assertEquals("Couldn't run the on-device search model.", error.userFacingMessage)
        assertFalse((error as Throwable) is EmbeddingFault)
        // The model is still loaded, and still answers the next text.
        assertTrue(rig.model.isResident)
        assertEquals(1, rig.model.embed(listOf("good"), EmbeddingMode.QUERY).size)
        assertEquals(1, rig.runtime.opens.get())
    }

    /** Nothing can be embedded with a closed engine, so no text is to blame for it. */
    @Test
    fun `an engine found closed is the model's failure, not the text's, and the next call loads it again`() = runBlocking<Unit> {
        rig.model.embed(listOf("a"), EmbeddingMode.DOCUMENT)
        rig.runtime.vector = { throw SessionClosed() }
        val fault = thrownBy<EmbeddingFault.Unavailable> { rig.model.embed(listOf("a", "b"), EmbeddingMode.DOCUMENT) }
        assertTrue(fault.isSystemic)
        assertNull("no sentence of its own", EmbeddingModelError.behind(fault))
        assertFalse(rig.model.isResident)

        rig.runtime.vector = { FakeEmbeddingRuntime.vectorFor(it) }
        assertEquals(2, rig.model.embed(listOf("a", "b"), EmbeddingMode.DOCUMENT).size)
        assertEquals(2, rig.runtime.opens.get())
    }

    @Test
    fun `a cancellation the engine throws under a running caller is the model failing, not the caller cancelled`() = runBlocking<Unit> {
        rig.runtime.vector = { throw CancellationException("the engine's own") }
        thrownBy<EmbeddingModelError.InferenceFailed> { rig.model.embed(listOf("a"), EmbeddingMode.QUERY) }
    }
}

/** A text of more tokens than the model takes is cut until it fits. */
class EmbeddingTruncationTest {
    private val rig = EmbeddingRig()
    private val prefix = "title: none | text: "

    @After
    fun tearDown() = rig.delete()

    @Test
    fun `an over-long text is cut at its end to nearly the model's window, and embedded`() = runBlocking<Unit> {
        val text = (1..2_000).joinToString(" ") { "w$it" }
        val vectors = rig.model.embed(listOf(text), EmbeddingMode.DOCUMENT)
        assertEquals(1, vectors.size)

        val session = rig.runtime.session
        val embedded = session.embedded.single()
        assertTrue("the start of the text is what is kept", (prefix + text).startsWith(embedded))
        val tokens = FakeEmbeddingRuntime.tokens(embedded)
        assertTrue("$tokens tokens", tokens in 400..512)
        // Refused once, and fitted from what the refusal said.
        assertEquals(2, session.attempts.size)
    }

    @Test
    fun `an engine that does not say how long the text was is given half, and half again`() = runBlocking<Unit> {
        rig.runtime.reportsTokens = false
        rig.runtime.tokenLimit = 250
        val text = (1..2_000).joinToString(" ") { "w$it" }
        rig.model.embed(listOf(text), EmbeddingMode.DOCUMENT)
        val session = rig.runtime.session
        assertEquals(listOf(4_096, 2_048, 1_024), session.attempts.map { it.length })
        assertTrue((prefix + text).startsWith(session.embedded.single()))
    }

    @Test
    fun `nothing longer than the cap is handed to the engine at all`() = runBlocking<Unit> {
        rig.model.embed(listOf("x".repeat(100_000)), EmbeddingMode.DOCUMENT)
        assertEquals(listOf(LiteRtEmbeddingModel.MAX_INPUT_CHARACTERS), rig.runtime.session.attempts.map { it.length })
    }

    @Test
    fun `a text that fits is not touched`() = runBlocking<Unit> {
        val text = (1..300).joinToString(" ") { "w$it" }
        rig.model.embed(listOf(text), EmbeddingMode.DOCUMENT)
        assertEquals(listOf(prefix + text), rig.runtime.session.attempts.toList())
    }

    @Test
    fun `a text that cannot be made to fit is that text's failure, and the next text is embedded`() = runBlocking<Unit> {
        rig.runtime.tokenLimit = 0
        val error = thrownBy<EmbeddingModelError.InferenceFailed> { rig.model.embed(listOf("a b c"), EmbeddingMode.DOCUMENT) }
        assertFalse((error as Throwable) is EmbeddingFault)
        rig.runtime.tokenLimit = 512
        assertEquals(1, rig.model.embed(listOf("a b c"), EmbeddingMode.DOCUMENT).size)
    }

    @Test
    fun `a cut never falls inside a character`() {
        // Six UTF-16 units; half of them would end on the first half of the emoji.
        assertEquals("ab", LiteRtEmbeddingModel.shortened("ab😀cd", InputTooLong(null, 512)))
        val emoji = "😀".repeat(3_000)
        val capped = LiteRtEmbeddingModel.capped(emoji)
        assertTrue(capped.length <= LiteRtEmbeddingModel.MAX_INPUT_CHARACTERS)
        assertFalse(capped.last().isHighSurrogate())
    }

    @Test
    fun `shortening always shortens, in proportion to what the engine counted`() {
        val text = "x".repeat(1_000)
        // 580 tokens against 512: 512/580 of it, less a twentieth.
        assertEquals(838, LiteRtEmbeddingModel.shortened(text, InputTooLong(580, 512))!!.length)
        // A count that is not over the limit says nothing: half.
        assertEquals(500, LiteRtEmbeddingModel.shortened(text, InputTooLong(512, 512))!!.length)
        assertEquals("x", LiteRtEmbeddingModel.shortened("xx", InputTooLong(513, 512)))
        assertNull(LiteRtEmbeddingModel.shortened("x", InputTooLong(null, 512)))
    }

    /** The message is LiteRT-LM 0.20.0's, as its engine threw it for a 170-word text. */
    @Test
    fun `the engine's refusal of an over-long text is read from its message`() {
        val refusal = LiteRtEmbeddingRuntime.tooLong(
            "ComputeEmbedding failed: INVALID_ARGUMENT: ERROR: [third_party/odml/litert_lm/runtime/core/embedding_engine_impl.cc:1766]\n" +
                "└ Input sequence length (580) exceeds maximum supported signature length (512).",
        )
        assertEquals(580, refusal?.tokens)
        assertEquals(512, refusal?.limit)

        val reworded = LiteRtEmbeddingRuntime.tooLong("Input exceeds maximum length.")
        assertNull(reworded?.tokens)
        assertEquals(512, reworded?.limit)

        assertNull(LiteRtEmbeddingRuntime.tooLong("Failed to create loader: INVALID_ARGUMENT: Invalid magic number"))
        assertNull(LiteRtEmbeddingRuntime.tooLong(null))
    }
}

/** When the model is in memory, and what happens to a call it leaves under. */
class EmbeddingResidencyTest {
    private val rig = EmbeddingRig()
    private val model get() = rig.model
    private val runtime get() = rig.runtime

    @After
    fun tearDown() = rig.delete()

    @Test
    fun `the model is loaded by the first text, once, from the installed file`() = runBlocking<Unit> {
        assertEquals(EmbeddingModelState.Ready, model.state.value)
        assertFalse(model.isResident)
        assertEquals(0, runtime.opens.get())

        model.embed(listOf("a"), EmbeddingMode.DOCUMENT)
        assertTrue(model.isResident)
        model.embed(listOf("b", "c"), EmbeddingMode.QUERY)
        assertEquals(1, runtime.opens.get())
        assertEquals(rig.files.modelFile to rig.cache, runtime.openedWith.single())
        assertTrue(rig.cache.isDirectory)
    }

    @Test
    fun `a model that is not installed is not loaded`() = runBlocking<Unit> {
        rig.files.modelFile.delete()
        val fault = thrownBy<EmbeddingFault.Unavailable> { model.embed(listOf("a"), EmbeddingMode.DOCUMENT) }
        assertTrue(fault.isSystemic)
        val error = EmbeddingModelError.behind(fault) as EmbeddingModelError.ModelNotInstalled
        assertEquals("The on-device search model isn't downloaded yet.", error.userFacingMessage)
        assertFalse(model.prewarm())
        assertEquals(0, runtime.opens.get())
    }

    /** The engine takes the process down on a file cut short, so it is never shown one. */
    @Test
    fun `a file of the wrong size is never handed to the engine`() = runBlocking<Unit> {
        rig.install(rig.bytes.copyOf(rig.bytes.size - 1))
        assertFalse(model.isInstalledOnDisk())
        assertTrue(EmbeddingModelError.behind(thrownBy<EmbeddingFault.Unavailable> { model.embed(listOf("a"), EmbeddingMode.DOCUMENT) }) is EmbeddingModelError.ModelNotInstalled)
        rig.install(rig.bytes + 0.toByte())
        assertTrue(EmbeddingModelError.behind(thrownBy<EmbeddingFault.Unavailable> { model.embed(listOf("a"), EmbeddingMode.DOCUMENT) }) is EmbeddingModelError.ModelNotInstalled)
        assertEquals(0, runtime.opens.get())
    }

    @Test
    fun `prewarm loads the model before anything is asked of it`() = runBlocking<Unit> {
        assertTrue(model.prewarm())
        assertTrue(model.isResident)
        assertTrue(model.prewarm())
        model.embed(listOf("a"), EmbeddingMode.DOCUMENT)
        assertEquals(1, runtime.opens.get())
    }

    @Test
    fun `prewarm says no for a model that will not load, and does not throw`() = runBlocking<Unit> {
        runtime.openError = IllegalStateException("no")
        assertFalse(model.prewarm())
        assertFalse(model.isResident)
    }

    @Test
    fun `unload closes the model, and the next text loads it again`() = runBlocking<Unit> {
        model.embed(listOf("a"), EmbeddingMode.DOCUMENT)
        val first = runtime.session
        model.unload()
        assertFalse(model.isResident)
        first.awaitClosed()

        model.embed(listOf("b"), EmbeddingMode.DOCUMENT)
        assertEquals(2, runtime.opens.get())
        assertTrue(model.isResident)
        assertFalse(runtime.session.isClosed)
        // Unloading what is not loaded is nothing.
        model.unload()
        model.unload()
    }

    @Test
    fun `the idle unload waits for the model to have been left alone`() = runBlocking<Unit> {
        assertFalse("nothing loaded", model.unloadIfIdle(5.minutes))
        rig.clock = 1.minutes.inWholeNanoseconds
        model.embed(listOf("a"), EmbeddingMode.DOCUMENT)

        rig.clock = 5.minutes.inWholeNanoseconds
        assertFalse("used four minutes ago", model.unloadIfIdle(5.minutes))
        assertTrue(model.isResident)

        rig.clock = 6.minutes.inWholeNanoseconds
        assertTrue(model.unloadIfIdle(5.minutes))
        assertFalse(model.isResident)
        runtime.session.awaitClosed()
    }

    @Test
    fun `the idle unload leaves a model that is in use`() = runBlocking<Unit> {
        model.prewarm()
        val hold = FakeEmbeddingRuntime.Hold()
        runtime.holdEmbed = hold
        val call = async(Dispatchers.Default) { model.embed(listOf("a"), EmbeddingMode.DOCUMENT) }
        hold.awaitEntered()
        rig.clock = 60.minutes.inWholeNanoseconds
        assertFalse(model.unloadIfIdle(5.minutes))
        hold.release()
        assertEquals(1, call.await().size)
        assertTrue(model.isResident)
    }

    /** Rule: an unload is not a cancellation. The caller is still running, and falls back to the keyword search. */
    @Test
    fun `an unload that lands on a load fails that call with its own error, and the loaded model is thrown away`() = runBlocking<Unit> {
        val hold = FakeEmbeddingRuntime.Hold()
        runtime.holdOpen = hold
        val call = async(Dispatchers.Default) { runCatching { model.embed(listOf("a"), EmbeddingMode.DOCUMENT) } }
        hold.awaitEntered()
        model.unload()
        runtime.holdOpen = null
        hold.release()

        val error = call.await().exceptionOrNull()
        assertTrue("$error", error is EmbeddingFault.Unloaded)
        assertFalse(error is CancellationException)
        assertTrue((error as EmbeddingFault).isSystemic)
        assertFalse(model.isResident)
        val discarded = runtime.session
        discarded.awaitClosed()
        assertTrue("never used", discarded.attempts.isEmpty())

        // Asked again, it loads again.
        assertEquals(1, model.embed(listOf("a"), EmbeddingMode.DOCUMENT).size)
        assertEquals(2, runtime.opens.get())
    }

    @Test
    fun `an unload that lands on an inference fails that call with its own error, and the rest of its texts are not run`() = runBlocking<Unit> {
        model.prewarm()
        val hold = FakeEmbeddingRuntime.Hold()
        runtime.holdEmbed = hold
        val call = async(Dispatchers.Default) { runCatching { model.embed(listOf("a", "b", "c"), EmbeddingMode.DOCUMENT) } }
        hold.awaitEntered()
        model.unload()
        hold.release()

        val error = call.await().exceptionOrNull()
        assertTrue("$error", error is EmbeddingFault.Unloaded)
        assertFalse(error is CancellationException)
        assertTrue((error as EmbeddingFault).isSystemic)
        val session = runtime.session
        session.awaitClosed()
        assertEquals("only the text that was running", 1, session.attempts.size)
        assertEquals("closed after that text, never under it", 1, runtime.mostAtOnce.get())
        assertEquals(1, runtime.opens.get())
    }

    @Test
    fun `an unload between two of a call's texts fails the call rather than load the model again under it`() = runBlocking<Unit> {
        model.prewarm()
        // The second caller's one text unloads the model as it is embedded:
        // after the first caller's first text, and before its second.
        runtime.vector = { text ->
            if (text.endsWith("other")) model.unload()
            FakeEmbeddingRuntime.vectorFor(text)
        }
        val hold = FakeEmbeddingRuntime.Hold()
        runtime.holdEmbed = hold
        val first = async(Dispatchers.Default) { runCatching { model.embed(listOf("a1", "a2"), EmbeddingMode.DOCUMENT) } }
        hold.awaitEntered()
        val second = async(Dispatchers.Default) { runCatching { model.embed(listOf("other"), EmbeddingMode.DOCUMENT) } }
        // Long enough for the second to be waiting its turn, ahead of the first's second text.
        delay(100)
        hold.release()

        assertTrue(second.await().exceptionOrNull() is EmbeddingFault.Unloaded)
        assertTrue(first.await().exceptionOrNull() is EmbeddingFault.Unloaded)
        assertEquals(listOf("title: none | text: a1", "title: none | text: other"), runtime.session.attempts.toList())
        assertEquals(1, runtime.opens.get())
    }

    /** Rule: the model is never loaded by a call that is already cancelled. */
    @Test
    fun `a call that is already cancelled does not load the model`() = runBlocking<Unit> {
        var failure: Throwable? = null
        val job = launch(Dispatchers.Default) {
            currentCoroutineContext().cancel()
            try {
                model.embed(listOf("a"), EmbeddingMode.DOCUMENT)
            } catch (error: Throwable) {
                failure = error
                throw error
            }
        }
        job.join()
        assertTrue("$failure", failure is CancellationException)
        assertEquals(0, runtime.opens.get())
        assertFalse(model.isResident)

        val prewarm = launch(Dispatchers.Default) {
            currentCoroutineContext().cancel()
            model.prewarm()
        }
        prewarm.join()
        assertEquals(0, runtime.opens.get())
    }

    @Test
    fun `a call cancelled while it waits its turn does not load the model either`() = runBlocking<Unit> {
        val hold = FakeEmbeddingRuntime.Hold()
        runtime.holdOpen = hold
        val first = async(Dispatchers.Default) { runCatching { model.embed(listOf("a"), EmbeddingMode.DOCUMENT) } }
        hold.awaitEntered()
        var failure: Throwable? = null
        val second = launch(Dispatchers.Default) {
            try {
                model.embed(listOf("b"), EmbeddingMode.DOCUMENT)
            } catch (error: Throwable) {
                failure = error
                throw error
            }
        }
        // Long enough for the second to be waiting behind the first's load.
        delay(100)
        // The first's load is thrown away, so the second's turn would find nothing loaded.
        model.unload()
        second.cancel()
        runtime.holdOpen = null
        hold.release()

        assertTrue(first.await().exceptionOrNull() is EmbeddingFault.Unloaded)
        second.join()
        assertTrue("$failure", failure is CancellationException)
        assertEquals("only the first call's load", 1, runtime.opens.get())
        assertFalse(model.isResident)
    }

    @Test
    fun `a caller cancelled during an inference sees its cancellation, and the model stays loaded`() = runBlocking<Unit> {
        model.prewarm()
        val hold = FakeEmbeddingRuntime.Hold()
        runtime.holdEmbed = hold
        var failure: Throwable? = null
        val job = launch(Dispatchers.Default) {
            try {
                model.embed(listOf("a", "b"), EmbeddingMode.DOCUMENT)
            } catch (error: Throwable) {
                failure = error
                throw error
            }
        }
        hold.awaitEntered()
        job.cancel()
        hold.release()
        job.join()

        assertTrue("$failure", failure is CancellationException)
        assertFalse(failure is EmbeddingModelError)
        assertTrue(model.isResident)
        assertEquals("the second text was never run", 1, runtime.session.attempts.size)
        assertFalse(runtime.session.isClosed)
    }

    @Test
    fun `loads and inferences take turns, however many callers there are`() = runBlocking<Unit> {
        val calls = (1..8).map { caller ->
            async(Dispatchers.Default) { model.embed((1..5).map { "caller $caller text $it" }, EmbeddingMode.DOCUMENT) }
        }
        val results = calls.awaitAll()
        assertEquals(1, runtime.opens.get())
        assertEquals(1, runtime.mostAtOnce.get())
        assertEquals(40, runtime.session.embedded.size)
        // Each caller got its own texts' vectors, in its own order.
        for ((index, vectors) in results.withIndex()) {
            val expected = (1..5).map { EmbeddingMath.l2Normalize(FakeEmbeddingRuntime.vectorFor("title: none | text: caller ${index + 1} text $it")) }
            for ((want, got) in expected.zip(vectors)) assertArrayEquals(want, got, 0f)
        }
    }

    @Test
    fun `a model that will not load from an intact file is the engine's failure, and the file is kept`() = runBlocking<Unit> {
        runtime.openError = IllegalStateException("the engine would not start")
        val fault = thrownBy<EmbeddingFault.Unavailable> { model.embed(listOf("a"), EmbeddingMode.DOCUMENT) }
        assertTrue(fault.isSystemic)
        assertEquals("Couldn't run the on-device search model.", (EmbeddingModelError.behind(fault) as EmbeddingModelError.InferenceFailed).userFacingMessage)
        assertTrue(EmbeddingModelError.behind(thrownBy<EmbeddingFault.Unavailable> { model.embed(listOf("a"), EmbeddingMode.DOCUMENT) }) is EmbeddingModelError.InferenceFailed)
        assertTrue(model.isInstalledOnDisk())
        assertEquals(EmbeddingModelState.Ready, model.state.value)

        runtime.openError = null
        assertEquals(1, model.embed(listOf("a"), EmbeddingMode.DOCUMENT).size)
    }

    @Test
    fun `a model that will not load from a file that no longer matches is damaged, and the file is deleted`() = runBlocking<Unit> {
        // The right size, and one byte that is not what was verified.
        rig.install(rig.bytes.copyOf().also { it[1_000] = (it[1_000] + 1).toByte() })
        runtime.openError = IllegalStateException("invalid model")
        val fault = thrownBy<EmbeddingFault.Unavailable> { model.embed(listOf("a"), EmbeddingMode.DOCUMENT) }
        assertTrue(fault.isSystemic)
        val error = EmbeddingModelError.behind(fault) as EmbeddingModelError.CorruptAsset
        assertEquals("The search model files look damaged. Try downloading them again.", error.userFacingMessage)
        assertFalse(rig.files.modelFile.exists())
        assertEquals(EmbeddingModelState.Failed(error.userFacingMessage), model.state.value)
        assertTrue(EmbeddingModelError.behind(thrownBy<EmbeddingFault.Unavailable> { model.embed(listOf("a"), EmbeddingMode.DOCUMENT) }) is EmbeddingModelError.ModelNotInstalled)
        assertEquals(EmbeddingModelState.NotInstalled, model.refreshState())
    }

    /** A 32-bit process: the runtime has no native library for it. */
    @Test
    fun `a runtime with no native library for this processor fails the call, not the app`() = runBlocking<Unit> {
        runtime.openError = UnsatisfiedLinkError("no litertlm_jni")
        val fault = thrownBy<EmbeddingFault.Unavailable> { model.embed(listOf("a"), EmbeddingMode.DOCUMENT) }
        assertTrue(fault.isSystemic)
        assertTrue(EmbeddingModelError.behind(fault) is EmbeddingModelError.InferenceFailed)
        assertTrue(model.isInstalledOnDisk())
        assertFalse(model.prewarm())
    }

    @Test
    fun `running out of memory while loading is the model's failure, and the file is kept`() = runBlocking<Unit> {
        runtime.openError = OutOfMemoryError("no room for the weights")
        val fault = thrownBy<EmbeddingFault.Unavailable> { model.embed(listOf("a", "b"), EmbeddingMode.DOCUMENT) }
        assertTrue(fault.isSystemic)
        assertTrue(EmbeddingModelError.behind(fault) is EmbeddingModelError.InferenceFailed)
        assertTrue(model.isInstalledOnDisk())
        assertFalse(model.isResident)
        assertFalse(model.prewarm())

        // With room again, it loads.
        runtime.openError = null
        assertEquals(2, model.embed(listOf("a", "b"), EmbeddingMode.DOCUMENT).size)
    }

    @Test
    fun `remove unloads the model and deletes its file, a half download and the engine's cache`() = runBlocking<Unit> {
        model.embed(listOf("a"), EmbeddingMode.DOCUMENT)
        File(rig.cache, "weights.cache").writeText("compiled")
        val part = File(rig.files.directory, "model.litertlm.part").apply { writeText("half") }
        val note = File(rig.files.directory, "model.litertlm.part.json").apply { writeText("{}") }

        model.remove()
        runtime.session.awaitClosed()
        assertFalse(model.isResident)
        assertFalse(model.isInstalledOnDisk())
        assertFalse(rig.files.modelFile.exists())
        assertFalse(part.exists())
        assertFalse(note.exists())
        assertFalse(rig.cache.exists())
        assertFalse(rig.files.directory.exists())
        assertEquals(EmbeddingModelState.NotInstalled, model.state.value)
        assertTrue(EmbeddingModelError.behind(thrownBy<EmbeddingFault.Unavailable> { model.embed(listOf("a"), EmbeddingMode.DOCUMENT) }) is EmbeddingModelError.ModelNotInstalled)
    }

    @Test
    fun `a removal that lands on an inference fails that call with its own error`() = runBlocking<Unit> {
        model.prewarm()
        val hold = FakeEmbeddingRuntime.Hold()
        runtime.holdEmbed = hold
        val call = async(Dispatchers.Default) { runCatching { model.embed(listOf("a", "b"), EmbeddingMode.DOCUMENT) } }
        hold.awaitEntered()
        val removal = launch(Dispatchers.Default) { model.remove() }
        // The removal does not wait for the text: it has unloaded once the file is gone.
        while (rig.files.modelFile.exists()) delay(5)
        hold.release()
        removal.join()

        assertTrue(call.await().exceptionOrNull() is EmbeddingFault.Unloaded)
        runtime.session.awaitClosed()
        assertEquals(1, runtime.opens.get())
    }
}

/** The sentences, word for word the Apple apps'. */
class EmbeddingModelErrorTest {
    @Test
    fun `every failure has the sentence the reader is shown`() {
        val sentences = mapOf(
            EmbeddingModelError.InsufficientStorage() to "Not enough free storage to download the search model.",
            EmbeddingModelError.ChecksumMismatch() to "The download didn't verify cleanly. Try again.",
            EmbeddingModelError.DownloadFailed(503) to "Couldn't download the search model right now. Check your connection and try again.",
            EmbeddingModelError.CorruptAsset() to "The search model files look damaged. Try downloading them again.",
            EmbeddingModelError.ModelNotInstalled() to "The on-device search model isn't downloaded yet.",
            EmbeddingModelError.InferenceFailed() to "Couldn't run the on-device search model.",
            EmbeddingModelError.Withdrawn() to "Couldn't download the search model right now. Check your connection and try again.",
            EmbeddingModelError.Offline() to "No internet connection. Try again when you're back online.",
        )
        for ((error, sentence) in sentences) {
            assertEquals(sentence, error.userFacingMessage)
            assertEquals(sentence, error.message)
            assertFalse("not a cancellation", (error as Throwable) is CancellationException)
        }
    }

    /** What the index reads to decide whether a span may be blamed. */
    @Test
    fun `an unload and an unavailable model are systemic, and are not cancellations`() {
        for (fault in listOf<EmbeddingFault>(EmbeddingFault.Unloaded(), EmbeddingFault.Unavailable(EmbeddingModelError.ModelNotInstalled()))) {
            assertTrue(fault.isSystemic)
            assertFalse((fault as Throwable) is CancellationException)
        }
    }

    @Test
    fun `the sentence behind a fault is found wherever it sits`() {
        val damaged = EmbeddingModelError.CorruptAsset()
        assertEquals(damaged, EmbeddingModelError.behind(damaged))
        assertEquals(damaged, EmbeddingModelError.behind(EmbeddingFault.Unavailable(damaged)))
        // As a coroutine hands it on with its stack trace recovered: a copy, with the original as its cause.
        assertEquals(damaged, EmbeddingModelError.behind(EmbeddingFault.Unavailable(EmbeddingFault.Unavailable(damaged))))
        assertNull(EmbeddingModelError.behind(EmbeddingFault.Unloaded()))
        assertNull(EmbeddingModelError.behind(IllegalStateException("anything else")))
    }

    @Test
    fun `the pinned file is the one the download page is told about`() {
        val pinned = EmbeddingModelDownloader.PINNED_FILE
        assertEquals(LiteRtEmbeddingModel.TOTAL_DOWNLOAD_BYTES, pinned.sizeBytes)
        assertEquals(164_626_432L, pinned.sizeBytes)
        assertEquals("2d079ee2f6f066b1f368e8d7c819f55214eaef1d0513b312321901f30ab286fb", pinned.sha256)
        assertEquals(
            "https://huggingface.co/litert-community/embeddinggemma-2-text-270m-litert-lm/resolve/" +
                "9be6e8b90982095dc05c2bd162e4b954ee4dbac7/",
            LiteRtEmbeddingModel.DEFAULT_BASE_URL,
        )
        assertEquals("embeddinggemma-2-text-270m-litertlm", LiteRtEmbeddingModel.MODEL_ID)
        assertEquals(128L * 1_024 * 1_024, EmbeddingModelDownloader.FREE_SPACE_HEADROOM_BYTES)
    }

    /** The device suite is run against whatever that script pushed. */
    @Test
    fun `the script that puts the file on a device pins the same file`() {
        val pinned = EmbeddingModelDownloader.PINNED_FILE
        val script = Fixtures.file("scripts/android-push-ask-model.sh").readText()
        assertTrue(script.contains("REVISION=\"${pinned.revision}\""))
        assertTrue(script.contains("NAME=\"${pinned.name}\""))
        assertTrue(script.contains("SHA256=\"${pinned.sha256}\""))
        assertTrue(script.contains("/${EmbeddingModelDownloader.REPOSITORY}/resolve/\$REVISION/\$NAME"))
    }
}

/**
 * The texts and full-precision vectors the device suite holds the real model
 * to (`LiteRtEmbeddingModelDeviceTest`), checked here so a damaged fixture
 * fails on every machine and not only on a phone.
 */
class EmbeddingFixtureTest {
    private val texts = Json.parseToJsonElement(Fixtures.ask("embedding-texts.json").readText()).jsonArray.map { it.jsonObject }
    private val reference = Json.parseToJsonElement(Fixtures.ask("embedding-reference.json").readText()).jsonObject
        .mapValues { (_, vector) -> FloatArray(vector.jsonArray.size) { vector.jsonArray[it].jsonPrimitive.content.toFloat() } }

    @Test
    fun `every text has a full-precision unit vector of the model's size`() {
        val ids = texts.map { it.getValue("id").jsonPrimitive.content }
        assertEquals(listOf("d1", "d2", "d3", "d4", "d5", "d6", "q1", "q2", "q3", "q4", "q5", "dlong"), ids)
        assertEquals(ids.toSet(), reference.keys)
        for (text in texts) {
            val id = text.getValue("id").jsonPrimitive.content
            val mode = text.getValue("mode").jsonPrimitive.content
            assertEquals(id, if (id.startsWith("q")) "query" else "document", mode)
            val vector = reference.getValue(id)
            assertEquals(id, LiteRtEmbeddingModel.EMBEDDING_DIMENSIONS, vector.size)
            assertTrue(id, abs(sqrt(vector.sumOf { (it * it).toDouble() }) - 1.0) < 1e-3)
        }
    }

    /** Which questions the device suite holds to the reference's first choice: those it chose by 0.02 or more. */
    @Test
    fun `three of the five questions have a clear first passage, and two are too close to call`() {
        val passages = listOf("d1", "d2", "d3", "d4", "d5", "d6")
        val outcome = (1..5).associate { number ->
            val question = reference.getValue("q$number")
            val ranked = passages.map { it to EmbeddingMath.cosine(question, reference.getValue(it)) }.sortedByDescending { it.second }
            "q$number" to (ranked[0].first to ranked[0].second - ranked[1].second)
        }
        assertEquals(listOf("d2", "d3", "d4", "d5", "d6"), outcome.values.map { it.first })
        assertEquals(listOf("q3", "q4", "q5"), outcome.filterValues { it.second >= 0.02f }.keys.toList())
        if (outcome.getValue("q1").second >= 0.02f || outcome.getValue("q2").second >= 0.02f) fail("the fixture's margins changed")
    }
}
