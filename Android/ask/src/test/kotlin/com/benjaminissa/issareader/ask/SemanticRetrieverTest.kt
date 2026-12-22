package com.benjaminissa.issareader.ask

import java.nio.file.Files
import java.nio.file.StandardCopyOption
import java.util.Collections
import java.util.concurrent.atomic.AtomicInteger
import kotlin.coroutines.cancellation.CancellationException
import kotlin.math.sqrt
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.awaitCancellation
import kotlinx.coroutines.cancel
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import kotlinx.coroutines.yield
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Test

// The embedders

/**
 * An embedder whose vectors are a function of the text: one dimension per
 * word of a small vocabulary, raised when the text contains it. Enough for a
 * question about a rabbit to land on the paragraphs with a rabbit in them,
 * and the same every run.
 *
 * @param cancelAtCall the call during which the caller is cancelled, as when
 *   the app goes to the background in the middle of a pass.
 */
internal class ScriptedEmbeddingModel(
    override val modelId: String = MODEL_ID,
    @Volatile var cancelAtCall: Int? = null,
) : EmbeddingModel {
    private val callCount = AtomicInteger()
    private val queryCount = AtomicInteger()

    /** Every document text handed over, in order, for a test that counts what was embedded twice. */
    val documents: MutableList<String> = Collections.synchronizedList(ArrayList())

    val calls: Int get() = callCount.get()
    val queries: Int get() = queryCount.get()

    override suspend fun embed(texts: List<String>, mode: EmbeddingMode): List<FloatArray> {
        val call = callCount.incrementAndGet()
        if (mode == EmbeddingMode.QUERY) queryCount.incrementAndGet() else documents.addAll(texts)
        if (call == cancelAtCall) {
            currentCoroutineContext().cancel()
            currentCoroutineContext().ensureActive()
        }
        return texts.map(::vector)
    }

    companion object {
        const val MODEL_ID = "scripted-emb-v1"

        private val vocabulary = listOf(
            "alice", "rabbit", "watch", "waistcoat", "hole", "fall",
            "bottle", "drink", "key", "table", "door", "garden",
            "dinah", "cat", "mouse", "pool",
        )

        val dimensions: Int get() = vocabulary.size

        fun vector(text: String): FloatArray {
            val lower = text.lowercase()
            val values = FloatArray(vocabulary.size) { 0.05f }
            for ((index, word) in vocabulary.withIndex()) if (lower.contains(word)) values[index] += 1.0f
            return EmbeddingMath.l2Normalize(values)
        }
    }
}

/** An embedder that cannot embed anything. */
internal class ThrowingEmbeddingModel : EmbeddingModel {
    class Boom : Exception("boom")

    override val modelId = "throwing-emb-v1"
    val calls = AtomicInteger()

    override suspend fun embed(texts: List<String>, mode: EmbeddingMode): List<FloatArray> {
        calls.incrementAndGet()
        throw Boom()
    }
}

/**
 * An embedder that fails on particular texts, and so on any batch holding one
 * of them, and embeds everything else as [ScriptedEmbeddingModel] does.
 *
 * @param corrupt texts it answers without complaint, with these in place of
 *   their vectors.
 * @param query what it answers a question with, when not the question's own
 *   vector.
 */
internal class FailingOnEmbeddingModel(
    private val failing: Set<String> = emptySet(),
    override val modelId: String = ScriptedEmbeddingModel.MODEL_ID,
    private val corrupt: Map<String, FloatArray> = emptyMap(),
    private val query: FloatArray? = null,
) : EmbeddingModel {
    class Unembeddable : Exception("unembeddable")

    /** Every document call's texts, in order. */
    val batches: MutableList<List<String>> = Collections.synchronizedList(ArrayList())

    /** How many times the control text was asked for. */
    val controls: Int get() = batches.count { it == listOf(SemanticRetriever.Limits.controlText) }

    override suspend fun embed(texts: List<String>, mode: EmbeddingMode): List<FloatArray> {
        if (mode == EmbeddingMode.QUERY) return texts.map { query ?: ScriptedEmbeddingModel.vector(it) }
        batches.add(texts)
        if (texts.any { it in failing }) throw Unembeddable()
        return texts.map { corrupt[it] ?: ScriptedEmbeddingModel.vector(it) }
    }
}

/**
 * An embedder whose every document call is answered by the test: [answer] is
 * handed the texts, after the call is recorded, and returns the vectors or
 * throws. A question is always answered with its own vector.
 */
internal class ProgrammedEmbeddingModel(
    override val modelId: String = ScriptedEmbeddingModel.MODEL_ID,
    private val answer: suspend ProgrammedEmbeddingModel.(texts: List<String>) -> List<FloatArray>,
) : EmbeddingModel {
    /** Every document call's texts, in order, the one being answered included. */
    val batches: MutableList<List<String>> = Collections.synchronizedList(ArrayList())

    /** How many times the control text has been asked for. */
    val controls: Int get() = batches.count { it == listOf(SemanticRetriever.Limits.controlText) }

    /** How many calls so far have had this text in them. */
    fun seen(text: String): Int = batches.count { text in it }

    fun vectors(texts: List<String>): List<FloatArray> = texts.map(ScriptedEmbeddingModel::vector)

    override suspend fun embed(texts: List<String>, mode: EmbeddingMode): List<FloatArray> {
        if (mode == EmbeddingMode.QUERY) return vectors(texts)
        batches.add(texts)
        return answer(texts)
    }
}

/** A model that runs its own tool loop, as a reader's provider does, and keeps the tools it was handed. */
internal class ToolKeepingAnswerModel(override val contextSize: Int = 128_000) : AnswerModel {
    private val base = ScriptedAnswerModel(contextSize = contextSize)
    override val runsItsOwnToolLoop: Boolean = true
    val tools: MutableList<AskTool> = Collections.synchronizedList(ArrayList())

    override suspend fun tokenCount(text: String): Int = base.tokenCount(text)

    override suspend fun prewarm() {}

    override fun answer(instructions: String, prompt: String, tools: List<AskTool>, options: AskGenerationOptions): Flow<String> {
        this.tools.addAll(tools)
        return base.answer(instructions, prompt, tools, options)
    }
}

/** An embedder that embeds a book and then cannot embed a question about it. */
internal class FailingQueries(override val modelId: String = ScriptedEmbeddingModel.MODEL_ID) : EmbeddingModel {
    override suspend fun embed(texts: List<String>, mode: EmbeddingMode): List<FloatArray> {
        if (mode == EmbeddingMode.QUERY) throw ThrowingEmbeddingModel.Boom()
        return texts.map(ScriptedEmbeddingModel::vector)
    }
}

/** The four things a model can hand back that are not a vector, and one that is a vector of the wrong size. */
internal val notVectors: Map<String, FloatArray> = linkedMapOf(
    "zeros" to FloatArray(ScriptedEmbeddingModel.dimensions),
    "a NaN" to ScriptedEmbeddingModel.vector("alice").also { it[2] = Float.NaN },
    "an infinity" to ScriptedEmbeddingModel.vector("alice").also { it[5] = Float.POSITIVE_INFINITY },
    "nothing" to FloatArray(0),
    "another dimension" to EmbeddingMath.l2Normalize(FloatArray(ScriptedEmbeddingModel.dimensions / 2) { 1f }),
)

// The index, read back

/** One `embed_span` row as it is on disk. [vector] is null while the span is pending. */
internal class StoredSpan(
    val id: Long,
    val spineIndex: Int,
    val spanOrdinal: Int,
    val startOrdinal: Int,
    val endOrdinal: Int,
    val startOffset: Int,
    val endOffset: Int,
    val words: Int,
    val dim: Int,
    val vector: ByteArray?,
) {
    fun embedded(vector: FloatArray = FloatArray(0)) =
        EmbeddedSpan(spineIndex, spanOrdinal, startOrdinal, endOrdinal, startOffset, endOffset, vector)
}

/** Every span row of one model, in book order, read straight out of SQLite rather than through the store. */
internal fun storedSpans(
    store: AskIndexStore,
    bookUuid: String = AskFixture.bookUuid,
    modelId: String = ScriptedEmbeddingModel.MODEL_ID,
): List<StoredSpan> {
    val database = AskIndexStore.openDatabase(store.indexUrl(bookUuid))
    try {
        return database.read { db ->
            db.query(
                "SELECT id, spineIndex, spanOrdinal, startOrdinal, endOrdinal, startOffset, endOffset, words, dim, vec " +
                    "FROM embed_span WHERE model = ? ORDER BY spineIndex, spanOrdinal",
                modelId,
            ) { row ->
                StoredSpan(
                    id = row.long("id"), spineIndex = row.int("spineIndex"), spanOrdinal = row.int("spanOrdinal"),
                    startOrdinal = row.int("startOrdinal"), endOrdinal = row.int("endOrdinal"),
                    startOffset = row.int("startOffset"), endOffset = row.int("endOffset"),
                    words = row.int("words"), dim = row.int("dim"), vector = row.blobOrNull("vec"),
                )
            }
        }
    } finally {
        database.close()
    }
}

/** The passages a span points at, in order. */
internal fun passagesOf(span: StoredSpan, store: AskIndexStore, bookUuid: String = AskFixture.bookUuid): List<Passage> =
    AskFixture.storedPassages(span.spineIndex, store.indexUrl(bookUuid))
        .filter { it.ordinal in span.startOrdinal..span.endOrdinal }

/** The text an embedder is handed for a span. */
internal fun textOf(span: StoredSpan, store: AskIndexStore, bookUuid: String = AskFixture.bookUuid): String =
    AskIndexStore.joined(passagesOf(span, store, bookUuid).map { it.text })

/** A boundary past the last chapter: everything has been read. */
internal fun endOfBook(source: BookSource): ReadingBoundary =
    ReadingBoundary(spineIndex = source.epubPackage.spine.size, charOffset = 0)

class SemanticRetrieverTest {
    // The shipped numbers

    @Test
    fun `the tuned numbers are the ones that shipped`() {
        assertEquals(175, SemanticRetriever.Limits.spanMinWords)
        assertEquals(250, SemanticRetriever.Limits.spanMaxWords)
        assertEquals(16, SemanticRetriever.Limits.inlineEmbeddingCap)
        assertEquals(8, SemanticRetriever.Limits.indexingBatchSize)
        assertEquals(120, SemanticRetriever.Limits.ftsCandidatePool)
        assertEquals(60.0, SemanticRetriever.Limits.rrfK, 0.0)
        assertEquals(1, SemanticRetriever.Limits.neighbourRadius)
        assertEquals(12, SemanticRetriever.Limits.neighbourTopK)
        assertEquals(2, SemanticRetriever.Limits.immediateRecencySpans)
        assertEquals("The quick brown fox jumps over the lazy dog.", SemanticRetriever.Limits.controlText)

        assertEquals(
            AskProfile.SemanticOptions(excerptLimit = 10, passageCeiling = null, recencySpans = 2, neighbourRadius = 0),
            AskProfile.SemanticOptions.DEVICE_COMPACT,
        )
        assertEquals(
            AskProfile.SemanticOptions(excerptLimit = 20, passageCeiling = 5_800, recencySpans = 2, neighbourRadius = 1),
            AskProfile.SemanticOptions.DEVICE,
        )
        assertEquals(
            AskProfile.SemanticOptions(excerptLimit = 45, passageCeiling = 20_000, recencySpans = 8, neighbourRadius = 1),
            AskProfile.SemanticOptions.PROVIDER,
        )
        assertEquals(600, BookSearchTool.MINIMUM_SEMANTIC_TOKEN_CAP)
    }

    /** Swift's `deviceSemanticPresetAdaptsToContextWindow`. */
    @Test
    fun `the on-device preset is the compact one at 4K and the wide one above it`() {
        val compact = AskProfile.SemanticOptions.device(contextSize = 4_096)
        assertEquals(10, compact.excerptLimit)
        assertNull(compact.passageCeiling)
        assertEquals(2, compact.recencySpans)
        assertEquals(0, compact.neighbourRadius)
        // A smaller window is no wider.
        assertEquals(compact, AskProfile.SemanticOptions.device(contextSize = 2_048))

        val wide = AskProfile.SemanticOptions.device(contextSize = 8_192)
        assertEquals(AskProfile.SemanticOptions.DEVICE, wide)
        assertEquals(20, wide.excerptLimit)
        assertEquals(5_800, wide.passageCeiling)
        assertEquals(2, wide.recencySpans)
        assertEquals(1, wide.neighbourRadius)
        // One token over the tuned window is already the wide one.
        assertEquals(wide, AskProfile.SemanticOptions.device(contextSize = 4_097))
    }

    // Indexing

    @Test
    fun `a cancelled pass keeps its finished batches, drops the cached spans, and resumes where it stopped`() = runBlocking {
        val (store, source, directory) = AskFixture.preparedStore()
        try {
            val embedder = ScriptedEmbeddingModel(cancelAtCall = 2)
            // Read before anything is embedded, so the store is holding an empty
            // list for this book: the thing a missed invalidation would hand back.
            val boundary = AskFixture.endOf(AskFixture.Spine.chapterII)
            assertTrue(store.embeddedSpans(source.bookUuid, embedder.modelId, boundary).isEmpty())

            val pass = async { store.ensureEmbeddings(source.bookUuid, embedder, batchSize = 4) }
            val stopped = runCatching { pass.await() }.exceptionOrNull()
            assertTrue("the pass should have been cancelled, got $stopped", stopped is CancellationException)

            // The first batch was committed, and the read sees it.
            assertEquals(4, store.embeddedSpans(source.bookUuid, embedder.modelId, boundary).size)
            val midway = store.embeddingProgress(source.bookUuid, embedder.modelId)
            assertTrue(midway.total > 4)
            assertEquals(4, midway.embedded)

            // Resuming embeds only what is left.
            embedder.cancelAtCall = null
            val added = store.ensureEmbeddings(source.bookUuid, embedder, batchSize = 4)
            val finished = store.embeddingProgress(source.bookUuid, embedder.modelId)
            assertEquals(finished.total, finished.embedded)
            assertEquals(finished.total - 4, added)

            // And a pass over a finished book does not reach the model.
            val callsBefore = embedder.calls
            assertEquals(0, store.ensureEmbeddings(source.bookUuid, embedder, batchSize = 4))
            assertEquals(callsBefore, embedder.calls)
        } finally {
            AskFixture.remove(directory)
        }
    }

