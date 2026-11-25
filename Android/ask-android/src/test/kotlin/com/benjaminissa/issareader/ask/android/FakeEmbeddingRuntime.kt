package com.benjaminissa.issareader.ask.android

import java.io.File
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicInteger

/**
 * LiteRT-LM's embedding engine, scripted: what the model around it is tested
 * against.
 *
 * It counts a text's tokens as its words, refuses one over [tokenLimit] the
 * way the engine does, and can be held inside a load or an inference so a
 * test can land an unload or a cancellation there.
 */
internal class FakeEmbeddingRuntime(
    var tokenLimit: Int = 512,
    /** Whether a refusal says how many tokens the text was, as LiteRT-LM 0.20.0's does. */
    var reportsTokens: Boolean = true,
) : EmbeddingRuntime {
    val opens = AtomicInteger(0)
    val sessions = CopyOnWriteArrayList<FakeEmbeddingSession>()
    val openedWith = CopyOnWriteArrayList<Pair<File, File>>()

    /** Thrown by the next loads, instead of loading. */
    @Volatile var openError: Throwable? = null

    /** What each new session answers a text with. */
    @Volatile var vector: (String) -> FloatArray = ::vectorFor

    /** A load in progress waits here; null lets it through. */
    @Volatile var holdOpen: Hold? = null

    /** An inference in progress waits here; null lets it through. */
    @Volatile var holdEmbed: Hold? = null

    /** The most loads and inferences that were ever running at once. */
    val mostAtOnce = AtomicInteger(0)
    private val running = AtomicInteger(0)

    val session: FakeEmbeddingSession get() = sessions.last()

    override fun open(modelFile: File, cacheDirectory: File): EmbeddingSession = counted {
        opens.incrementAndGet()
        openedWith.add(modelFile to cacheDirectory)
        holdOpen?.enter()
        openError?.let { throw it }
        FakeEmbeddingSession(this).also { sessions.add(it) }
    }

    fun <T> counted(work: () -> T): T {
        mostAtOnce.accumulateAndGet(running.incrementAndGet(), ::maxOf)
        try {
            return work()
        } finally {
            running.decrementAndGet()
        }
    }

    /** Holds the engine's thread at one point until the test lets it go. */
    class Hold {
        private val entered = CountDownLatch(1)
        private val released = CountDownLatch(1)

        fun enter() {
            entered.countDown()
            check(released.await(10, TimeUnit.SECONDS)) { "the test never released the engine" }
        }

        /** Waits for the engine to arrive. */
        fun awaitEntered() = check(entered.await(10, TimeUnit.SECONDS)) { "the engine never got here" }

        fun release() = released.countDown()
    }

    companion object {
        /** A vector that is the text's own, and not yet normalised: 768 values, none zero. */
        fun vectorFor(text: String): FloatArray {
            val seed = text.hashCode()
            return FloatArray(LiteRtEmbeddingModel.EMBEDDING_DIMENSIONS) { index -> (((seed + index * 31) % 97 + 97) % 97 + 1).toFloat() }
        }

        fun tokens(text: String): Int = text.split(Regex("\\s+")).count { it.isNotEmpty() }
    }
}

internal class FakeEmbeddingSession(private val runtime: FakeEmbeddingRuntime) : EmbeddingSession {
    /** Every text the engine was handed, the ones it refused included. */
    val attempts = CopyOnWriteArrayList<String>()

    /** The texts it answered. */
    val embedded = CopyOnWriteArrayList<String>()
    val closed = CountDownLatch(1)

    val isClosed: Boolean get() = closed.count == 0L

    fun awaitClosed() = check(closed.await(10, TimeUnit.SECONDS)) { "the session was never closed" }

    override fun embed(text: String): FloatArray = runtime.counted {
        check(!isClosed) { "embedding with a closed session" }
        attempts.add(text)
        runtime.holdEmbed?.enter()
        val tokens = FakeEmbeddingRuntime.tokens(text)
        if (tokens > runtime.tokenLimit) throw InputTooLong(tokens.takeIf { runtime.reportsTokens }, runtime.tokenLimit)
        embedded.add(text)
        runtime.vector(text)
    }

    /** Counted with the inferences: a session closed under one shows in [FakeEmbeddingRuntime.mostAtOnce]. */
    override fun close() = runtime.counted {
        check(!isClosed) { "closed twice" }
        closed.countDown()
    }
}
