package com.benjaminissa.issareader.ask.android

import android.os.Debug
import androidx.test.ext.junit.runners.AndroidJUnit4
import com.benjaminissa.issareader.ask.EmbeddingMath
import com.benjaminissa.issareader.ask.EmbeddingMode
import com.benjaminissa.issareader.testing.Fixtures
import com.benjaminissa.issareader.testing.ReleaseRun
import kotlinx.coroutines.delay
import kotlinx.coroutines.runBlocking
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import java.io.File

/**
 * The one thing the scripted engine cannot show: that the real search model,
 * run by the real runtime on a real processor, makes the vectors the model's
 * authors' own full-precision build makes.
 *
 * It needs the model's file on the device, and nothing else: no Gemini Nano,
 * so an arm64 emulator will do. Put it there with
 *
 *     scripts/android-push-ask-model.sh <serial>
 *
 * which fetches the pinned file if this machine does not have it, checks its
 * SHA-256, and pushes it to [DEFAULT_DIRECTORY]. That is the device's shared
 * scratch directory rather than this test's own storage, because Gradle
 * removes the test's package, and its storage with it, after every run, and
 * the file is 164 MB. To read it from somewhere else, pass
 * `-Pandroid.testInstrumentationRunnerArguments.ISSA_ASK_SEARCH_MODEL_DIR=<directory>`.
 *
 * Without the file the tests skip; on a release run (`ISSA_RELEASE_RUN=1`)
 * they fail instead, and `scripts/android-release-tests.sh` leaves the suite
 * out, recording it as not run, when the file is not on the device it was
 * given.
 *
 * The texts are eleven sentences and one long passage of *Alice's Adventures
 * in Wonderland*; the vectors beside them (`embedding-reference.json`) are
 * `google/embeddinggemma-2` at full precision, with the same prompts.
 */
@RunWith(AndroidJUnit4::class)
class LiteRtEmbeddingModelDeviceTest {
    private class Text(val id: String, val mode: EmbeddingMode, val text: String)

    private fun texts(): List<Text> {
        Device.installFixtures()
        return Json.parseToJsonElement(Fixtures.ask("embedding-texts.json").readText()).jsonArray.map { element ->
            val entry = element.jsonObject
            Text(
                id = entry.getValue("id").jsonPrimitive.content,
                mode = if (entry.getValue("mode").jsonPrimitive.content == "query") EmbeddingMode.QUERY else EmbeddingMode.DOCUMENT,
                text = entry.getValue("text").jsonPrimitive.content,
            )
        }
    }

    private fun reference(): Map<String, FloatArray> {
        Device.installFixtures()
        return Json.parseToJsonElement(Fixtures.ask("embedding-reference.json").readText()).jsonObject
            .mapValues { (_, vector) -> FloatArray(vector.jsonArray.size) { vector.jsonArray[it].jsonPrimitive.content.toFloat() } }
    }

    /** The model over the pushed file; skips, or on a release run fails, when the file is not there. */
    private fun model(): LiteRtEmbeddingModel {
        val directory = File(Device.argument("ISSA_ASK_SEARCH_MODEL_DIR") ?: DEFAULT_DIRECTORY)
        val model = LiteRtEmbeddingModel(modelDirectory = directory, cacheDirectory = Device.scratch)
        ReleaseRun.require(
            model.isInstalledOnDisk(),
            "The search model's file in $directory (scripts/android-push-ask-model.sh)",
            releaseRun = Device.releaseRun,
        )
        return model
    }

    private fun megabytes(bytes: Long): String = "%.0f MB".format(bytes / 1_048_576.0)

