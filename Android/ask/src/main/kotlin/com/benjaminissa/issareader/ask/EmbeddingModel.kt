package com.benjaminissa.issareader.ask

import java.nio.ByteBuffer
import java.nio.ByteOrder
import kotlin.math.sqrt

/**
 * An on-device dense text embedder behind a narrow interface, matching
 * [AnswerModel]'s boundary so [AskIndexStore], [SemanticRetriever] and
 * [AskEngine] stay independent of whichever runtime runs the model.
 */
interface EmbeddingModel {
    /**
     * A stable identifier stored beside each vector in `embed_span.model`, so
     * switching embedding models re-embeds cleanly without mixing vector
     * spaces.
     */
    val modelId: String

    /**
     * Embeds a batch of strings, returning one L2-normalised vector per input,
     * in order.
     *
     * A model that is not installed, cannot be loaded, or is unloaded while
     * the call is in flight throws an [EmbeddingFault.Systemic]; any other
     * exception is read as a failure on the texts themselves.
     */
    suspend fun embed(texts: List<String>, mode: EmbeddingMode): List<FloatArray>
}

/**
 * Asymmetric query and document prompts. An embedder trained with separate
 * prefixes for the two retrieves worse when a question and a passage share
 * one.
 */
enum class EmbeddingMode(val rawValue: String) {
    QUERY("query"),
    DOCUMENT("document"),
}

/**
 * What an embedder's failure is, where the store has to know: a model that
 * cannot work at all, or a reply that is not an answer to what was asked.
 *
 * Anything else an embedder throws is taken to be about the text it was
 * given — an inference that failed on those words — and the store's response
 * to that is to try the text again and, if it fails again while the model is
 * plainly working, to set it aside. A [Systemic] fault must never be answered
 * that way: the text is not at fault, and writing it off would lose a good
 * span to a bad moment.
 */
sealed class EmbeddingFault(message: String, cause: Throwable? = null) : Exception(message, cause) {
    /** Whether this is the model failing as a whole, rather than on one text. */
    val isSystemic: Boolean get() = this is Systemic

    /**
     * The model cannot embed anything just now, whatever it is given. What an
     * embedder throws for these, so the store stops at once, keeps what it
     * has, and blames no span.
     */
    sealed class Systemic(message: String, cause: Throwable?) : EmbeddingFault(message, cause)

    /** The model was unloaded, or removed, while the call was in flight. */
    class Unloaded(cause: Throwable? = null) :
        Systemic("the embedding model was unloaded while it was working", cause)

    /** The model could not be loaded, or is not installed. */
    class Unavailable(cause: Throwable? = null) :
        Systemic("the embedding model is not installed or could not be loaded", cause)

    /** The model answered with more or fewer vectors than it was given texts. */
    class WrongVectorCount(val expected: Int, val actual: Int) :
        EmbeddingFault("the embedder returned $actual vectors for $expected texts")

    /** Nothing the model returned is a vector that can be stored: empty, all zeros, or not finite. */
    class InvalidVectors : EmbeddingFault("the embedder returned no usable vector")
}

/** Vector maths, and the compact form a vector takes in SQLite. */
object EmbeddingMath {
    /** L2-normalises [vector]; one whose norm is near zero comes back unchanged. */
    fun l2Normalize(vector: FloatArray): FloatArray {
        if (vector.isEmpty()) return vector
        var sumSq = 0f
        for (value in vector) sumSq += value * value
        val norm = sqrt(sumSq)
        if (!(norm > 1e-12f)) return vector
        val inverse = 1f / norm
        return FloatArray(vector.size) { vector[it] * inverse }
    }

    /**
     * The dot product of two L2-normalised vectors, which is their cosine
     * similarity.
     *
     * When [scoreDim] is set and smaller than either vector, both are cut to
     * their first [scoreDim] components and renormalised — Matryoshka scoring,
     * for a model whose leading dimensions are an embedding in their own
     * right.
     */
    fun cosine(first: FloatArray, second: FloatArray, scoreDim: Int? = null): Float {
        val count = minOf(first.size, second.size, scoreDim ?: Int.MAX_VALUE)
        if (count <= 0) return 0f
        var dot = 0f
        for (index in 0 until count) dot += first[index] * second[index]
        if (scoreDim != null && (scoreDim < first.size || scoreDim < second.size)) {
            var normFirst = 0f
            var normSecond = 0f
            for (index in 0 until count) {
                normFirst += first[index] * first[index]
                normSecond += second[index] * second[index]
            }
            val denominator = sqrt(normFirst) * sqrt(normSecond)
            return if (denominator > 1e-12f) dot / denominator else 0f
        }
        return dot
    }

    /**
     * Packs a vector as little-endian IEEE-754 float32 bytes for a SQLite
     * `BLOB` — the byte order the Swift client writes, so the two read each
     * other's.
     */
    fun encodeFloat32(vector: FloatArray): ByteArray {
        val buffer = ByteBuffer.allocate(vector.size * FLOAT_BYTES).order(ByteOrder.LITTLE_ENDIAN)
        for (value in vector) buffer.putFloat(value)
        return buffer.array()
    }

    /** Unpacks little-endian float32 `BLOB` bytes; a trailing partial float is ignored. */
    fun decodeFloat32(data: ByteArray): FloatArray {
        val count = data.size / FLOAT_BYTES
        if (count <= 0) return FloatArray(0)
        val buffer = ByteBuffer.wrap(data).order(ByteOrder.LITTLE_ENDIAN)
        return FloatArray(count) { buffer.getFloat(it * FLOAT_BYTES) }
    }

    private const val FLOAT_BYTES = 4
}