    @Test
    fun `indexing up to the reader's chapter stops there, and nothing retrieved passes the boundary`() = runBlocking {
        val (store, source, directory) = AskFixture.preparedStore()
        try {
            val embedder = ScriptedEmbeddingModel()
            val spine = AskFixture.Spine.chapterI
            store.ensureEmbeddings(source.bookUuid, embedder, upToSpine = spine, batchSize = 8)

            val upTo = store.embeddingProgress(source.bookUuid, embedder.modelId, upToSpine = spine)
            val whole = store.embeddingProgress(source.bookUuid, embedder.modelId)
            assertTrue(upTo.total > 0)
            assertEquals(upTo.total, upTo.embedded)
            assertEquals(upTo.total, whole.embedded)
            assertTrue(whole.embedded < whole.total)

            val boundary = ReadingBoundary(spineIndex = spine, charOffset = 1_200, pageNumber = 2)
            val ranked = SemanticRetriever(store, source.bookUuid, boundary, embedder).retrieveIfReady(
                sanitisedQuestion = "Alice white rabbit watch waistcoat",
                knownNames = emptyList(),
                bookNames = emptySet(),
                options = AskProfile.SemanticOptions.DEVICE,
                fallbackLimit = 8,
            )
            assertNotNull(ranked)
            assertTrue(ranked!!.isNotEmpty())
            for (item in ranked) {
                val passage = item.passage
                assertTrue(passage.spineIndex <= boundary.spineIndex)
                if (passage.spineIndex == boundary.spineIndex) {
                    assertTrue(passage.start < boundary.charOffset)
                    assertTrue(passage.end <= boundary.charOffset)
                }
            }
            // The reader's own place is among them, cut where they are.
            val last = ranked.last()
            assertEquals(boundary.spineIndex, last.passage.spineIndex)
            assertEquals(boundary.charOffset, last.passage.end)
            assertTrue(last.retrieved.isTruncated)
        } finally {
            AskFixture.remove(directory)
        }
    }

    // Selection

    /** A span whose cosine against [query] is [score]. One passage per span unless [passages] says otherwise. */
    private fun span(spine: Int, ordinal: Int, score: Float, passages: Int = 1) = EmbeddedSpan(
        spineIndex = spine, spanOrdinal = ordinal,
        startOrdinal = ordinal * passages, endOrdinal = ordinal * passages + passages - 1,
        startOffset = ordinal * 100, endOffset = (ordinal + 1) * 100,
        vector = floatArrayOf(score, sqrt(1f - score * score)),
    )

    private val query = floatArrayOf(1f, 0f)

    private fun priorities(selected: List<SemanticRetriever.Selected>): List<Pair<Pair<Int, Int>, Int>> =
        selected.map { (it.span.spineIndex to it.span.spanOrdinal) to it.priority }

    /**
     * `PassageRanker.best` breaks a tie in priority by book order, where the
     * reader's own chapter comes last. So its last spans must hold priority 1,
     * strictly ahead of the secondary hits (2, 4, …) and the neighbours
     * (3, 5, …), or a small window trims away the paragraph on screen.
     */
    @Test
    fun `the spans just read survive trimming to a small window`() {
        val target = EmbeddingMath.l2Normalize(floatArrayOf(1f, 0f, 0f, 0f))
        val weak = EmbeddingMath.l2Normalize(floatArrayOf(0f, 1f, 0f, 0f))
        val spans = ArrayList<EmbeddedSpan>()
        // Six spans of an earlier chapter that all match the question.
        for (i in 0 until 6) spans.add(EmbeddedSpan(1, i, i, i, i * 100, (i + 1) * 100, target))
        // Two of the reader's chapter that do not.
        for (i in 0 until 2) spans.add(EmbeddedSpan(5, i, i, i, i * 100, (i + 1) * 100, weak))
        val boundary = ReadingBoundary(spineIndex = 5, charOffset = 200, pageNumber = 1)
        val selected = SemanticRetriever.selectSpans(
            queryVector = target, admittedSpans = spans, ftsHits = emptyList(), boundary = boundary,
            limit = 6, recencySpans = 3,
        )
        val ranked = selected.map { item ->
            PassageRanker.Ranked(
                RetrievedPassage(
                    Passage(
                        spineIndex = item.span.spineIndex, ordinal = item.span.spanOrdinal,
                        start = item.span.startOffset, end = item.span.endOffset, words = 100, text = "x",
                    ),
                    bm25 = 0.0, isTruncated = false,
                ),
                item.priority,
            )
        }
        // Only the best three are kept, as a 4K window would.
        val kept = PassageRanker.best(ranked, 3)
        assertEquals(listOf(0, 1), kept.filter { it.passage.spineIndex == 5 }.map { it.passage.ordinal })
    }

    @Test
    fun `the top hit is first, each later hit two behind the last, and neighbours sit just behind their hit`() {
        // Ten spans of one chapter. By score: 5, then 2, then 8, then the rest
        // from 9 down to 0.
        val scores = mapOf(5 to 0.9f, 2 to 0.8f, 8 to 0.7f, 9 to 0.16f, 7 to 0.15f, 6 to 0.14f, 4 to 0.13f, 3 to 0.12f, 1 to 0.11f, 0 to 0.10f)
        val spans = (0 until 10).map { span(1, it, scores.getValue(it)) }
        val boundary = ReadingBoundary(spineIndex = 9, charOffset = 0)

        val selected = SemanticRetriever.selectSpans(query, spans, emptyList(), boundary, limit = 20, recencySpans = 0)
        // Book order, whatever the ranking. 5 is the top hit (0) and its
        // neighbours 4 and 6 are at 3; 2 is second (2) with 1 and 3 behind it
        // (3); 8 is third (4) with 7 and 9 (5). 0 comes in last of all, as the
        // neighbour of 1 — the ninth in the ranking, so 2 × 8 + 1.
        assertEquals(
            listOf(17, 3, 2, 3, 3, 0, 3, 5, 4, 5).mapIndexed { ordinal, priority -> (1 to ordinal) to priority },
            priorities(selected),
        )
        assertSame(spans[9], selected.last().span)

        // Only the first of the ranking is given neighbours.
        val narrow = SemanticRetriever.selectSpans(
            query, spans, emptyList(), boundary, limit = 20, neighbourTopK = 1, recencySpans = 0,
        )
        assertEquals(
            listOf(18, 16, 2, 14, 3, 0, 3, 8, 4, 6).mapIndexed { ordinal, priority -> (1 to ordinal) to priority },
            priorities(narrow),
        )

        // And none at all without a radius: the ranking, two apart.
        val alone = SemanticRetriever.selectSpans(
            query, spans, emptyList(), boundary, limit = 4, neighbourRadius = 0, recencySpans = 0,
        )
        assertEquals(listOf((1 to 2) to 2, (1 to 5) to 0, (1 to 8) to 4, (1 to 9) to 6), priorities(alone))
    }

    @Test
    fun `neighbours are taken only while there is room under the limit`() {
        val scores = mapOf(5 to 0.9f, 2 to 0.8f, 8 to 0.7f)
        val spans = (0 until 10).map { span(1, it, scores[it] ?: 0.1f) }
        val boundary = ReadingBoundary(spineIndex = 9, charOffset = 0)

        val three = SemanticRetriever.selectSpans(query, spans, emptyList(), boundary, limit = 3, recencySpans = 0)
        assertEquals(listOf((1 to 4) to 3, (1 to 5) to 0, (1 to 6) to 3), priorities(three))

        // Room for one neighbour, and it is the one before.
        val two = SemanticRetriever.selectSpans(query, spans, emptyList(), boundary, limit = 2, recencySpans = 0)
        assertEquals(listOf((1 to 4) to 3, (1 to 5) to 0), priorities(two))

        // A neighbour is a span of the same chapter, next in number: the last
        // span of one chapter does not bring the first of the next, which is
        // here on its own merits (2), and a gap in the numbering is not bridged.
        val edge = listOf(span(1, 0, 0.2f), span(1, 1, 0.9f), span(2, 0, 0.3f), span(2, 2, 0.1f))
        val across = SemanticRetriever.selectSpans(query, edge, emptyList(), boundary, limit = 3, recencySpans = 0)
        assertEquals(listOf((1 to 0) to 3, (1 to 1) to 0, (2 to 0) to 2), priorities(across))

        assertTrue(SemanticRetriever.selectSpans(query, spans, emptyList(), boundary, limit = 0).isEmpty())
        assertTrue(SemanticRetriever.selectSpans(query, emptyList(), emptyList(), boundary, limit = 5).isEmpty())
    }

    @Test
    fun `the reader's chapter gives its last spans, the last two of them ahead of everything but the top hit`() {
        // An earlier chapter that matches, and the reader's own that does not.
        val spans = listOf(span(1, 0, 0.9f), span(1, 1, 0.8f), span(1, 2, 0.7f), span(1, 3, 0.6f)) +
            (0 until 5).map { span(5, it, 0.1f - it * 0.01f) }
        val boundary = ReadingBoundary(spineIndex = 5, charOffset = 500)

        val selected = SemanticRetriever.selectSpans(
            query, spans, emptyList(), boundary, limit = 2, neighbourRadius = 0, recencySpans = 4,
        )
        // The last four spans of chapter 5 are 1 to 4: the last two at 1, the
        // two before them behind everything, the older of those two last of
        // all, so it is the first a full prompt drops. Span 0 of the chapter
        // is not sent.
        assertEquals(
            listOf((1 to 0) to 0, (1 to 1) to 2, (5 to 1) to 10_001, (5 to 2) to 10_000, (5 to 3) to 1, (5 to 4) to 1),
            priorities(selected),
        )

        // A recency span the ranking had already chosen keeps the better of its
        // two priorities, and is not sent twice.
        val own = listOf(span(5, 0, 0.8f), span(5, 1, 0.7f), span(5, 2, 0.5f), span(5, 3, 0.6f), span(5, 4, 0.9f))
        val all = SemanticRetriever.selectSpans(
            query, own, emptyList(), boundary, limit = 5, neighbourRadius = 0, recencySpans = 4,
        )
        // 4 is the top hit and stays 0; 3 was fourth (6) and is raised to 1; 1
        // and 2 were already chosen at 4 and 8, and keep those.
        assertEquals(listOf(2, 4, 8, 1, 0).mapIndexed { ordinal, priority -> (5 to ordinal) to priority }, priorities(all))

        val tight = SemanticRetriever.selectSpans(
            query, own, emptyList(), boundary, limit = 3, neighbourRadius = 0, recencySpans = 4,
        )
        // With room for three, 2 was never chosen, and comes in at the back.
        assertEquals(listOf(2, 4, 10_000, 1, 0).mapIndexed { ordinal, priority -> (5 to ordinal) to priority }, priorities(tight))

        // Without recency, nothing of the reader's chapter is added.
        val none = SemanticRetriever.selectSpans(
            query, spans, emptyList(), boundary, limit = 2, neighbourRadius = 0, recencySpans = 0,
        )
        assertEquals(listOf((1 to 0) to 0, (1 to 1) to 2), priorities(none))
    }

    @Test
    fun `the keyword search's rank is fused with the vectors' by reciprocal rank`() {
        // Three spans of three passages each; by vector, 0 then 1 then 2.
        val spans = listOf(span(1, 0, 0.9f, passages = 3), span(1, 1, 0.8f, passages = 3), span(1, 2, 0.7f, passages = 3))
        val boundary = ReadingBoundary(spineIndex = 9, charOffset = 0)
        fun hit(spine: Int, ordinal: Int) = RetrievedPassage(
            Passage(spineIndex = spine, ordinal = ordinal, start = 0, end = 1, words = 1, text = "x"),
            bm25 = -1.0, isTruncated = false,
        )
        // Best first: a passage no admitted span holds, which takes no rank;
        // two passages of span 2, which is ranked once, by the better; then
        // the last passage of span 1.
        val hits = listOf(hit(4, 0), hit(1, 7), hit(1, 6), hit(1, 5))

        val fused = SemanticRetriever.selectSpans(
            query, spans, hits, boundary, limit = 3, neighbourRadius = 0, recencySpans = 0,
        )
        // 1/63 + 1/61 for span 2, 1/62 + 1/62 for span 1, 1/61 alone for span 0.
        assertEquals(listOf((1 to 0) to 4, (1 to 1) to 2, (1 to 2) to 0), priorities(fused))

        // Hits that land in no span leave the vectors' own order.
        val dense = SemanticRetriever.selectSpans(
            query, spans, listOf(hit(4, 0), hit(1, 40)), boundary, limit = 3, neighbourRadius = 0, recencySpans = 0,
        )
        assertEquals(listOf((1 to 0) to 0, (1 to 1) to 2, (1 to 2) to 4), priorities(dense))
    }

    // The engine, with spans

    @Test
    fun `the kinship fast path and the recap are as they were, and neither reaches the embedder`() = runBlocking {
        // The book states the answer, so it answers — and no question is embedded.
        val (kinStore, kinSource, kinBoundary, kinDirectory) = AskFixture.syntheticStore(
            listOf(listOf("Ryn waited at the bridge for her brother, Dask, who carried the lantern.")),
        )
        try {
            val embedder = ScriptedEmbeddingModel()
            kinStore.ensureEmbeddings(kinSource.bookUuid, embedder)
            val callsAfterIndexing = embedder.calls
            assertTrue(callsAfterIndexing > 0)

            val engine = AskEngine.forQuestion(
                ScriptedAnswerModel(), kinStore, kinSource.bookUuid, kinBoundary,
                profile = AskProfile.DEVICE.withSemantic(AskProfile.SemanticOptions.DEVICE), embedder = embedder,
            )
            val (events, failure) = drain(engine.ask("Who is Ryn's brother?", kinSource, kinBoundary))
            assertNull(failure)
            assertEquals(AskAnswer.Origin.BOOK, answer(events)!!.origin)
            assertEquals(callsAfterIndexing, embedder.calls)
        } finally {
            AskFixture.remove(kinDirectory)
        }

        // "What has happened so far?" is the last passages read, in order.
        val (store, source, directory) = AskFixture.preparedStore()
        try {
            val embedder = ScriptedEmbeddingModel()
            val boundary = AskFixture.endOf(AskFixture.Spine.chapterI)
            store.ensureEmbeddings(source.bookUuid, embedder, upToSpine = boundary.spineIndex)
            val queriesBefore = embedder.queries

            val model = ScriptedAnswerModel()
            val engine = AskEngine.forQuestion(
                model, store, source.bookUuid, boundary,
                profile = AskProfile.DEVICE.withSemantic(AskProfile.SemanticOptions.DEVICE), embedder = embedder,
            )
            val (events, failure) = drain(engine.ask("What has happened so far?", source, boundary))
            assertNull(failure)
            assertNotNull(answer(events))
            assertEquals(1, model.received.size)
            assertEquals(queriesBefore, embedder.queries)
        } finally {
            AskFixture.remove(directory)
        }
    }

