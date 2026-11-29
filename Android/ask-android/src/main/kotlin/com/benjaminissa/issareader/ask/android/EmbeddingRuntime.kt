package com.benjaminissa.issareader.ask.android

import com.google.ai.edge.litertlm.Backend
import com.google.ai.edge.litertlm.EmbeddingEngine
import com.google.ai.edge.litertlm.EmbeddingEngineConfig
import com.google.ai.edge.litertlm.EmbeddingOptions
import com.google.ai.edge.litertlm.Engine
import com.google.ai.edge.litertlm.InputData
import com.google.ai.edge.litertlm.LogSeverity
import java.io.File

/**
 * The part of LiteRT-LM's embedding engine the search model uses.
 *
 * An interface for the reason [PromptBackend] is one: what is built around the
 * engine — the lazy load, an unload landing mid-call, truncation, the checks
 * on every vector — is the part that ships inert when it is wrong, and the
 * engine itself is native code no JVM test can load. [LiteRtEmbeddingRuntime]
 * is the one real implementation.
 */
internal interface EmbeddingRuntime {
    /**
     * Loads [modelFile]. Blocking: about 0.7 s the first time on the arm64
     * emulator it was measured on, when the engine also writes its compiled
     * weights (about 70 MB) to [cacheDirectory], and about 0.2 s after.
     *
     * Only ever handed a file that has passed its size and SHA-256 checks: the
     * engine aborts the whole process on a file cut short, and answers with
     * confident nonsense from one whose weights were altered.
     */
    fun open(modelFile: File, cacheDirectory: File): EmbeddingSession
}

/** A loaded model. One call at a time; the model sees to that. */
internal interface EmbeddingSession {
    /**
     * One text's vector, as the engine gave it. Blocking.
     *
     * @throws InputTooLong for a text of more tokens than the model was loaded to take.
     * @throws SessionClosed when the engine is no longer loaded. Anything else
     *   thrown is the engine having run and failed on this text.
     */
    fun embed(text: String): FloatArray

    fun close()
}

/**
 * A text of more tokens than the model takes. The engine refuses one outright
 * rather than cutting it, and says how long it was.
 *
 * @param tokens the text's length in the model's tokens, when the engine said.
 * @param limit the most it takes.
 */
internal class InputTooLong(val tokens: Int?, val limit: Int) : Exception("the text is longer than the model takes")

/**
 * The engine under a session is closed: nothing can be embedded with it,
 * whatever the text. The model, not the text, is at fault.
 */
internal class SessionClosed(cause: Throwable? = null) : Exception("the embedding engine is closed", cause)

/** EmbeddingGemma on LiteRT-LM's CPU backend. */
internal object LiteRtEmbeddingRuntime : EmbeddingRuntime {
    /**
     * The window the model is loaded with, in tokens: the Apple model's, so a
     * span is cut at about the same place on both platforms, and a quarter of
     * what the file would allow, which bounds a span's time and memory.
     */
    const val MAX_INPUT_TOKENS = 512

    /**
     * Half the cores, and never more than four: measured on the desktop build
     * of this runtime a span takes 295 ms on one thread, 157 on two and 92 on
     * four, and nothing is gained past that. The book is indexed in the
     * background, behind someone reading, so the rest are left alone.
     */
    val threadCount: Int get() = (Runtime.getRuntime().availableProcessors() / 2).coerceIn(1, 4)

    override fun open(modelFile: File, cacheDirectory: File): EmbeddingSession {
        // Warnings and errors only: the engine's own log is otherwise a
        // paragraph per load, in the system log.
        Engine.setNativeMinLogSeverity(LogSeverity.WARNING)
        val engine = EmbeddingEngine(
            EmbeddingEngineConfig(
                modelPath = modelFile.path,
                // The CPU, not the GPU. The GPU backend needs OpenCL, which an
                // app must declare in its manifest and which each vendor ships
                // differently or not at all; the CPU path is the one that was
                // measured against the full-precision model, and it gives the
                // same vectors on every phone.
                backend = Backend.CPU(threadCount = threadCount),
                cacheDir = cacheDirectory.path,
                maxInputLength = MAX_INPUT_TOKENS,
            ),
        )
        engine.initialize()
        return Session(engine)
    }

    private class Session(private val engine: EmbeddingEngine) : EmbeddingSession {
        override fun embed(text: String): FloatArray = try {
            engine.computeEmbedding(listOf(InputData.Text(text)), EmbeddingOptions(normalize = true)).embedding
        } catch (error: RuntimeException) {
            // A closed engine throws before it looks at the text.
            if (!engine.isInitialized()) throw SessionClosed(error)
            throw tooLong(error.message) ?: error
        }

        // Closing twice throws, and a session is only ever closed once.
        override fun close() = engine.close()
    }

    /**
     * The engine's refusal of an over-long text, read from its message: there
     * is no error code to read instead. LiteRT-LM 0.20.0 says
     *
     *     Input sequence length (580) exceeds maximum supported signature length (512).
     *
     * A later wording that still says "exceeds maximum" is recognised without
     * its numbers; one that does not is an ordinary failure, and the text is
     * not embedded.
     */
    internal fun tooLong(message: String?): InputTooLong? {
        if (message == null) return null
        val match = TOO_LONG.find(message)
        if (match != null) {
            val tokens = match.groupValues[1].toIntOrNull()
            val limit = match.groupValues[2].toIntOrNull()
            if (tokens != null && limit != null && limit > 0) return InputTooLong(tokens, limit)
        }
        return if (message.contains("exceeds maximum", ignoreCase = true)) InputTooLong(null, MAX_INPUT_TOKENS) else null
    }

    private val TOO_LONG = Regex("""length \((\d+)\) exceeds maximum supported signature length \((\d+)\)""")
}