    @Test
    fun theRealModelMakesTheFullPrecisionModelsVectors() = runBlocking<Unit> {
        val model = model()
        assertTrue(LiteRtEmbeddingModel.isSupportedOnThisDevice())
        val texts = texts()
        val reference = reference()

        val nativeBefore = Debug.getNativeHeapAllocatedSize()
        val pssBefore = Debug.getPss()
        val loadStart = System.nanoTime()
        assertTrue("the model loads", model.prewarm())
        val loadMilliseconds = Device.elapsedMilliseconds(loadStart)
        assertTrue(model.isResident)

        val vectors = HashMap<String, FloatArray>()
        val report = StringBuilder()
        for (text in texts) {
            val start = System.nanoTime()
            val vector = model.embed(listOf(text.text), text.mode).single()
            val milliseconds = Device.elapsedMilliseconds(start)
            vectors[text.id] = vector
            val cosine = EmbeddingMath.cosine(vector, reference.getValue(text.id))
            report.append("\n[ask] ${text.id.padEnd(6)} ${text.text.split(' ').size} words  cosine %.4f  $milliseconds ms".format(cosine))
        }
        val nativeLoaded = Debug.getNativeHeapAllocatedSize()
        val pssLoaded = Debug.getPss()
        println(
            "[ask] search model loaded in $loadMilliseconds ms; native heap ${megabytes(nativeBefore)} -> ${megabytes(nativeLoaded)}, " +
                "PSS ${megabytes(pssBefore * 1_024)} -> ${megabytes(pssLoaded * 1_024)}$report",
        )

        for (text in texts) {
            val vector = vectors.getValue(text.id)
            assertEquals(text.id, LiteRtEmbeddingModel.EMBEDDING_DIMENSIONS, vector.size)
            val cosine = EmbeddingMath.cosine(vector, reference.getValue(text.id))
            assertTrue("${text.id}: cosine $cosine against the full-precision model", cosine >= 0.95f)
        }

        // Each question's first passage is the reference's, wherever the
        // reference itself chose by a clear margin.
        val passages = texts.filter { it.mode == EmbeddingMode.DOCUMENT && it.id != "dlong" }.map { it.id }
        for (question in texts.filter { it.mode == EmbeddingMode.QUERY }.map { it.id }) {
            fun ranked(from: Map<String, FloatArray>) =
                passages.map { it to EmbeddingMath.cosine(from.getValue(question), from.getValue(it)) }.sortedByDescending { it.second }
            val mine = ranked(vectors)
            val theirs = ranked(reference)
            val margin = theirs[0].second - theirs[1].second
            println(
                "[ask] $question first ${mine[0].first} (%.4f), reference ${theirs[0].first} by %.4f%s".format(
                    mine[0].second, margin, if (margin < CLEAR_MARGIN) ", too close to hold it to" else "",
                ),
            )
            if (margin >= CLEAR_MARGIN) assertEquals(question, theirs[0].first, mine[0].first)
        }

        // A batch is the same vectors, in the order asked.
        val documents = texts.filter { it.mode == EmbeddingMode.DOCUMENT }
        val batch = model.embed(documents.map { it.text }, EmbeddingMode.DOCUMENT)
        assertEquals(documents.size, batch.size)
        for ((document, vector) in documents.zip(batch)) {
            assertTrue(document.id, EmbeddingMath.cosine(vector, vectors.getValue(document.id)) > 0.9999f)
        }

        model.unload()
        assertFalse(model.isResident)
        // Loads again, from the compiled weights the first load left in the cache.
        val reloadStart = System.nanoTime()
        assertTrue(model.prewarm())
        val reloadMilliseconds = Device.elapsedMilliseconds(reloadStart)
        val nativeReloaded = Debug.getNativeHeapAllocatedSize()
        val pssReloaded = Debug.getPss()
        model.unload()
        // The unload returns at once; the memory goes when the engine has closed.
        val deadline = System.nanoTime() + 5_000_000_000
        while (Debug.getNativeHeapAllocatedSize() > nativeReloaded / 2 && System.nanoTime() < deadline) delay(50)
        val cache = File(Device.scratch, "AskModels/${LiteRtEmbeddingModel.MODEL_ID}").listFiles().orEmpty()
        println(
            "[ask] search model loaded again in $reloadMilliseconds ms; native heap ${megabytes(nativeReloaded)}, PSS ${megabytes(pssReloaded * 1_024)}; " +
                "unloaded, native heap ${megabytes(Debug.getNativeHeapAllocatedSize())}, PSS ${megabytes(Debug.getPss() * 1_024)}; " +
                "the engine's cache holds ${cache.size} file(s), ${megabytes(cache.sumOf { it.length() })}",
        )
        assertTrue("the engine keeps its compiled weights in the cache directory it was given", cache.isNotEmpty())
    }

    /**
     * The engine refuses a text over its window, and the model cuts it from
     * what the refusal says. The scripted engine refuses in a form of its
     * own; this is the real one's wording, on this runtime's Android build.
     */
    @Test
    fun aTextLongerThanTheModelTakesIsCutAndEmbedded() = runBlocking<Unit> {
        val model = model()
        val passage = texts().first { it.id == "dlong" }.text
        val long = List(12) { passage }.joinToString(" ")
        assertTrue(long.split(' ').size > 2_500)

        val start = System.nanoTime()
        val vector = model.embed(listOf(long), EmbeddingMode.DOCUMENT).single()
        println("[ask] ${long.split(' ').size} words cut and embedded in ${Device.elapsedMilliseconds(start)} ms")
        assertEquals(LiteRtEmbeddingModel.EMBEDDING_DIMENSIONS, vector.size)
        // What is kept is the start of it: closer to the passage it opens with than to any other text.
        val opening = model.embed(listOf(passage), EmbeddingMode.DOCUMENT).single()
        val other = model.embed(listOf(texts().first { it.id == "d4" }.text), EmbeddingMode.DOCUMENT).single()
        val toOpening = EmbeddingMath.cosine(vector, opening)
        val toOther = EmbeddingMath.cosine(vector, other)
        println("[ask] cut text against its opening passage %.4f, against another %.4f".format(toOpening, toOther))
        assertTrue("$toOpening against $toOther", toOpening > toOther)
        model.unload()
    }

    private companion object {
        /** Where `scripts/android-push-ask-model.sh` puts the file. */
        const val DEFAULT_DIRECTORY = "/data/local/tmp/issa-ask-models"

        /** A first choice the reference made by less than this is not one to hold another build to. */
        const val CLEAR_MARGIN = 0.02f
    }
}