    /** Swift's `recapQuestionsRespectSemanticBudget`. */
    @Test
    fun `a recap that names someone is answered from spans, and one that names nothing is not embedded`() = runBlocking {
        val (store, source, directory) = AskFixture.preparedStore()
        try {
            val embedder = ScriptedEmbeddingModel()
            val lateSpine = source.epubPackage.spine.size - 1
            val boundary = ReadingBoundary(spineIndex = lateSpine, charOffset = 500, pageNumber = 1)
            store.ensureEmbeddings(source.bookUuid, embedder, upToSpine = lateSpine)

            val tight = AskProfile.SemanticOptions(excerptLimit = 4, passageCeiling = 1_200, recencySpans = 2, neighbourRadius = 0)
            val profile = AskProfile.provider(
                ProviderKind.OPENAI, shape = AskProfile.ContextShape.EVERYTHING_READ, ceiling = 128_000,
                usesSearchTool = true, reasoning = AskGenerationOptions.Reasoning.MODERATE,
            ).withSemantic(tight)
            suspend fun ask(question: String): ScriptedAnswerModel.Received {
                val model = ScriptedAnswerModel(contextSize = 128_000)
                val engine = AskEngine.forQuestion(
                    model, store, source.bookUuid, boundary, profile = profile,
                    epubPackage = source.epubPackage, embedder = embedder,
                )
                val (events, failure) = drain(engine.ask(question, source, boundary))
                assertNull(failure)
                assertNotNull(answer(events))
                return model.received.first()
            }

            // Named: the question is embedded, and the prompt is the spans —
            // a 1,200-token ceiling of them, far short of the book.
            val queriesBeforeTargeted = embedder.queries
            val targeted = ask("What has happened to Alice so far?")
            assertEquals(queriesBeforeTargeted + 1, embedder.queries)
            assertTrue("${targeted.prompt.length} characters", targeted.prompt.length < 12_000)
            assertNull("a passages prompt carries no cache mark", targeted.options.cacheablePrefix)

            // Not named: the profile underneath, everything read, and nothing embedded.
            val queriesBeforeGeneric = embedder.queries
            val generic = ask("What has happened so far?")
            assertEquals(queriesBeforeGeneric, embedder.queries)
            assertNotNull(generic.options.cacheablePrefix)
            assertTrue(generic.prompt.length > targeted.prompt.length)
        } finally {
            AskFixture.remove(directory)
        }
    }

    @Test
    fun `a named recap on a book too far behind is the recap it always was`() = runBlocking {
        val (store, source, directory) = AskFixture.preparedStore()
        try {
            // Nothing embedded, and more than the inline cap to catch up.
            val embedder = ScriptedEmbeddingModel()
            val lateSpine = source.epubPackage.spine.size - 1
            val boundary = ReadingBoundary(spineIndex = lateSpine, charOffset = 500, pageNumber = 1)
            val retriever = AskRetriever(store, source.bookUuid, boundary)
            val question = "What has happened to Alice so far?"
            val plain = retriever.retrieve(question)
            val layered = retriever.retrieveWithSemantic(
                question,
                semanticRetriever = SemanticRetriever(store, source.bookUuid, boundary, embedder),
                semanticOptions = AskProfile.SemanticOptions.PROVIDER,
            )
            assertFalse(layered.usedSemantic)
            assertEquals(plain, layered.retrieval)
            assertEquals(0, embedder.calls)

            // And an embedder that throws costs the recap nothing either.
            val throwing = ThrowingEmbeddingModel()
            store.ensureEmbeddings(source.bookUuid, embedder, upToSpine = lateSpine)
            val afterFailure = retriever.retrieveWithSemantic(
                question,
                semanticRetriever = SemanticRetriever(store, source.bookUuid, boundary, FailingQueries(embedder.modelId)),
                semanticOptions = AskProfile.SemanticOptions.PROVIDER,
            )
            assertFalse(afterFailure.usedSemantic)
            assertEquals(plain, afterFailure.retrieval)
            assertEquals(0, throwing.calls.get())
        } finally {
            AskFixture.remove(directory)
        }
    }

    /** Swift's `genericRecapsAreNotSearches`, with its questions one for one. */
    @Test
    fun `a recap asked in ordinary words is the story in order, and one that names someone or something is a search`() = runBlocking {
        val (store, source, directory) = AskFixture.preparedStore()
        try {
            val embedder = ScriptedEmbeddingModel()
            val lateSpine = source.epubPackage.spine.size - 1
            val boundary = ReadingBoundary(spineIndex = lateSpine, charOffset = 500, pageNumber = 1)
            store.ensureEmbeddings(source.bookUuid, embedder, upToSpine = lateSpine)
            val retriever = AskRetriever(store, source.bookUuid, boundary)

            val questions = listOf(
                "What has happened so far?" to false,
                "Recap the last chapter" to false,
                "Summarize everything so far" to false,
                "What has happened up to now?" to false,
                "Summarise what I've read" to false,
                "Summarise what I\u2019ve read" to false,
                "Can I get a quick recap of the last few pages?" to false,
                "Give me a short summary of the story so far" to false,
                "What has happened to Alice so far?" to true,
                "Recap what the Queen has done" to true,
                "Remind me what happened at the trial" to true,
            )
            for ((question, isSearch) in questions) {
                val queriesBefore = embedder.queries
                val layered = retriever.retrieveWithSemantic(
                    question,
                    semanticRetriever = SemanticRetriever(store, source.bookUuid, boundary, embedder),
                    semanticOptions = AskProfile.SemanticOptions.PROVIDER,
                )
                assertEquals(question, isSearch, layered.usedSemantic)
                assertEquals(question, queriesBefore + if (isSearch) 1 else 0, embedder.queries)
                if (!isSearch) {
                    // Exactly the recap a reader without the search model gets.
                    val plain = retriever.retrieve(question)
                    assertTrue(question, plain is AskRetriever.Retrieval.Found && plain.kind == QuestionKind.Recap)
                    assertEquals(question, plain, layered.retrieval)
                }
            }
        } finally {
            AskFixture.remove(directory)
        }
    }

    /** Swift's `bookSearchToolUsesSemanticWhenReady`. */
    @Test
    fun `the search tool finds by meaning once the book is embedded, and by keyword under a tight cap`() = runBlocking {
        val (store, source, directory) = AskFixture.preparedStore()
        try {
            val boundary = AskFixture.endOf(AskFixture.Spine.chapterI)
            val embedder = ScriptedEmbeddingModel()
            store.ensureEmbeddings(source.bookUuid, embedder, upToSpine = boundary.spineIndex)

            val tool = BookSearchTool(
                store, source.bookUuid, boundary, callLimit = 4, passageLimit = 4, tokenCap = 1_500,
                embedder = embedder, semanticOptions = AskProfile.SemanticOptions.PROVIDER,
            )
            tool.beginGeneration(numberingFrom = 1)
            val queriesBefore = embedder.queries
            val result = tool.call("rabbit watch waistcoat")
            assertTrue(result.isNotEmpty())
            assertFalse(result == BookSearchTool.NO_MATCHES)
            assertEquals(queriesBefore + 1, embedder.queries)
            // What it showed is behind the reader, and numbered from where it was told to.
            val shown = tool.passagesShown()
            assertEquals((1..shown.size).toList(), shown.keys.sorted())
            assertTrue(shown.values.all { it.spineIndex <= boundary.spineIndex })

            // Under the on-device 300-token cap a span would be cut
            // mid-paragraph: the keyword search's short passages come back,
            // and the question is not embedded.
            val tightTool = BookSearchTool(
                store, source.bookUuid, boundary, callLimit = 2, passageLimit = 2,
                tokenCap = BookSearchTool.DEFAULT_TOKEN_CAP,
                embedder = embedder, semanticOptions = AskProfile.SemanticOptions.PROVIDER,
            )
            tightTool.beginGeneration(numberingFrom = 1)
            val queriesBeforeTight = embedder.queries
            assertTrue(tightTool.call("rabbit watch waistcoat").isNotEmpty())
            assertEquals(queriesBeforeTight, embedder.queries)

            // No options, or no embedder, is the keyword search too, cap or no cap.
            for (plain in listOf(
                BookSearchTool(store, source.bookUuid, boundary, callLimit = 4, passageLimit = 4, tokenCap = 1_500, embedder = embedder),
                BookSearchTool(
                    store, source.bookUuid, boundary, callLimit = 4, passageLimit = 4, tokenCap = 1_500,
                    semanticOptions = AskProfile.SemanticOptions.PROVIDER,
                ),
            )) {
                plain.beginGeneration(numberingFrom = 1)
                val before = embedder.queries
                assertTrue(plain.call("rabbit watch waistcoat").isNotEmpty())
                assertEquals(before, embedder.queries)
            }
        } finally {
            AskFixture.remove(directory)
        }
    }

    @Test
    fun `a provider's engine hands its search the embedder`() = runBlocking {
        val (store, source, directory) = AskFixture.preparedStore()
        try {
            val boundary = AskFixture.endOf(AskFixture.Spine.chapterI)
            val embedder = ScriptedEmbeddingModel()
            store.ensureEmbeddings(source.bookUuid, embedder, upToSpine = boundary.spineIndex)
            val model = ToolKeepingAnswerModel()
            val engine = AskEngine.forQuestion(
                model, store, source.bookUuid, boundary,
                profile = AskProfile.provider(ProviderKind.OPENAI).withSemantic(AskProfile.SemanticOptions.PROVIDER),
                epubPackage = source.epubPackage, embedder = embedder,
            )
            val (events, failure) = drain(engine.ask("What did Alice follow?", source, boundary))
            assertNull(failure)
            assertNotNull(answer(events))
            val search = model.tools.single()
            search.beginGeneration(numberingFrom = 1)
            val queriesBefore = embedder.queries
            search.call("rabbit watch waistcoat")
            assertEquals("the engine's own search embeds its query", queriesBefore + 1, embedder.queries)
        } finally {
            AskFixture.remove(directory)
        }
    }

    @Test
    fun `a book too far behind is asked the way its profile always asked`() = runBlocking {
        val (store, source, directory) = AskFixture.preparedStore()
        try {
            val lateSpine = source.epubPackage.spine.size - 1
            val status = store.embeddingProgress(
                source.bookUuid, ScriptedEmbeddingModel.MODEL_ID, upToSpine = lateSpine, ensureSpans = true,
            )
            assertTrue(status.total > SemanticRetriever.Limits.inlineEmbeddingCap)
            assertEquals(0, status.embedded)

            val embedder = ScriptedEmbeddingModel()
            val model = ScriptedAnswerModel(contextSize = 128_000)
            val boundary = ReadingBoundary(spineIndex = lateSpine, charOffset = 500, pageNumber = 1)
            // A provider's profile with the spans laid over it. With more than
            // sixteen spans still to embed, it must be the profile underneath
            // that asks: everything read, under the provider's instructions.
            val base = AskProfile.provider(
                ProviderKind.OPENAI, shape = AskProfile.ContextShape.EVERYTHING_READ, ceiling = 128_000,
                usesSearchTool = true, reasoning = AskGenerationOptions.Reasoning.MODERATE,
            )
            val engine = AskEngine.forQuestion(
                model, store, source.bookUuid, boundary,
                profile = base.withSemantic(AskProfile.SemanticOptions.PROVIDER),
                epubPackage = source.epubPackage, embedder = embedder,
            )
            val (events, failure) = drain(engine.ask("What did Alice follow?", source, boundary))
            assertNull(failure)
            assertNotNull(answer(events))
            assertEquals(0, embedder.calls)
            val received = model.received.first()
            assertEquals(AskPromptBuilder.openAiInstructions, received.instructions)
            // Everything read is cached by its prefix; passages are not.
            assertNotNull(received.options.cacheablePrefix)
        } finally {
            AskFixture.remove(directory)
        }
    }

    @Test
    fun `a book a few spans behind is caught up inline and asked with its spans`() = runBlocking {
        val (store, source, directory) = AskFixture.preparedStore()
        try {
            val embedder = ScriptedEmbeddingModel()
            val spine = AskFixture.Spine.chapterI
            val status = store.embeddingProgress(source.bookUuid, embedder.modelId, upToSpine = spine, ensureSpans = true)
            assertTrue(status.total > 0 && status.total <= SemanticRetriever.Limits.inlineEmbeddingCap)

            val model = ScriptedAnswerModel()
            val boundary = ReadingBoundary(spineIndex = spine, charOffset = 2_500, pageNumber = 3)
            val engine = AskEngine.forQuestion(
                model, store, source.bookUuid, boundary,
                profile = AskProfile.DEVICE.withSemantic(AskProfile.SemanticOptions.DEVICE), embedder = embedder,
            )
            val (events, failure) = drain(engine.ask("What did Alice follow down the hole?", source, boundary))
            assertNull(failure)
            assertNotNull(answer(events))
            assertEquals(1, embedder.queries)
            // The spans it needed are embedded now, and no others.
            val after = store.embeddingProgress(source.bookUuid, embedder.modelId, upToSpine = spine)
            assertEquals(after.total, after.embedded)
            assertEquals(after.total, store.embeddingProgress(source.bookUuid, embedder.modelId).embedded)
            // The device's instructions, as they are without spans.
            val instructions = model.received.first().instructions
            assertEquals(AskProfile.DEVICE.instructions, instructions)
            assertFalse(instructions.contains("Treat relative time words"))
        } finally {
            AskFixture.remove(directory)
        }
    }

    @Test
    fun `everything read is not sent when the spans are`() = runBlocking {
        val (store, source, directory) = AskFixture.preparedStore()
        try {
            val embedder = ScriptedEmbeddingModel()
            // The whole book read, so that everything read is far more than
            // forty-five spans of it.
            val boundary = AskFixture.endOf(source.epubPackage.spine.size - 1)
            store.ensureEmbeddings(source.bookUuid, embedder, upToSpine = boundary.spineIndex)

            val base = AskProfile.provider(
                ProviderKind.ANTHROPIC, shape = AskProfile.ContextShape.EVERYTHING_READ, ceiling = 128_000,
            )
            suspend fun prompt(profile: AskProfile, with: EmbeddingModel?): ScriptedAnswerModel.Received {
                val model = ScriptedAnswerModel(contextSize = 128_000)
                val engine = AskEngine.forQuestion(
                    model, store, source.bookUuid, boundary, profile = profile,
                    epubPackage = source.epubPackage, embedder = with,
                )
                val (events, failure) = drain(engine.ask("What did Alice follow?", source, boundary))
                assertNull(failure)
                assertNotNull(answer(events))
                return model.received.single()
            }
            val spans = prompt(base.withSemantic(AskProfile.SemanticOptions.PROVIDER), embedder)
            val everything = prompt(base, null)
            // The same instructions either way; the spans' prompt is the
            // shorter, and is a passages prompt, which carries no cache mark.
            assertEquals(everything.instructions, spans.instructions)
            assertNotNull(everything.options.cacheablePrefix)
            assertNull(spans.options.cacheablePrefix)
            assertTrue(spans.prompt.length < everything.prompt.length)

            // The options without an embedder, and an embedder without the
            // options, are both the profile as it was.
            assertEquals(everything.prompt, prompt(base.withSemantic(AskProfile.SemanticOptions.PROVIDER), null).prompt)
            val queriesBefore = embedder.queries
            assertEquals(everything.prompt, prompt(base, embedder).prompt)
            assertEquals(queriesBefore, embedder.queries)
        } finally {
            AskFixture.remove(directory)
        }
    }

    @Test
    fun `the unmet-word guard and the answer's vetting hold with spans`() = runBlocking {
        val (store, source, directory) = AskFixture.preparedStore()
        try {
            val embedder = ScriptedEmbeddingModel()
            val boundary = AskFixture.endOf(AskFixture.Spine.chapterI)
            store.ensureEmbeddings(source.bookUuid, embedder, upToSpine = boundary.spineIndex)
            val profile = AskProfile.DEVICE.withSemantic(AskProfile.SemanticOptions.DEVICE)

            // A question naming somebody not yet met is refused before anything
            // is embedded or generated.
            val model = ScriptedAnswerModel()
            val queriesBefore = embedder.queries
            val engine = AskEngine.forQuestion(model, store, source.bookUuid, boundary, profile = profile, embedder = embedder)
            val refused = answer(drain(engine.ask("Who is the Cheshire Cat?", source, boundary)).events)
            assertTrue(refused!!.notYetRevealed)
            assertTrue(model.received.isEmpty())
            assertEquals(queriesBefore, embedder.queries)

            // And a model that names one in its answer is still caught.
            val leaky = ScriptedAnswerModel(
                turns = listOf(ScriptedAnswerModel.Turn.answer("Alice meets the Cheshire Cat later.\nSources: 1")),
            )
            val leakyEngine = AskEngine.forQuestion(leaky, store, source.bookUuid, boundary, profile = profile, embedder = embedder)
            val vetted = answer(drain(leakyEngine.ask("What did Alice follow?", source, boundary)).events)
            // Asked once more ([AskAgainTest]) with the excerpts it had, so
            // the question is embedded once however often the model is asked.
            assertEquals(2, leaky.received.size)
            assertEquals(queriesBefore + 1, embedder.queries)
            assertTrue(vetted!!.notYetRevealed)
            assertTrue(vetted.sources.isEmpty())

            // What the model was shown stops where the reader is: nothing of
            // Chapter II, whose first words these are.
            assertFalse(leaky.received.first().prompt.contains("Curiouser"))
        } finally {
            AskFixture.remove(directory)
        }
    }

    @Test
    fun `an embedder that fails costs the reader nothing but the spans`() = runBlocking {
        val (store, source, directory) = AskFixture.preparedStore()
        try {
            val boundary = AskFixture.endOf(AskFixture.Spine.chapterI)
            val profile = AskProfile.DEVICE.withSemantic(AskProfile.SemanticOptions.DEVICE)
            suspend fun prompt(embedder: EmbeddingModel?): String {
                val model = ScriptedAnswerModel()
                val engine = AskEngine.forQuestion(model, store, source.bookUuid, boundary, profile = profile, embedder = embedder)
                val (events, failure) = drain(engine.ask("What did Alice follow?", source, boundary))
                assertNull(failure)
                assertNotNull(answer(events))
                return model.received.single().prompt
            }
            // The prompt is the one a reader without an embedder gets.
            val plain = prompt(null)
            val throwing = ThrowingEmbeddingModel()
            assertEquals(plain, prompt(throwing))
            assertTrue(throwing.calls.get() > 0)

            // A model that is not installed says so once, and is not asked again.
            val missing = ProgrammedEmbeddingModel(modelId = "missing-emb-v1") { throw EmbeddingFault.Unavailable() }
            assertEquals(plain, prompt(missing))
            assertEquals(1, missing.batches.size)

            // An embedder that gives up on its own clock throws a cancellation
            // nobody asked for. That is its failure, not the reader's Cancel.
            val timingOut = object : EmbeddingModel {
                override val modelId = "timing-out-emb-v1"
                override suspend fun embed(texts: List<String>, mode: EmbeddingMode): List<FloatArray> =
                    withTimeout(1) { awaitCancellation() }
            }
            assertEquals(plain, prompt(timingOut))
        } finally {
            AskFixture.remove(directory)
        }
    }

    @Test
    fun `a question cancelled while its words are embedded is cancelled, not answered another way`() = runBlocking {
        val (store, source, directory) = AskFixture.preparedStore()
        try {
            val boundary = AskFixture.endOf(AskFixture.Spine.chapterI)
            store.ensureEmbeddings(source.bookUuid, ScriptedEmbeddingModel(), upToSpine = boundary.spineIndex)

            // Its first call is the question's own vector.
            val embedder = ScriptedEmbeddingModel(cancelAtCall = 1)
            val model = ScriptedAnswerModel()
            val engine = AskEngine.forQuestion(
                model, store, source.bookUuid, boundary,
                profile = AskProfile.DEVICE.withSemantic(AskProfile.SemanticOptions.DEVICE), embedder = embedder,
            )
            val collected = Collected()
            val asking = async { drain(engine.ask("What did Alice follow?", source, boundary), collected) }
            runCatching { asking.await() }
            assertEquals(1, embedder.calls)
            assertTrue(model.received.isEmpty())
            assertNull(answer(collected.events))
        } finally {
            AskFixture.remove(directory)
        }
    }

    @Test
    fun `a question whose vector is not one is answered from the keyword search`() = runBlocking {
        val (store, source, directory) = AskFixture.preparedStore()
        try {
            val boundary = AskFixture.endOf(AskFixture.Spine.chapterI)
            store.ensureEmbeddings(source.bookUuid, ScriptedEmbeddingModel(), upToSpine = boundary.spineIndex)
            val profile = AskProfile.DEVICE.withSemantic(AskProfile.SemanticOptions.DEVICE)
            val question = "What did Alice follow?"

            suspend fun spans(embedder: EmbeddingModel) = SemanticRetriever(store, source.bookUuid, boundary, embedder).retrieveIfReady(
                sanitisedQuestion = question, knownNames = emptyList(), bookNames = emptySet(),
                options = AskProfile.SemanticOptions.DEVICE, fallbackLimit = 8,
            )
            suspend fun prompt(embedder: EmbeddingModel?): String {
                val model = ScriptedAnswerModel()
                val engine = AskEngine.forQuestion(model, store, source.bookUuid, boundary, profile = profile, embedder = embedder)
                val (events, failure) = drain(engine.ask(question, source, boundary))
                assertNull(failure)
                assertNotNull(answer(events))
                return model.received.single().prompt
            }

            // A good vector gives spans, and a prompt made of them.
            val plain = prompt(null)
            assertNotNull(spans(FailingOnEmbeddingModel()))
            assertFalse(plain == prompt(FailingOnEmbeddingModel()))

            // Zeros, a NaN, an infinity, nothing, and a vector of half the
            // spans' dimension: each is no ranking at all, and the reader gets
            // the prompt they would have had without an embedder.
            for ((kind, bad) in notVectors) {
                val embedder = FailingOnEmbeddingModel(query = bad)
                assertNull(kind, spans(embedder))
                assertEquals(kind, plain, prompt(embedder))
            }
        } finally {
            AskFixture.remove(directory)
        }
    }

    // Who is X?

    @Test
    fun `an introduction no span covers joins the spans at the top, in reading order`() {
        fun ranked(spine: Int, ordinal: Int, start: Int, end: Int, priority: Int) = PassageRanker.Ranked(
            RetrievedPassage(
                Passage(spineIndex = spine, ordinal = ordinal, start = start, end = end, words = 10, text = "$spine:$start"),
                bm25 = 0.0, isTruncated = false,
            ),
            priority,
        )
        val semantic = listOf(ranked(1, 0, 0, 500, 4), ranked(2, 3, 900, 1_400, 0), ranked(4, 0, 0, 600, 2))
        val intros = listOf(
            // Inside the first span: already there, so not sent twice.
            ranked(1, 1, 200, 300, 7),
            // In a chapter the spans touch, but outside them.
            ranked(2, 1, 300, 400, 8),
            // Later than every span.
            ranked(4, 5, 2_000, 2_100, 9),
        )
        val merged = AskRetriever.mergingIdentityIntros(intros, semantic)
        assertEquals(
            listOf("1:0" to 4, "2:300" to 0, "2:900" to 0, "4:0" to 2, "4:2000" to 0),
            merged.map { it.passage.text to it.priority },
        )
        // A span and an introduction starting together: the span, which has
        // the lower ordinal, first.
        val tied = AskRetriever.mergingIdentityIntros(listOf(ranked(2, 9, 900, 1_500, 1)), semantic)
        assertEquals(listOf(0, 3, 9, 0), tied.map { it.passage.ordinal })
        assertSame(semantic, AskRetriever.mergingIdentityIntros(emptyList(), semantic))
    }

    @Test
    fun `a who-is question is answered from spans with the introductions among them`() = runBlocking {
        val (store, source, directory) = AskFixture.preparedStore()
        try {
            val embedder = ScriptedEmbeddingModel()
            val boundary = AskFixture.endOf(AskFixture.Spine.chapterII)
            store.ensureEmbeddings(source.bookUuid, embedder, upToSpine = boundary.spineIndex)

            val question = "Who is Alice?"
            val retriever = AskRetriever(store, source.bookUuid, boundary)
            val (retrieval, usedSemantic) = retriever.retrieveWithSemantic(
                question, limit = 15,
                semanticRetriever = SemanticRetriever(store, source.bookUuid, boundary, embedder),
                semanticOptions = AskProfile.SemanticOptions.DEVICE,
            )
            assertTrue(usedSemantic)
            val found = retrieval as AskRetriever.Retrieval.Found
            assertTrue(found.kind is QuestionKind.Identity)

            val terms = QueryTerms.extract(
                question,
                knownNames = store.topNames(source.bookUuid, boundary, AskRetriever.Limits.knownNames),
                bookNames = store.nameWords(source.bookUuid),
            )
            val intros = EvidenceFinder.ranked(retriever.evidence(terms, limit = 2))
            assertTrue(intros.isNotEmpty())
            // Each introduction is there in its own right at the top priority,
            // or inside a span that is.
            for (intro in intros) {
                val own = found.ranked.any { it.retrieved == intro.retrieved && it.priority == 0 }
                val covered = found.ranked.any {
                    it.passage.spineIndex == intro.passage.spineIndex &&
                        it.passage.start <= intro.passage.start && intro.passage.end <= it.passage.end
                }
                assertTrue("an introduction went missing", own || covered)
            }
            val order = found.ranked.map { it.passage.spineIndex to it.passage.start }
            assertEquals(order.sortedWith(compareBy({ it.first }, { it.second })), order)

            // Without a retriever the same call is the keyword retrieval.
            val plain = retriever.retrieveWithSemantic(question, limit = 15, semanticRetriever = null, semanticOptions = null)
            assertFalse(plain.usedSemantic)
            assertEquals(retriever.retrieve(question, limit = 15), plain.retrieval)
        } finally {
            AskFixture.remove(directory)
        }
    }

    // The profile

    @Test
    fun `laying spans over a profile changes nothing else about it`() {
        assertNull(AskProfile.DEVICE.semantic)
        val device = AskProfile.DEVICE.withSemantic(AskProfile.SemanticOptions.DEVICE)
        assertEquals(AskProfile.SemanticOptions.DEVICE, device.semantic)
        assertEquals(AskProfile.DEVICE, device.copy(semantic = null))

        for (kind in ProviderKind.entries) {
            val base = AskProfile.provider(kind, shape = AskProfile.ContextShape.EVERYTHING_READ)
            assertNull(base.semantic)
            val layered = base.withSemantic(AskProfile.SemanticOptions.PROVIDER)
            assertEquals(base.instructions, layered.instructions)
            assertEquals(base.reminder, layered.reminder)
            assertEquals(base.promptStyle, layered.promptStyle)
            assertEquals(base.usesSearchTool, layered.usesSearchTool)
            assertEquals(AskProfile.ContextShape.EVERYTHING_READ, layered.shape)
            assertEquals(base, layered.copy(semantic = null))
        }
    }
}

/** The `embed_span` table: what is written to it, when, and what is read back. */
class EmbedSpanStoreTest {
    // Grouping

    @Test
    fun `passages are grouped into spans of 175 to 250 words that never cross a chapter`() {
        fun passages(spine: Int, vararg words: Int) = words.mapIndexed { ordinal, count ->
            AskIndexStore.Companion.PassagePosition(spine, ordinal, start = ordinal * 1_000, end = ordinal * 1_000 + 900, words = count)
        }
        val groups = AskIndexStore.spanGroups(
            passages(0, 100, 80, 60, 90, 200, 40) + passages(1, 50, 50) + passages(2, 300, 10),
        )
        fun group(spine: Int, span: Int, from: Int, to: Int, words: Int) = AskIndexStore.Companion.SpanGroup(
            spineIndex = spine, spanOrdinal = span, startOrdinal = from, endOrdinal = to,
            startOffset = from * 1_000, endOffset = to * 1_000 + 900, words = words,
        )
        assertEquals(
            listOf(
                // 100 + 80 + 60 fits; 90 more would not, and 240 is enough.
                group(0, 0, 0, 2, 240),
                // 90 is short of the minimum, so it takes the 200 and runs over.
                group(0, 1, 3, 4, 290),
                // What is left of the chapter, however little.
                group(0, 2, 5, 5, 40),
                // A chapter shorter than a span is one span, numbered from zero.
                group(1, 0, 0, 1, 100),
                // A passage over the maximum on its own is its own span.
                group(2, 0, 0, 0, 300),
                group(2, 1, 1, 1, 10),
            ),
            groups,
        )
        assertTrue(AskIndexStore.spanGroups(emptyList()).isEmpty())
    }

    @Test
    fun `the spans of a real book tile its passages, and are written once`() = runBlocking {
        val (store, source, directory) = AskFixture.preparedStore()
        try {
            // No table until something asks for the spans: the index's schema
            // version, and so every index already built, is left alone.
            assertEquals(AskIndexStore.EmbeddingProgress(0, 0), store.embeddingProgress(source.bookUuid, ScriptedEmbeddingModel.MODEL_ID))
            assertTrue(store.isPrepared(source))

            val progress = store.embeddingProgress(source.bookUuid, ScriptedEmbeddingModel.MODEL_ID, ensureSpans = true)
            val spans = storedSpans(store)
            assertEquals(AskIndexStore.EmbeddingProgress(0, spans.size), progress)
            assertTrue(spans.size > SemanticRetriever.Limits.inlineEmbeddingCap)
            assertTrue(spans.all { it.dim == 0 && it.vector == null })
            assertTrue(store.isPrepared(source))

            for (spine in spans.map { it.spineIndex }.distinct()) {
                val chapter = spans.filter { it.spineIndex == spine }
                val passages = AskFixture.storedPassages(spine, store.indexUrl(source.bookUuid))
                assertEquals(chapter.indices.toList(), chapter.map { it.spanOrdinal })
                // Every passage in exactly one span, in order, with its offsets.
                assertEquals(passages.map { it.ordinal }, chapter.flatMap { (it.startOrdinal..it.endOrdinal).toList() })
                for (span in chapter) {
                    val own = passages.filter { it.ordinal in span.startOrdinal..span.endOrdinal }
                    assertEquals(own.first().start, span.startOffset)
                    assertEquals(own.last().end, span.endOffset)
                    assertEquals(own.sumOf { it.words }, span.words)
                }
                // Every span but a chapter's last has reached the minimum.
                assertTrue(chapter.dropLast(1).all { it.words >= SemanticRetriever.Limits.spanMinWords })
            }

            // Asked again, and for a second model: the first model's rows are
            // untouched and the second has its own.
            store.embeddingProgress(source.bookUuid, ScriptedEmbeddingModel.MODEL_ID, ensureSpans = true)
            assertEquals(spans.map { it.id }, storedSpans(store).map { it.id })
            val other = store.embeddingProgress(source.bookUuid, "another-emb-v1", ensureSpans = true)
            assertEquals(spans.size, other.total)
            assertEquals(spans.map { it.id }, storedSpans(store).map { it.id })
            assertEquals(spans.size, storedSpans(store, modelId = "another-emb-v1").size)

            // A book with no index has no spans, and asking does not make one.
            assertEquals(
                AskIndexStore.EmbeddingProgress(0, 0),
                store.embeddingProgress(AskFixture.otherBookUuid, ScriptedEmbeddingModel.MODEL_ID, ensureSpans = true),
            )
            assertFalse(store.indexUrl(AskFixture.otherBookUuid).exists())
            assertEquals(0, store.embedNextBatch(AskFixture.otherBookUuid, ScriptedEmbeddingModel()))
        } finally {
            AskFixture.remove(directory)
        }
    }

    // Storing

    @Test
    fun `a vector is stored as little-endian float32, with its length, against its own span`() = runBlocking {
        val (store, source, directory) = AskFixture.preparedStore()
        try {
            val embedder = ScriptedEmbeddingModel()
            val stored = store.ensureEmbeddings(source.bookUuid, embedder)
            val spans = storedSpans(store)
            assertEquals(spans.size, stored)
            // Each text went to the model once, a blank line between its passages.
            assertEquals(spans.size, embedder.documents.size)

            // A middle span and the last, by what they say rather than where they are.
            for (span in listOf(spans[spans.size / 2], spans.last())) {
                val text = textOf(span, store)
                assertTrue(text in embedder.documents)
                assertEquals(passagesOf(span, store).joinToString("\n\n") { it.displayText }, text)
                assertEquals(ScriptedEmbeddingModel.dimensions, span.dim)
                assertEquals(ScriptedEmbeddingModel.dimensions * 4, span.vector!!.size)
                assertArrayEquals(EmbeddingMath.encodeFloat32(ScriptedEmbeddingModel.vector(text)), span.vector)
            }

            val read = store.embeddedSpans(source.bookUuid, embedder.modelId, endOfBook(source))
            assertEquals(spans.map { it.spineIndex to it.spanOrdinal }, read.map { it.spineIndex to it.spanOrdinal })
            for (index in listOf(spans.size / 2, spans.size - 1)) {
                assertArrayEquals(ScriptedEmbeddingModel.vector(textOf(spans[index], store)), read[index].vector, 0f)
                assertEquals(spans[index].startOffset, read[index].startOffset)
                assertEquals(spans[index].endOrdinal, read[index].endOrdinal)
            }
        } finally {
            AskFixture.remove(directory)
        }
    }

    @Test
    fun `a batch takes only its scope's spans`() = runBlocking {
        val (store, source, directory) = AskFixture.preparedStore()
        try {
            val embedder = ScriptedEmbeddingModel()
            val chapterI = AskFixture.Spine.chapterI
            val readBefore = store.embeddingProgress(source.bookUuid, embedder.modelId, upToSpine = chapterI, ensureSpans = true)
            val bookBefore = store.embeddingProgress(source.bookUuid, embedder.modelId)
            assertTrue(readBefore.total > 0)
            assertTrue(bookBefore.total > readBefore.total)

            // Catching up embeds only the spans up to Chapter I, a few at a time.
            var caughtUp = 0
            while (true) {
                val written = store.embedNextBatch(source.bookUuid, embedder, AskIndexStore.EmbeddingScope.UpToSpine(chapterI), maxSpans = 2)
                assertTrue(written <= 2)
                if (written == 0) break
                caughtUp += written
            }
            assertEquals(readBefore.total, caughtUp)
            val readAfter = store.embeddingProgress(source.bookUuid, embedder.modelId, upToSpine = chapterI)
            assertEquals(readAfter.total, readAfter.embedded)
            assertEquals(readAfter.total, store.embeddingProgress(source.bookUuid, embedder.modelId).embedded)
            assertTrue(storedSpans(store).all { (it.vector != null) == (it.spineIndex <= chapterI) })

            // Looking ahead embeds the next chapters' spans, in order, and none
            // of them is admitted for a reader still in Chapter I.
            val ahead = store.embedNextBatch(source.bookUuid, embedder, AskIndexStore.EmbeddingScope.AfterSpine(chapterI), maxSpans = 3)
            assertEquals(3, ahead)
            val later = storedSpans(store).filter { it.spineIndex > chapterI }
            assertEquals(listOf(true, true, true, false), later.take(4).map { it.vector != null })
            assertFalse(later.last().vector != null)
            val admitted = store.embeddedSpans(source.bookUuid, embedder.modelId, AskFixture.endOf(chapterI))
            assertEquals(readAfter.total, admitted.size)
            assertTrue(admitted.all { it.spineIndex <= chapterI })

        } finally {
            AskFixture.remove(directory)
        }
    }

    // A span the model cannot embed

    /**
     * The span is set aside and every other one stored, wherever in its batch
     * it falls: the middle of the first batch, the last of it, the middle of
     * the second.
     */
    @Test
    fun `one span the model fails on is set aside, and the rest of the book is embedded`() {
        for (badIndex in listOf(3, 7, 12)) runBlocking {
            val (store, source, directory) = AskFixture.preparedStore()
            try {
                store.embeddingProgress(source.bookUuid, ScriptedEmbeddingModel.MODEL_ID, ensureSpans = true)
                val before = storedSpans(store)
                assertTrue(before.size > 20)
                val bad = before[badIndex]
                val badText = textOf(bad, store)
                val embedder = FailingOnEmbeddingModel(setOf(badText))

                // Every span is finished: all but one stored, and that one set aside.
                val finished = store.ensureEmbeddings(source.bookUuid, embedder, batchSize = 8)
                assertEquals("at $badIndex", before.size, finished)

                // The model saw the span three times: in its batch, alone with
                // the rest of the batch, and alone once more to confirm. Its
                // batch-mates were each tried again alone, once; no other
                // batch was. They succeeded, so the model was plainly working
                // and was not asked for the control text.
                assertEquals(0, embedder.controls)
                assertEquals(listOf(8, 1, 1), embedder.batches.filter { badText in it }.map { it.size })
                // (A book whose spans do not divide by eight ends on a short
                // batch, which may itself be one span.)
                val lastBatchOfOne = if (before.size % 8 == 1) 1 else 0
                assertEquals(7 + lastBatchOfOne, embedder.batches.count { it.size == 1 && badText !in it })

                val after = storedSpans(store)
                assertEquals(before.map { it.id }, after.map { it.id })
                for (span in after) {
                    if (span.id == bad.id) {
                        // Not pending — the vector is there — and not a vector: no bytes.
                        assertEquals(0, span.dim)
                        assertNotNull("the span set aside must leave the pending set", span.vector)
                        assertEquals(0, span.vector!!.size)
                    } else {
                        assertEquals("span ${span.spineIndex}/${span.spanOrdinal}", ScriptedEmbeddingModel.dimensions, span.dim)
                        assertEquals(ScriptedEmbeddingModel.dimensions * 4, span.vector!!.size)
                    }
                }
                // Its neighbours either side and the last span of the book hold
                // their own vectors, not one shifted along by the gap.
                for (span in listOf(after[badIndex - 1], after[badIndex + 1], after.last())) {
                    assertArrayEquals(
                        EmbeddingMath.encodeFloat32(ScriptedEmbeddingModel.vector(textOf(span, store))), span.vector,
                    )
                }

                // Finished, as far as progress and the next pass are concerned.
                val progress = store.embeddingProgress(source.bookUuid, embedder.modelId)
                assertEquals(AskIndexStore.EmbeddingProgress(before.size, before.size), progress)
                val callsBefore = embedder.batches.size
                assertEquals(0, store.ensureEmbeddings(source.bookUuid, embedder, batchSize = 8))
                assertEquals(0, store.embedNextBatch(source.bookUuid, embedder, AskIndexStore.EmbeddingScope.UpToSpine(bad.spineIndex)))
                assertEquals(callsBefore, embedder.batches.size)

                // And absent from what a search reads, by identity.
                val read = store.embeddedSpans(source.bookUuid, embedder.modelId, endOfBook(source))
                assertEquals(
                    after.filter { it.id != bad.id }.map { it.spineIndex to it.spanOrdinal },
                    read.map { it.spineIndex to it.spanOrdinal },
                )
                assertTrue(read.all { it.vector.size == ScriptedEmbeddingModel.dimensions })
            } finally {
                AskFixture.remove(directory)
            }
        }
    }

    @Test
    fun `a model that fails on every span and on the control text is a failure, and no span is blamed for it`() = runBlocking {
        val (store, source, directory) = AskFixture.preparedStore()
        try {
            val embedder = ThrowingEmbeddingModel()
            val thrown = runCatching { store.embedNextBatch(source.bookUuid, embedder, maxSpans = 8) }.exceptionOrNull()
            assertTrue("expected the model's own failure, got $thrown", thrown is ThrowingEmbeddingModel.Boom)
            // The batch, each of its eight spans, and the control text.
            assertEquals(10, embedder.calls.get())

            val rows = storedSpans(store, modelId = embedder.modelId)
            assertTrue(rows.size > 8)
            // Every one still pending: the middle of the batch, its last, and the rest.
            assertNull(rows[3].vector)
            assertNull(rows[7].vector)
            assertTrue(rows.all { it.vector == null && it.dim == 0 })
            assertEquals(0, store.embeddingProgress(source.bookUuid, embedder.modelId).embedded)

            // A pass says so too, rather than report a finished book.
            val pass = runCatching { store.ensureEmbeddings(source.bookUuid, embedder) }.exceptionOrNull()
            assertTrue(pass is ThrowingEmbeddingModel.Boom)

            // A batch of one is tried once, not twice, before the control text.
            val before = embedder.calls.get()
            val single = runCatching { store.embedNextBatch(source.bookUuid, embedder, maxSpans = 1) }.exceptionOrNull()
            assertTrue(single is ThrowingEmbeddingModel.Boom)
            assertEquals(before + 2, embedder.calls.get())
            assertTrue(storedSpans(store, modelId = embedder.modelId).all { it.vector == null })
        } finally {
            AskFixture.remove(directory)
        }
    }

    @Test
    fun `a batch whose every span fails is set aside whole once the model embeds the control text`() = runBlocking {
        val (store, source, directory) = AskFixture.preparedStore()
        try {
            store.embeddingProgress(source.bookUuid, ScriptedEmbeddingModel.MODEL_ID, ensureSpans = true)
            val before = storedSpans(store)
            assertTrue(before.size > 20)
            // The whole of the second batch: spans 8 to 15.
            val bad = before.subList(8, 16)
            val badTexts = bad.map { textOf(it, store) }
            val embedder = FailingOnEmbeddingModel(badTexts.toSet())

            assertEquals(before.size, store.ensureEmbeddings(source.bookUuid, embedder, batchSize = 8))

            // The batch, each of its spans alone, the control text once, and
            // then each span alone again, now that the model is known to work.
            assertEquals(1, embedder.controls)
            val asked = embedder.batches.indexOf(listOf(SemanticRetriever.Limits.controlText))
            assertEquals(badTexts, embedder.batches[asked - 9])
            assertEquals(badTexts.map { listOf(it) }, embedder.batches.subList(asked - 8, asked))
            assertEquals(badTexts.map { listOf(it) }, embedder.batches.subList(asked + 1, asked + 9))
            // And on to the next batch, with none of them in it.
            assertTrue(embedder.batches[asked + 9].none { it in badTexts })

            val after = storedSpans(store)
            // The eight are set aside — the middle one, the last one, all of them.
            for (index in listOf(11, 15) + (8..15)) {
                assertEquals("span $index", 0, after[index].dim)
                assertNotNull("span $index", after[index].vector)
                assertEquals("span $index", 0, after[index].vector!!.size)
            }
            // The spans either side, and the last of the book, hold their own vectors.
            for (index in listOf(7, 16, after.size - 1)) {
                assertArrayEquals(
                    "span $index",
                    EmbeddingMath.encodeFloat32(ScriptedEmbeddingModel.vector(textOf(after[index], store))), after[index].vector,
                )
            }
            assertEquals(before.size - 8, after.count { it.dim == ScriptedEmbeddingModel.dimensions })
            assertEquals(AskIndexStore.EmbeddingProgress(before.size, before.size), store.embeddingProgress(source.bookUuid, embedder.modelId))
            val read = store.embeddedSpans(source.bookUuid, embedder.modelId, endOfBook(source))
            assertEquals(
                after.filter { it.dim > 0 }.map { it.spineIndex to it.spanOrdinal }, read.map { it.spineIndex to it.spanOrdinal },
            )
        } finally {
            AskFixture.remove(directory)
        }
    }

    /**
     * The hole the control text closes: a span the model cannot embed that is
     * alone in its batch — the last one pending in a chapter, or any span when
     * batches are of one. Thrown every time, it kept its chapter from ever
     * being finished, and every question about the book fell back.
     */
    @Test
    fun `a lone span the model fails on is set aside, and does not hold its chapter up`() = runBlocking {
        val (store, source, directory) = AskFixture.preparedStore()
        try {
            store.embeddingProgress(source.bookUuid, ScriptedEmbeddingModel.MODEL_ID, ensureSpans = true)
            val before = storedSpans(store)
            val chapterI = AskFixture.Spine.chapterI
            // The third span of the book, and the last of Chapter I.
            val third = before[2]
            val last = before.last { it.spineIndex == chapterI }
            val embedder = FailingOnEmbeddingModel(setOf(textOf(third, store), textOf(last, store)))

            // One span at a time: the third is tried, then the control text,
            // then the third once more.
            repeat(4) { assertEquals(1, store.embedNextBatch(source.bookUuid, embedder, maxSpans = 1)) }
            assertEquals(
                listOf(
                    listOf(textOf(before[0], store)), listOf(textOf(before[1], store)), listOf(textOf(third, store)),
                    listOf(SemanticRetriever.Limits.controlText), listOf(textOf(third, store)),
                    listOf(textOf(before[3], store)),
                ),
                embedder.batches.toList(),
            )
            val four = storedSpans(store)
            assertEquals(listOf(16, 16, 0, 16), four.take(4).map { it.dim })
            assertEquals(listOf(64, 64, 0, 64), four.take(4).map { it.vector!!.size })
            assertNull(four[4].vector)

            // The rest of what has been read, still one at a time, to its end.
            val read = before.count { it.spineIndex <= chapterI }
            assertEquals(read - 4, store.ensureEmbeddings(source.bookUuid, embedder, upToSpine = chapterI, batchSize = 1))
            assertEquals(2, embedder.controls)
            assertEquals(
                AskIndexStore.EmbeddingProgress(read, read),
                store.embeddingProgress(source.bookUuid, embedder.modelId, upToSpine = chapterI),
            )
            val after = storedSpans(store)
            assertEquals(setOf(third.id, last.id), after.filter { it.vector?.size == 0 }.map { it.id }.toSet())
            assertEquals(read - 2, after.count { it.dim == ScriptedEmbeddingModel.dimensions })

            // So a question at the end of the chapter is answered from spans,
            // and from neither of the two.
            val ranked = SemanticRetriever(store, source.bookUuid, AskFixture.endOf(chapterI), embedder).retrieveIfReady(
                sanitisedQuestion = "Alice white rabbit watch waistcoat", knownNames = emptyList(), bookNames = emptySet(),
                options = AskProfile.SemanticOptions.PROVIDER, fallbackLimit = 8,
            )
            assertNotNull(ranked)
            assertEquals(read - 2, ranked!!.size)
            for (aside in listOf(third, last)) {
                assertTrue(ranked.none { it.passage.spineIndex == aside.spineIndex && it.passage.start == aside.startOffset })
            }
        } finally {
            AskFixture.remove(directory)
        }
    }

    // A failure that passes

    @Test
    fun `a span that fails and then embeds on its own retry is stored, not set aside`() = runBlocking {
        val (store, source, directory) = AskFixture.preparedStore()
        try {
            store.embeddingProgress(source.bookUuid, ScriptedEmbeddingModel.MODEL_ID, ensureSpans = true)
            val before = storedSpans(store)
            assertTrue(before.size > 20)
            // The middle of the first batch throws twice — with its batch, and
            // alone — and the last of it comes back once as a NaN.
            val flaky = textOf(before[3], store)
            val garbled = textOf(before[7], store)
            val embedder = ProgrammedEmbeddingModel { texts ->
                if (flaky in texts && seen(flaky) <= 2) throw FailingOnEmbeddingModel.Unembeddable()
                texts.map { if (it == garbled && seen(garbled) <= 2) notVectors.getValue("a NaN") else ScriptedEmbeddingModel.vector(it) }
            }
            assertEquals(8, store.embedNextBatch(source.bookUuid, embedder, maxSpans = 8))
            // The batch; its eight spans alone; then the two that failed, again.
            assertEquals(listOf(8) + List(10) { 1 }, embedder.batches.map { it.size })
            assertEquals(listOf(listOf(flaky), listOf(garbled)), embedder.batches.takeLast(2))
            assertEquals(0, embedder.controls)

            val rows = storedSpans(store)
            assertTrue(rows.take(8).all { it.dim == ScriptedEmbeddingModel.dimensions })
            for (index in listOf(3, 7)) {
                assertArrayEquals(
                    "span $index",
                    EmbeddingMath.encodeFloat32(ScriptedEmbeddingModel.vector(textOf(rows[index], store))), rows[index].vector,
                )
            }
            assertNull(rows[8].vector)

            // A batch of one, the third span after these: it fails once, the
            // control text embeds, and its retry is stored.
            val lone = textOf(before[10], store)
            val once = ProgrammedEmbeddingModel { texts ->
                if (lone in texts && seen(lone) == 1) throw FailingOnEmbeddingModel.Unembeddable()
                vectors(texts)
            }
            repeat(3) { assertEquals(1, store.embedNextBatch(source.bookUuid, once, maxSpans = 1)) }
            assertEquals(
                listOf(listOf(lone), listOf(SemanticRetriever.Limits.controlText), listOf(lone)), once.batches.takeLast(3),
            )
            val later = storedSpans(store)
            assertArrayEquals(EmbeddingMath.encodeFloat32(ScriptedEmbeddingModel.vector(lone)), later[10].vector)
            assertTrue(later.none { it.vector?.size == 0 })
        } finally {
            AskFixture.remove(directory)
        }
    }

    /**
     * What the confirming retry is for: a model that stops working for a
     * moment — every call failing, the batch and each span of it — and is
     * working again by the time the control text is asked. One failure each
     * set the whole batch aside, for good, for nothing wrong with any of it.
     */
    @Test
    fun `a batch that fails whole while the model is out of sorts is stored once it recovers`() = runBlocking {
        val (store, source, directory) = AskFixture.preparedStore()
        try {
            val embedder = ProgrammedEmbeddingModel { texts ->
                if (controls == 0) throw IllegalStateException("not ready")
                vectors(texts)
            }
            assertEquals(8, store.embedNextBatch(source.bookUuid, embedder, maxSpans = 8))
            // The batch, eight spans, the control text, eight spans again.
            assertEquals(listOf(8) + List(8) { 1 } + listOf(1) + List(8) { 1 }, embedder.batches.map { it.size })
            assertEquals(embedder.batches.subList(1, 9), embedder.batches.subList(10, 18))

            val rows = storedSpans(store)
            assertTrue(rows.take(8).all { it.dim == ScriptedEmbeddingModel.dimensions })
            for (index in listOf(4, 7)) {
                assertArrayEquals(
                    EmbeddingMath.encodeFloat32(ScriptedEmbeddingModel.vector(textOf(rows[index], store))), rows[index].vector,
                )
            }
            assertTrue(rows.none { it.vector?.size == 0 })
        } finally {
            AskFixture.remove(directory)
        }
    }

    // A model that cannot work

    @Test
    fun `a model unloaded part-way keeps what it had embedded, and no span is blamed or asked for again`() = runBlocking {
        val (store, source, directory) = AskFixture.preparedStore()
        try {
            store.embeddingProgress(source.bookUuid, ScriptedEmbeddingModel.MODEL_ID, ensureSpans = true)
            val before = storedSpans(store)
            val texts = before.take(8).map { textOf(it, store) }

            // The batch fails for a reason of its own; span by span the first
            // three embed, and the model is gone by the fourth.
            val unloaded = ProgrammedEmbeddingModel { asked ->
                if (asked.size > 1) throw FailingOnEmbeddingModel.Unembeddable()
                if (asked.single() == texts[3]) throw EmbeddingFault.Unloaded()
                vectors(asked)
            }
            val thrown = runCatching { store.embedNextBatch(source.bookUuid, unloaded, maxSpans = 8) }.exceptionOrNull()
            assertTrue("$thrown", thrown is EmbeddingFault.Unloaded)
            // Nothing after the call that said so: not the other four spans,
            // not the control text, not a retry.
            assertEquals(listOf(texts) + texts.take(4).map { listOf(it) }, unloaded.batches.toList())
            var rows = storedSpans(store)
            assertEquals(listOf(16, 16, 16), rows.take(3).map { it.dim })
            assertArrayEquals(EmbeddingMath.encodeFloat32(ScriptedEmbeddingModel.vector(texts[2])), rows[2].vector)
            // Pending, every one of the rest — the one it stopped on, the last
            // of the batch — and not one set aside.
            assertNull(rows[3].vector)
            assertNull(rows[7].vector)
            assertTrue(rows.drop(3).all { it.vector == null && it.dim == 0 })
            assertEquals(3, store.embeddingProgress(source.bookUuid, unloaded.modelId).embedded)

            // Gone before the batch is answered at all: thrown from the one call.
            val gone = ProgrammedEmbeddingModel { throw EmbeddingFault.Unavailable(IllegalStateException("no model file")) }
            val unavailable = runCatching { store.ensureEmbeddings(source.bookUuid, gone) }.exceptionOrNull()
            assertTrue("$unavailable", unavailable is EmbeddingFault.Unavailable)
            assertTrue(unavailable!!.cause is IllegalStateException)
            assertEquals(1, gone.batches.size)
            assertTrue(storedSpans(store).drop(3).all { it.vector == null })

            // Gone during the confirming retries. Spans 3 to 10 are the batch
            // now; two of them come back as no vector. The first fails its
            // retry too, and the model is gone by the second: the six good
            // vectors are stored, and neither span is set aside — not even
            // the one that had failed twice.
            val batch = before.subList(3, 11).map { textOf(it, store) }
            val retried = ProgrammedEmbeddingModel { asked ->
                if (asked.size == 1 && asked.single() == batch[6]) throw EmbeddingFault.Unloaded()
                asked.map { if (it == batch[2] || it == batch[6]) notVectors.getValue("zeros") else ScriptedEmbeddingModel.vector(it) }
            }
            val during = runCatching { store.embedNextBatch(source.bookUuid, retried, maxSpans = 8) }.exceptionOrNull()
            assertTrue("$during", during is EmbeddingFault.Unloaded)
            assertEquals(listOf(batch, listOf(batch[2]), listOf(batch[6])), retried.batches.toList())
            rows = storedSpans(store)
            assertNull(rows[5].vector)
            assertNull(rows[9].vector)
            assertEquals(
                listOf(16, 16, 0, 16, 16, 16, 0, 16), rows.subList(3, 11).map { it.dim },
            )
            assertArrayEquals(EmbeddingMath.encodeFloat32(ScriptedEmbeddingModel.vector(batch[7])), rows[10].vector)
            assertTrue(rows.none { it.vector?.size == 0 })

            // Gone when the control text is asked: that, and not the span's
            // own failure, is what is thrown, and the span stays pending.
            val atControl = ProgrammedEmbeddingModel { asked ->
                if (asked.single() == SemanticRetriever.Limits.controlText) throw EmbeddingFault.Unloaded()
                throw FailingOnEmbeddingModel.Unembeddable()
            }
            val control = runCatching { store.embedNextBatch(source.bookUuid, atControl, maxSpans = 1) }.exceptionOrNull()
            assertTrue("$control", control is EmbeddingFault.Unloaded)
            assertEquals(listOf(listOf(batch[2]), listOf(SemanticRetriever.Limits.controlText)), atControl.batches.toList())
            assertNull(storedSpans(store)[5].vector)

            assertTrue(EmbeddingFault.Unloaded().isSystemic)
            assertTrue(EmbeddingFault.Unavailable().isSystemic)
            assertFalse(EmbeddingFault.WrongVectorCount(2, 1).isSystemic)
            assertFalse(EmbeddingFault.InvalidVectors().isSystemic)
        } finally {
            AskFixture.remove(directory)
        }
    }

    @Test
    fun `a pass cancelled during the confirming retries keeps its vectors and sets nothing aside`() = runBlocking {
        val (store, source, directory) = AskFixture.preparedStore()
        try {
            store.embeddingProgress(source.bookUuid, ScriptedEmbeddingModel.MODEL_ID, ensureSpans = true)
            val before = storedSpans(store)
            val texts = before.take(8).map { textOf(it, store) }
            // Two spans come back as no vector. The first fails its retry; the
            // caller is cancelled while the second is retried.
            val embedder = ProgrammedEmbeddingModel { asked ->
                if (asked.size == 1 && asked.single() == texts[7]) {
                    currentCoroutineContext().cancel()
                    currentCoroutineContext().ensureActive()
                }
                asked.map { if (it == texts[4] || it == texts[7]) notVectors.getValue("an infinity") else ScriptedEmbeddingModel.vector(it) }
            }
            val pass = async { store.embedNextBatch(source.bookUuid, embedder, maxSpans = 8) }
            val stopped = runCatching { pass.await() }.exceptionOrNull()
            assertTrue("$stopped", stopped is CancellationException)
            assertEquals(listOf(texts, listOf(texts[4]), listOf(texts[7])), embedder.batches.toList())

            val rows = storedSpans(store)
            assertEquals(listOf(16, 16, 16, 16, 0, 16, 16, 0), rows.take(8).map { it.dim })
            assertNull(rows[4].vector)
            assertNull(rows[7].vector)
            assertArrayEquals(EmbeddingMath.encodeFloat32(ScriptedEmbeddingModel.vector(texts[6])), rows[6].vector)
            assertEquals(6, store.embeddingProgress(source.bookUuid, embedder.modelId).embedded)
        } finally {
            AskFixture.remove(directory)
        }
    }

    // A reply that is not vectors

    @Test
    fun `a vector that is not one is a failed span, set aside when its own retry is no better`() = runBlocking {
        val (store, source, directory) = AskFixture.preparedStore()
        try {
            store.embeddingProgress(source.bookUuid, ScriptedEmbeddingModel.MODEL_ID, ensureSpans = true)
            val before = storedSpans(store)
            assertTrue(before.size > 20)
            // One of each kind, none of them first in its batch: the middle of
            // the first batch, its last, and three of the second.
            val places = listOf(3, 7, 10, 12, 15)
            val corrupt = places.zip(notVectors.values).associate { (index, bad) -> textOf(before[index], store) to bad }
            val embedder = FailingOnEmbeddingModel(corrupt = corrupt)

            assertEquals(8, store.embedNextBatch(source.bookUuid, embedder, maxSpans = 8))
            // The rest of the batch showed the model working, so there is no
            // control text: the batch, and the two spans once more each.
            assertEquals(
                listOf(8, 1, 1) to listOf(textOf(before[3], store), textOf(before[7], store)),
                embedder.batches.map { it.size } to embedder.batches.drop(1).map { it.single() },
            )
            assertEquals(before.size - 8, store.ensureEmbeddings(source.bookUuid, embedder, batchSize = 8))
            assertEquals(0, embedder.controls)
            // No other span was asked for on its own (unless the book ends on a batch of one).
            val lastBatchOfOne = if (before.size % 8 == 1) 1 else 0
            assertEquals(places.size + lastBatchOfOne, embedder.batches.count { it.size == 1 })
            for (text in corrupt.keys) assertEquals(2, embedder.batches.count { text in it })

            val after = storedSpans(store)
            for ((index, span) in after.withIndex()) {
                if (index in places) {
                    assertEquals("span $index", 0, span.dim)
                    assertNotNull("span $index must leave the pending set", span.vector)
                    assertEquals("span $index", 0, span.vector!!.size)
                } else {
                    assertEquals("span $index", ScriptedEmbeddingModel.dimensions, span.dim)
                }
            }
            // Each one's neighbours hold their own vectors, as does the book's last span.
            for (index in listOf(2, 4, 6, 8, 11, 14, 16, after.size - 1)) {
                assertArrayEquals(
                    "span $index",
                    EmbeddingMath.encodeFloat32(ScriptedEmbeddingModel.vector(textOf(after[index], store))), after[index].vector,
                )
            }
            assertEquals(AskIndexStore.EmbeddingProgress(before.size, before.size), store.embeddingProgress(source.bookUuid, embedder.modelId))
            assertEquals(before.size - places.size, store.embeddedSpans(source.bookUuid, embedder.modelId, endOfBook(source)).size)
        } finally {
            AskFixture.remove(directory)
        }
    }

    @Test
    fun `a batch of nothing but bad vectors is the spans' fault if the control text embeds, and the model's if not`() = runBlocking {
        val (store, source, directory) = AskFixture.preparedStore()
        try {
            // A model that answers everything, the control text included, with
            // the same thing that is not a vector.
            for ((kind, bad) in notVectors.entries.filter { it.key != "another dimension" }) {
                val faulty = object : EmbeddingModel {
                    override val modelId = "bad-vec-test-$kind"
                    var calls = 0
                    override suspend fun embed(texts: List<String>, mode: EmbeddingMode): List<FloatArray> {
                        calls += 1
                        return texts.map { bad }
                    }
                }
                val thrown = runCatching { store.embedNextBatch(source.bookUuid, faulty, maxSpans = 3) }.exceptionOrNull()
                assertTrue("$kind: $thrown", thrown is EmbeddingFault.InvalidVectors)
                // It answered, so no span is asked again: the batch, then the control text.
                assertEquals(kind, 2, faulty.calls)
                val rows = storedSpans(store, modelId = faulty.modelId)
                assertTrue(rows.isNotEmpty())
                assertTrue(kind, rows.all { it.vector == null && it.dim == 0 })
                assertTrue(runCatching { store.ensureEmbeddings(source.bookUuid, faulty) }.exceptionOrNull() is EmbeddingFault.InvalidVectors)
            }

            // The same from a model that embeds the control text: three spans
            // it has no vector for, set aside, and the fourth span embedded.
            store.embeddingProgress(source.bookUuid, ScriptedEmbeddingModel.MODEL_ID, ensureSpans = true)
            val before = storedSpans(store)
            val bad = notVectors.values.toList()
            val embedder = FailingOnEmbeddingModel(
                corrupt = (0 until 3).associate { textOf(before[it], store) to bad[it] },
            )
            assertEquals(3, store.embedNextBatch(source.bookUuid, embedder, maxSpans = 3))
            // The batch, the control text, and each of the three once more.
            assertEquals(listOf(3, 1, 1, 1, 1), embedder.batches.map { it.size })
            assertEquals(listOf(SemanticRetriever.Limits.controlText), embedder.batches[1])
            assertEquals(1, embedder.controls)
            assertEquals(1, store.embedNextBatch(source.bookUuid, embedder, maxSpans = 1))
            val after = storedSpans(store)
            assertEquals(listOf(0, 0, 0, 64), after.take(4).map { it.vector!!.size })
            assertEquals(listOf(0, 0, 0, 16), after.take(4).map { it.dim })
            assertNull(after[4].vector)
        } finally {
            AskFixture.remove(directory)
        }
    }

    @Test
    fun `vectors of two lengths in one batch are not one model's, and the odd one out is set aside`() {
        val full = ScriptedEmbeddingModel.vector("alice")
        val half = notVectors.getValue("another dimension")
        // The commonest length is the batch's; the earliest wins a tie; what is
        // not a vector at all has no say.
        assertEquals(listOf(true, false, true), AskIndexStore.usable(listOf(full, half, full)))
        assertEquals(listOf(false, true, true, false), AskIndexStore.usable(listOf(full, half, half, null)))
        assertEquals(listOf(true, false), AskIndexStore.usable(listOf(full, half)))
        assertEquals(listOf(false, false, true), AskIndexStore.usable(listOf(notVectors.getValue("zeros"), notVectors.getValue("a NaN"), half)))
        assertEquals(listOf(false, false), AskIndexStore.usable(listOf(null, FloatArray(0))))
        assertEquals(full.size, AskIndexStore.expectedDimension(listOf(null, full, half, full)))
        assertNull(AskIndexStore.expectedDimension(listOf(null, notVectors.getValue("an infinity"))))
        assertNull(AskIndexStore.expectedDimension(emptyList()))
    }

    @Test
    fun `a reply with a vector missing is a failed call, never a finished book`() = runBlocking {
        val (store, source, directory) = AskFixture.preparedStore()
        try {
            // A model that always answers one vector short.
            val short = object : EmbeddingModel {
                override val modelId = "short-reply-test"
                var calls = 0
                override suspend fun embed(texts: List<String>, mode: EmbeddingMode): List<FloatArray> {
                    calls += 1
                    return texts.drop(1).map(ScriptedEmbeddingModel::vector)
                }
            }
            val thrown = runCatching { store.embedNextBatch(source.bookUuid, short, maxSpans = 3) }.exceptionOrNull()
            assertTrue("$thrown", thrown is EmbeddingFault.WrongVectorCount)
            assertEquals(3, (thrown as EmbeddingFault.WrongVectorCount).expected)
            assertEquals(2, thrown.actual)
            // The batch, its three spans alone, and the control text.
            assertEquals(5, short.calls)
            assertTrue(storedSpans(store, modelId = short.modelId).all { it.vector == null && it.dim == 0 })
            // A pass throws: before, it stored nothing and said it had finished.
            assertTrue(runCatching { store.ensureEmbeddings(source.bookUuid, short) }.exceptionOrNull() is EmbeddingFault.WrongVectorCount)
            assertEquals(0, store.embeddingProgress(source.bookUuid, short.modelId).embedded)

            // One that miscounts a batch and not a span: every span is stored
            // from its own call — the middle one and the last one among them.
            val batchShort = object : EmbeddingModel {
                override val modelId = ScriptedEmbeddingModel.MODEL_ID
                override suspend fun embed(texts: List<String>, mode: EmbeddingMode): List<FloatArray> =
                    (if (texts.size > 1) texts.dropLast(1) else texts).map(ScriptedEmbeddingModel::vector)
            }
            assertEquals(5, store.embedNextBatch(source.bookUuid, batchShort, maxSpans = 5))
            val rows = storedSpans(store)
            for (index in listOf(2, 4)) {
                assertArrayEquals(EmbeddingMath.encodeFloat32(ScriptedEmbeddingModel.vector(textOf(rows[index], store))), rows[index].vector)
            }
            assertTrue(rows.take(5).all { it.dim == ScriptedEmbeddingModel.dimensions })
            assertNull(rows[5].vector)

            // And one that answers a span with two vectors has not answered it:
            // alone among spans that embed, it is set aside.
            val doubled = textOf(rows[6], store)
            val twice = object : EmbeddingModel {
                override val modelId = ScriptedEmbeddingModel.MODEL_ID
                override suspend fun embed(texts: List<String>, mode: EmbeddingMode): List<FloatArray> =
                    texts.flatMap { if (it == doubled) listOf(it, it) else listOf(it) }.map(ScriptedEmbeddingModel::vector)
            }
            assertEquals(3, store.embedNextBatch(source.bookUuid, twice, maxSpans = 3))
            val later = storedSpans(store)
            assertEquals(listOf(16, 0, 16), later.subList(5, 8).map { it.dim })
            assertEquals(0, later[6].vector!!.size)
        } finally {
            AskFixture.remove(directory)
        }
    }

    @Test
    fun `a batch that fails whole and succeeds span by span is stored, and nothing is set aside`() = runBlocking {
        val (store, source, directory) = AskFixture.preparedStore()
        try {
            val oneAtATime = object : EmbeddingModel {
                override val modelId = ScriptedEmbeddingModel.MODEL_ID
                override suspend fun embed(texts: List<String>, mode: EmbeddingMode): List<FloatArray> {
                    if (texts.size > 1) throw IllegalStateException("one at a time")
                    return texts.map(ScriptedEmbeddingModel::vector)
                }
            }
            assertEquals(8, store.embedNextBatch(source.bookUuid, oneAtATime, maxSpans = 8))
            val rows = storedSpans(store)
            assertTrue(rows.take(8).all { it.dim == ScriptedEmbeddingModel.dimensions })
            assertArrayEquals(EmbeddingMath.encodeFloat32(ScriptedEmbeddingModel.vector(textOf(rows[4], store))), rows[4].vector)
            assertArrayEquals(EmbeddingMath.encodeFloat32(ScriptedEmbeddingModel.vector(textOf(rows[7], store))), rows[7].vector)
            assertTrue(rows.drop(8).all { it.vector == null })
        } finally {
            AskFixture.remove(directory)
        }
    }

    @Test
    fun `a span set aside is never retrieved, by its vector or by its words`() = runBlocking {
        val question = "Alice white rabbit watch waistcoat"

        /** The spans a question retrieves from a book embedded by [embedder], and the span the question is about. */
        suspend fun retrieved(failing: Boolean): Pair<List<PassageRanker.Ranked>, StoredSpan> {
            val (store, source, directory) = AskFixture.preparedStore()
            try {
                store.embeddingProgress(source.bookUuid, ScriptedEmbeddingModel.MODEL_ID, ensureSpans = true)
                // Where the Rabbit takes a watch out of its waistcoat-pocket.
                val target = storedSpans(store).first { it.spineIndex == AskFixture.Spine.chapterI && textOf(it, store).contains("waistcoat-pocket") }
                val embedder = FailingOnEmbeddingModel(if (failing) setOf(textOf(target, store)) else emptySet())
                store.ensureEmbeddings(source.bookUuid, embedder)

                val boundary = AskFixture.endOf(AskFixture.Spine.chapterI)
                val ranked = SemanticRetriever(store, source.bookUuid, boundary, embedder).retrieveIfReady(
                    sanitisedQuestion = question, knownNames = emptyList(), bookNames = emptySet(),
                    options = AskProfile.SemanticOptions.PROVIDER, fallbackLimit = 8,
                )
                return ranked!! to target
            } finally {
                AskFixture.remove(directory)
            }
        }
        fun covers(ranked: List<PassageRanker.Ranked>, span: StoredSpan) = ranked.any {
            it.passage.spineIndex == span.spineIndex && it.passage.start < span.endOffset && span.startOffset < it.passage.end
        }

        // Embedded, the span is the question's best answer.
        val (whole, target) = retrieved(failing = false)
        val top = whole.single { it.priority == 0 }
        assertEquals(target.spineIndex to target.startOffset, top.passage.spineIndex to top.passage.start)

        // Set aside, it is not retrieved at all: not by the keyword search,
        // which finds its words, nor as a neighbour, nor as a span just read —
        // and the question is still answered from the others.
        val (without, same) = retrieved(failing = true)
        assertEquals(target.spineIndex to target.startOffset, same.spineIndex to same.startOffset)
        assertTrue(without.isNotEmpty())
        assertFalse(covers(without, target))
        assertEquals(whole.size - 1, without.size)
    }

    // Reading back

    @Test
    fun `a span's text is its passages with a blank line between, cut where the reader is`() = runBlocking {
        val (store, source, directory) = AskFixture.preparedStore()
        try {
            val embedder = ScriptedEmbeddingModel()
            val chapterI = AskFixture.Spine.chapterI
            store.ensureEmbeddings(source.bookUuid, embedder, upToSpine = chapterI)
            val chapter = storedSpans(store).filter { it.spineIndex == chapterI }
            assertTrue(chapter.size > 4)

            // The reader is forty characters into the second passage of the
            // chapter's fourth span.
            val straddled = chapter[3]
            val inside = passagesOf(straddled, store)
            assertTrue(inside.size > 1)
            val boundary = ReadingBoundary(spineIndex = chapterI, charOffset = inside[1].start + 40)

            val admitted = store.embeddedSpans(source.bookUuid, embedder.modelId, boundary)
            // Everything before, and the span the reader is in; nothing after it.
            assertEquals(straddled.spineIndex to straddled.spanOrdinal, admitted.last().let { it.spineIndex to it.spanOrdinal })
            assertEquals(4, admitted.count { it.spineIndex == chapterI })

            val selected = admitted.mapIndexed { index, span -> SemanticRetriever.Selected(span, priority = 100 + index) }
            val ranked = store.reconstructSpans(selected, source.bookUuid, boundary)
            assertEquals(selected.size, ranked.size)
            assertEquals(selected.map { it.priority }, ranked.map { it.priority })

            // A whole span in the middle of what was read.
            val middle = chapter[1]
            val whole = ranked.single { it.passage.spineIndex == chapterI && it.passage.start == middle.startOffset }
            assertEquals(textOf(middle, store), whole.passage.text)
            assertTrue(whole.passage.text.contains("\n\n"))
            assertEquals(middle.endOffset, whole.passage.end)
            assertEquals(middle.startOrdinal, whole.passage.ordinal)
            assertEquals(PassageChunker.wordCount(whole.passage.text), whole.passage.words)
            assertFalse(whole.retrieved.isTruncated)

            // The last: its first passage whole, forty characters of its
            // second, and none of its third.
            val cut = ranked.last()
            assertEquals(straddled.startOffset, cut.passage.start)
            assertEquals(boundary.charOffset, cut.passage.end)
            assertTrue(cut.retrieved.isTruncated)
            assertEquals(AskIndexStore.joined(listOf(inside[0].text, inside[1].text.substring(0, 40))), cut.passage.text)

            // The cut is the read's own, not the admission's: a span handed
            // over from past the boundary comes back as nothing, and one from
            // before it is unaffected by the company.
            val beyond = SemanticRetriever.Selected(chapter[4].embedded(), priority = 0)
            val later = storedSpans(store).first { it.spineIndex == AskFixture.Spine.chapterII }
            val mixed = store.reconstructSpans(
                listOf(selected[selected.size - 2], beyond, SemanticRetriever.Selected(later.embedded(), 1)),
                source.bookUuid, boundary,
            )
            assertEquals(listOf(selected[selected.size - 2].priority), mixed.map { it.priority })
            assertTrue(store.reconstructSpans(emptyList(), source.bookUuid, boundary).isEmpty())
            assertTrue(store.reconstructSpans(selected, AskFixture.otherBookUuid, boundary).isEmpty())
        } finally {
            AskFixture.remove(directory)
        }
    }

    // The file underneath

    /** Puts a different file, with the same rows, where the index is — what a rebuild's rename does. */
    private fun replaceIndex(store: AskIndexStore, bookUuid: String, with: java.io.File) {
        val index = store.indexUrl(bookUuid)
        val staged = java.io.File(index.parentFile, "staged.sqlite")
        Files.copy(with.toPath(), staged.toPath(), StandardCopyOption.REPLACE_EXISTING)
        Files.move(staged.toPath(), index.toPath(), StandardCopyOption.REPLACE_EXISTING, StandardCopyOption.ATOMIC_MOVE)
    }

    @Test
    fun `vectors computed for an index that was replaced meanwhile are not written to the new one`() = runBlocking {
        val (store, source, directory) = AskFixture.preparedStore()
        try {
            store.embeddingProgress(source.bookUuid, ScriptedEmbeddingModel.MODEL_ID, ensureSpans = true)
            val index = store.indexUrl(source.bookUuid)
            val replacing = object : EmbeddingModel {
                override val modelId = ScriptedEmbeddingModel.MODEL_ID
                var replaced = false
                override suspend fun embed(texts: List<String>, mode: EmbeddingMode): List<FloatArray> {
                    // While the model works, off the store's lock, the index is rebuilt.
                    if (!replaced) {
                        replaced = true
                        replaceIndex(store, source.bookUuid, index)
                    }
                    return texts.map(ScriptedEmbeddingModel::vector)
                }
            }
            assertEquals(0, store.embedNextBatch(source.bookUuid, replacing, maxSpans = 8))
            assertTrue(replacing.replaced)
            assertTrue(storedSpans(store).all { it.vector == null })
            assertEquals(0, store.embeddingProgress(source.bookUuid, replacing.modelId).embedded)

            // The next batch is embedded against the file that is there now.
            assertEquals(8, store.embedNextBatch(source.bookUuid, replacing, maxSpans = 8))
            assertEquals(8, storedSpans(store).count { it.vector != null })
        } finally {
            AskFixture.remove(directory)
        }
    }

    @Test
    fun `the vectors held in memory go when their index does`() = runBlocking {
        val (store, source, directory) = AskFixture.preparedStore()
        try {
            val pristine = java.io.File(directory, "pristine.copy")
            Files.copy(store.indexUrl(source.bookUuid).toPath(), pristine.toPath())

            val embedder = ScriptedEmbeddingModel()
            val everything = endOfBook(source)
            val total = store.ensureEmbeddings(source.bookUuid, embedder)
            assertEquals(total, store.embeddedSpans(source.bookUuid, embedder.modelId, everything).size)

            // A rebuilt index has no vectors, and the ones read from the file
            // before it must not answer for it.
            replaceIndex(store, source.bookUuid, pristine)
            assertTrue(store.embeddedSpans(source.bookUuid, embedder.modelId, everything).isEmpty())

            // Embedded again, read again, and then the book is removed.
            assertEquals(total, store.ensureEmbeddings(source.bookUuid, embedder))
            assertEquals(total, store.embeddedSpans(source.bookUuid, embedder.modelId, everything).size)
            store.clearAllSpanCaches()
            assertEquals(total, store.embeddedSpans(source.bookUuid, embedder.modelId, everything).size)
            store.remove(source.bookUuid)
            assertTrue(store.embeddedSpans(source.bookUuid, embedder.modelId, everything).isEmpty())
            assertEquals(AskIndexStore.EmbeddingProgress(0, 0), store.embeddingProgress(source.bookUuid, embedder.modelId))
        } finally {
            AskFixture.remove(directory)
        }
    }

    @Test
    fun `more books than are held in memory are each still read whole, and each as itself`() = runBlocking {
        val (store, source, directory) = AskFixture.preparedStore()
        try {
            // Three books in one store, one more than it keeps vectors for.
            val chapters = listOf(
                "Ryn waited at the bridge for her brother, Dask, who carried the lantern.",
                "Marek kept the key to the garden door in a bottle on the table.",
                "Halvi watched the cat chase a mouse into the pool behind the mill.",
            )
            val uuids = listOf(AskFixture.otherBookUuid, "3c3c3c3c-4444-4555-8666-777777777777", "4d4d4d4d-5555-4666-8777-888888888888")
            val embedder = ScriptedEmbeddingModel()
            for ((uuid, chapter) in uuids.zip(chapters)) {
                AskFixture.writeSyntheticIndex(listOf(listOf(chapter)), bookUuid = uuid, directory = directory)
                assertEquals(1, store.ensureEmbeddings(uuid, embedder))
            }
            val everything = ReadingBoundary(spineIndex = 9, charOffset = 0)
            // Round twice, so every book is read once from disk and once after
            // being pushed out by the other two.
            repeat(2) {
                for ((uuid, chapter) in uuids.zip(chapters)) {
                    val spans = store.embeddedSpans(uuid, embedder.modelId, everything)
                    assertArrayEquals("book $uuid", ScriptedEmbeddingModel.vector(chapter), spans.single().vector, 0f)
                }
            }
            // The real book beside them is untouched by any of it.
            assertTrue(store.embeddedSpans(source.bookUuid, embedder.modelId, endOfBook(source)).isEmpty())
            // Signing out keeps the books that stay, and their vectors.
            store.removeAll(keeping = setOf(uuids[1]))
            assertTrue(store.embeddedSpans(uuids[0], embedder.modelId, everything).isEmpty())
            assertTrue(store.embeddedSpans(uuids[2], embedder.modelId, everything).isEmpty())
            assertArrayEquals(ScriptedEmbeddingModel.vector(chapters[1]), store.embeddedSpans(uuids[1], embedder.modelId, everything).single().vector, 0f)
        } finally {
            AskFixture.remove(directory)
        }
    }

    /**
     * Android's own, for 1.11.0's cache: a series is given room for its
     * books' vectors, and the room is taken back.
     */
    @Test
    fun `a series keeps its volumes' vectors in memory, and gives the room back`() = runBlocking {
        val directory = AskFixture.temporaryDirectory()
        try {
            val store = AskIndexStore(directory)
            val chapters = listOf(
                "Ryn waited at the bridge for her brother, Dask, who carried the lantern.",
                "Marek kept the key to the garden door in a bottle on the table.",
                "Halvi watched the cat chase a mouse into the pool behind the mill.",
            )
            val uuids = listOf(AskFixture.otherBookUuid, "3c3c3c3c-4444-4555-8666-777777777777", "4d4d4d4d-5555-4666-8777-888888888888")
            val embedder = ScriptedEmbeddingModel()
            for ((uuid, chapter) in uuids.zip(chapters)) {
                AskFixture.writeSyntheticIndex(listOf(listOf(chapter)), bookUuid = uuid, directory = directory)
                assertEquals(1, store.ensureEmbeddings(uuid, embedder))
            }
            val everything = ReadingBoundary(spineIndex = 9, charOffset = 0)
            suspend fun readAll() {
                for (uuid in uuids) assertEquals(1, store.embeddedSpans(uuid, embedder.modelId, everything).size)
            }

            // One book's questions keep two books' worth, as they always have.
            readAll()
            assertEquals(2, store.cachedSpanBooks())

            // A series of three keeps all three, however often they are read.
            store.reserveSpanCache(books = 3)
            repeat(2) { readAll() }
            assertEquals(3, store.cachedSpanBooks())

            // The sheet closes: back to two, and a third read does not grow it.
            store.trimSpanCache()
            assertEquals(2, store.cachedSpanBooks())
            readAll()
            assertEquals(2, store.cachedSpanBooks())

            // Memory is asked for back: nothing is kept, and the room a series
            // was given goes with it.
            store.reserveSpanCache(books = 3)
            readAll()
            store.clearAllSpanCaches()
            assertEquals(0, store.cachedSpanBooks())
            readAll()
            assertEquals(2, store.cachedSpanBooks())

            // Never fewer than two, whatever is asked for.
            store.reserveSpanCache(books = 0)
            readAll()
            assertEquals(2, store.cachedSpanBooks())
        } finally {
            AskFixture.remove(directory)
        }
    }

    // Two passes at once

    @Test
    fun `two passes over one book embed each span once between them`() = runBlocking {
        val (store, source, directory) = AskFixture.preparedStore()
        try {
            // Slow enough to be overtaken: the model gives way on every call.
            val embedder = object : EmbeddingModel {
                val scripted = ScriptedEmbeddingModel()
                override val modelId = scripted.modelId
                override suspend fun embed(texts: List<String>, mode: EmbeddingMode): List<FloatArray> {
                    yield()
                    return scripted.embed(texts, mode)
                }
            }
            // A scheduler's whole-book pass, and a question's catch-up to the
            // reader's chapter, started together.
            val written = listOf(
                async(Dispatchers.Default) { store.ensureEmbeddings(source.bookUuid, embedder, batchSize = 3) },
                async(Dispatchers.Default) {
                    store.ensureEmbeddings(source.bookUuid, embedder, upToSpine = AskFixture.Spine.chapterVI, batchSize = 5)
                },
            ).awaitAll()

            val spans = storedSpans(store)
            assertTrue(spans.all { it.dim == ScriptedEmbeddingModel.dimensions })
            assertEquals(spans.size, written.sum())
            assertEquals("a span was embedded twice", spans.size, embedder.scripted.documents.size)
        } finally {
            AskFixture.remove(directory)
        }
    }
}

class EmbeddingMathTest {
    @Test
    fun `a vector is normalised to length one, and one with no length is left alone`() {
        val unit = EmbeddingMath.l2Normalize(floatArrayOf(3f, 0f, 4f))
        assertArrayEquals(floatArrayOf(0.6f, 0f, 0.8f), unit, 1e-6f)
        val zero = floatArrayOf(0f, 0f)
        assertSame(zero, EmbeddingMath.l2Normalize(zero))
        assertEquals(0, EmbeddingMath.l2Normalize(FloatArray(0)).size)
    }

    @Test
    fun `cosine is the dot product, over the shorter of two lengths`() {
        val first = EmbeddingMath.l2Normalize(floatArrayOf(1f, 2f, 2f, 0f))
        val second = EmbeddingMath.l2Normalize(floatArrayOf(2f, 1f, 0f, 2f))
        assertEquals(4f / 9f, EmbeddingMath.cosine(first, second), 1e-6f)
        // Vectors of two lengths are compared over the shorter.
        assertEquals(first[0] * 1f, EmbeddingMath.cosine(first, floatArrayOf(1f)), 1e-6f)
        assertEquals(0f, EmbeddingMath.cosine(first, FloatArray(0)), 0f)
    }

    @Test
    fun `a vector is packed as little-endian float32 and comes back as itself`() {
        // 1.0 is 0x3F800000: the low byte first.
        assertArrayEquals(byteArrayOf(0, 0, 0x80.toByte(), 0x3F), EmbeddingMath.encodeFloat32(floatArrayOf(1f)))
        val original = floatArrayOf(0.25f, -1.5f, 3.14159f, 0f, Float.MIN_VALUE, -0f)
        val packed = EmbeddingMath.encodeFloat32(original)
        assertEquals(original.size * 4, packed.size)
        assertArrayEquals(original, EmbeddingMath.decodeFloat32(packed), 0f)
        // Bytes short of a whole float are not one.
        assertArrayEquals(original, EmbeddingMath.decodeFloat32(packed + byteArrayOf(1, 2, 3)), 0f)
        assertEquals(0, EmbeddingMath.decodeFloat32(ByteArray(0)).size)
        assertEquals(0, EmbeddingMath.decodeFloat32(byteArrayOf(1, 2, 3)).size)
    }

    @Test
    fun `only a finite vector with some length to it may be stored`() {
        assertTrue(EmbeddingMath.isValidVector(floatArrayOf(0.6f, 0.8f)))
        assertFalse(EmbeddingMath.isValidVector(FloatArray(0)))
        assertFalse(EmbeddingMath.isValidVector(floatArrayOf(0f, 0f, 0f)))
        assertFalse(EmbeddingMath.isValidVector(floatArrayOf(0.0005f, 0.0005f)))
        assertFalse(EmbeddingMath.isValidVector(floatArrayOf(1f, Float.NaN)))
        assertFalse(EmbeddingMath.isValidVector(floatArrayOf(Float.NEGATIVE_INFINITY, 1f)))
    }
}
